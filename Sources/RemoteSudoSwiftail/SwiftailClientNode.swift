import Foundation
import KcSecretDomain
import KcSecretProtocol
import RFBKit
import Swiftail
import SwiftailBase
import SwiftailControl

public enum SwiftailClientState: String, Sendable, Equatable {
    case stopped
    case starting
    case needsLogin
    case needsMachineAuth
    case running
    case failed
}

public struct SwiftailClientSnapshot: Sendable, Equatable {
    public let state: SwiftailClientState
    public let loginURL: URL?
    public let loginURLIssuedAt: Date?
    public let fqdn: String?
    public let addresses: [String]
    public let peerCount: Int
    public let tailnetLockSigningCommand: String?
    public let tailnetLockIssue: String?
    public let lastError: String?

    public var isTailnetLockBlocked: Bool {
        tailnetLockSigningCommand != nil || tailnetLockIssue != nil
    }

    public var isReadyForConnections: Bool {
        state == .running && !isTailnetLockBlocked
    }

    public func isLoginURLStale(now: Date = Date(), maxAgeSeconds: TimeInterval = 300) -> Bool {
        guard loginURL != nil, let issuedAt = loginURLIssuedAt else { return true }
        return now.timeIntervalSince(issuedAt) >= maxAgeSeconds
    }

    public init(
        state: SwiftailClientState = .stopped,
        loginURL: URL? = nil,
        loginURLIssuedAt: Date? = nil,
        fqdn: String? = nil,
        addresses: [String] = [],
        peerCount: Int = 0,
        tailnetLockSigningCommand: String? = nil,
        tailnetLockIssue: String? = nil,
        lastError: String? = nil
    ) {
        self.state = state
        self.loginURL = loginURL
        self.loginURLIssuedAt = loginURLIssuedAt
        self.fqdn = fqdn
        self.addresses = addresses
        self.peerCount = peerCount
        self.tailnetLockSigningCommand = tailnetLockSigningCommand
        self.tailnetLockIssue = tailnetLockIssue
        self.lastError = lastError
    }
}

/// Cross-platform in-process `Swiftail.TailnetNode` client controller (iOS 18+ / macOS 15+)
/// used by RemoteSudo iOS/iPadOS to dial Macs over Swiftail without `Tailscale.app`.
public final class SwiftailClientNode: @unchecked Sendable {
    public let stateDirectory: URL
    public let hostname: String

    private let lock = NSLock()
    private let pathMonitor = SwiftailPathMonitor()
    private var snapshot = SwiftailClientSnapshot()
    private var node: TailnetNode?
    private var runTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var onSnapshotChange: (@Sendable (SwiftailClientSnapshot) -> Void)?
    private var onNetworkPathChange: (@Sendable () -> Void)?

    public init(stateDirectory: URL, hostname: String) {
        self.stateDirectory = stateDirectory
        self.hostname = hostname
    }

    deinit {
        stop()
    }

    public var hasStoredIdentity: Bool {
        FileManager.default.fileExists(atPath: stateDirectory.appendingPathComponent("identity.json").path)
    }

    public var hasRegisteredIdentity: Bool {
        SwiftailIdentityCheck.hasRegisteredNodeKey(in: stateDirectory)
    }

    public func currentSnapshot() -> SwiftailClientSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }

    public func setSnapshotObserver(_ observer: (@Sendable (SwiftailClientSnapshot) -> Void)?) {
        lock.lock()
        onSnapshotChange = observer
        lock.unlock()
    }

    public func setNetworkPathChangeObserver(_ observer: (@Sendable () -> Void)?) {
        lock.lock()
        onNetworkPathChange = observer
        lock.unlock()
    }

    public func start(authKey: String? = nil) throws {
        lock.lock()
        if node != nil {
            lock.unlock()
            return
        }
        lock.unlock()

        try SwiftailIdentityCheck.prepareStateDirectory(stateDirectory)

        let config = NodeConfiguration(
            stateDirectory: stateDirectory,
            hostname: hostname,
            authKey: authKey
        )
        let createdNode = try TailnetNode(configuration: config, device: .inProcess)
        updateSnapshot(SwiftailClientSnapshot(state: .starting))

        pathMonitor.start(forwardingTo: createdNode) { [weak self] _ in
            guard let self else { return }
            let observer = self.lock.withLock { self.onNetworkPathChange }
            observer?()
        }

        let runner = Task { [weak self] in
            do {
                try await createdNode.run()
                self?.updateSnapshot(SwiftailClientSnapshot(state: .stopped))
            } catch is CancellationError {
                self?.updateSnapshot(SwiftailClientSnapshot(state: .stopped))
            } catch {
                self?.updateSnapshot(SwiftailClientSnapshot(state: .failed, lastError: String(describing: error)))
            }
        }

        let observer = Task { [weak self] in
            for await event in createdNode.events {
                guard let self else { break }
                let status = await createdNode.status
                self.applyNodeStatus(status, event: event)
            }
        }

        lock.lock()
        node = createdNode
        runTask = runner
        eventTask = observer
        lock.unlock()
    }

    public func stop() {
        pathMonitor.stop()
        lock.lock()
        let rTask = runTask
        let eTask = eventTask
        runTask = nil
        eventTask = nil
        node = nil
        lock.unlock()

        eTask?.cancel()
        rTask?.cancel()
        updateSnapshot(SwiftailClientSnapshot(state: .stopped))
    }

    public func stopAndWait() async {
        pathMonitor.stop()
        let (rTask, eTask): (Task<Void, Never>?, Task<Void, Never>?) = lock.withLock {
            let r = runTask
            let e = eventTask
            runTask = nil
            eventTask = nil
            node = nil
            return (r, e)
        }
        eTask?.cancel()
        rTask?.cancel()
        await eTask?.value
        await rTask?.value
        updateSnapshot(SwiftailClientSnapshot(state: .stopped))
    }

    /// Cleanly tears down and restarts the in-process node using the stored identity so stale
    /// sockets, DERP links, and Control streams left behind by iOS background suspension recover.
    public func restart(authKey: String? = nil) async throws {
        await stopAndWait()
        try start(authKey: authKey)
    }

    /// Re-feeds the current network interface to the running node to pick up IP changes or restart STUN.
    public func refreshNetworkPath() {
        pathMonitor.refreshNow()
    }

    /// Waits up to `timeoutSeconds` for the node to reach `isReadyForConnections`.
    /// Returns `false` early if the node transitions into a terminal or login-required state.
    public func waitUntilReady(timeoutSeconds: TimeInterval = 8) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(max(100, Int(timeoutSeconds * 1000)))
        while !Task.isCancelled {
            let snap = currentSnapshot()
            if snap.isReadyForConnections {
                return true
            }
            switch snap.state {
            case .starting:
                break
            case .running:
                if snap.isTailnetLockBlocked { return false }
            case .stopped, .failed, .needsLogin, .needsMachineAuth:
                return false
            }
            if ContinuousClock.now >= deadline {
                return false
            }
            try? await Task.sleep(for: .milliseconds(75))
        }
        return false
    }

    public func resetTailnetLockState() async throws {
        await stopAndWait()
        try ControlClient.removeTailnetLockState(inDirectory: stateDirectory)
    }

    public func requestFreshLogin() {
        guard let active = activeNode() else { return }
        Task {
            await active.startInteractiveLogin()
        }
    }

    public func resetIdentity() async throws {
        await stopAndWait()
        if FileManager.default.fileExists(atPath: stateDirectory.path) {
            try FileManager.default.removeItem(at: stateDirectory)
        }
    }

    public func logOut() async throws {
        if let active = activeNode() {
            try await active.logOut()
        }
        stop()
    }

    /// Returns a `SwiftailRFBTransport` when `host` is a Tailscale address and the in-process node
    /// is connected or currently starting/reconnecting. While `.starting`, the transport waits for
    /// readiness within `connectTimeoutSeconds` instead of falling back prematurely to OS networking.
    public func makeRFBTransportIfAvailable(
        host: String,
        port: UInt16 = 5900,
        connectTimeoutSeconds: TimeInterval = 15
    ) -> (any RFBTransport)? {
        guard RemoteHostAddressClassifier.isTailscaleHost(host) else {
            return nil
        }
        let snap = currentSnapshot()
        if snap.isReadyForConnections, let active = activeNode() {
            return SwiftailRFBTransport(
                node: active,
                host: host,
                port: port,
                connectTimeoutSeconds: connectTimeoutSeconds
            )
        }
        if snap.state == .starting, activeNode() != nil {
            return SwiftailRFBTransport(
                host: host,
                port: port,
                connectTimeoutSeconds: connectTimeoutSeconds,
                dial: { [weak self] targetHost, targetPort in
                    guard let self else { throw ConnectionError.notRunning }
                    let ready = await self.waitUntilReady(timeoutSeconds: min(connectTimeoutSeconds, 8))
                    guard ready, let active = self.activeNode() else {
                        throw ConnectionError.notRunning
                    }
                    return try await active.connect(to: targetHost, port: targetPort)
                }
            )
        }
        return nil
    }

    /// Sends a signed `DisplayControl.Packet` over Swiftail when available for Tailscale hosts,
    /// falling back to `DisplayControl.Packet.send` over OS TCP otherwise.
    public func sendDisplayControlPacket(
        _ packet: DisplayControl.Packet,
        host: String,
        request: DisplayControl.Request,
        macKey: Data
    ) async throws -> DisplayControl.Result {
        if RemoteHostAddressClassifier.isTailscaleHost(host) {
            if currentSnapshot().state == .starting, activeNode() != nil {
                _ = await waitUntilReady(timeoutSeconds: 5)
            }
            if currentSnapshot().isReadyForConnections, let active = activeNode() {
                let frame = try PairingKeyExchange.frame(JSONEncoder().encode(packet))
                let replyBytes = try await SwiftailSealedFrameClient.send(
                    frame,
                    host: host,
                    port: DisplayControl.port,
                    via: active,
                    connectTimeout: 5,
                    replyTimeout: 8
                )
                return try JSONDecoder().decode(DisplayControl.Packet.self, from: replyBytes)
                    .result(for: request, macKey: macKey)
            }
        }
        return try await packet.send(host: host, request: request, macKey: macKey)
    }

    private func activeNode() -> TailnetNode? {
        lock.lock()
        defer { lock.unlock() }
        return node
    }

    private func applyNodeStatus(_ status: NodeStatus, event: NodeEvent) {
        let mappedState: SwiftailClientState
        var loginURL: URL?
        switch status.state {
        case .starting:
            mappedState = .starting
        case let .needsLogin(url):
            mappedState = .needsLogin
            loginURL = url
        case .needsMachineAuth:
            mappedState = .needsMachineAuth
        case .running:
            mappedState = .running
        }
        if case let .stateChanged(.needsLogin(url)) = event {
            loginURL = url
        }
        let previous = currentSnapshot()
        let issuedAt: Date?
        if let loginURL {
            issuedAt = (previous.loginURL == loginURL) ? (previous.loginURLIssuedAt ?? Date()) : Date()
        } else {
            issuedAt = nil
        }
        updateSnapshot(
            SwiftailClientSnapshot(
                state: mappedState,
                loginURL: loginURL,
                loginURLIssuedAt: issuedAt,
                fqdn: status.fqdn,
                addresses: SwiftailTailnetLockFormatter.addressStrings(for: status),
                peerCount: status.peerCount,
                tailnetLockSigningCommand: SwiftailTailnetLockFormatter.signingCommand(for: status),
                tailnetLockIssue: SwiftailTailnetLockFormatter.issueDescription(for: status),
                lastError: nil
            )
        )
    }

    private func updateSnapshot(_ next: SwiftailClientSnapshot) {
        lock.lock()
        snapshot = next
        let observer = onSnapshotChange
        lock.unlock()
        observer?(next)
    }
}
