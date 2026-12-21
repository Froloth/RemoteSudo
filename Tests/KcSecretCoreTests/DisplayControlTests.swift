import Foundation
import KcSecretCrypto
import KcSecretProtocol
@testable import KcSecretMacRuntime
import Testing

@Suite("Remote display")
struct DisplayControlTests {
    typealias Control = DisplayControl
    let mac = UUID()
    let phone = UUID()

    @Test("A signed request targets a specific Mac and signed responses cannot be swapped")
    func signatures() async throws {
        let key = SoftwareDeviceKeyProvider()
        let other = SoftwareDeviceKeyProvider()
        let pub = try key.publicKeyX963()
        let request = Control.Request(mac: mac, device: phone, action: .list)
        let packet = try Control.Packet(request, signer: key)
        #expect(throws: Control.Failure.untrusted) { try packet.request(mac: UUID()) { _ in pub } }
        #expect(throws: Control.Failure.untrusted) { try packet.request(mac: mac) { _ in nil } }
        #expect(throws: Control.Failure.untrusted) { try packet.request(mac: mac) { _ in try? other.publicKeyX963() } }
        let reply = try Control.Packet(Control.Reply(request, result: .done), signer: other)
        #expect(throws: Control.Failure.untrusted) { try reply.result(for: request, macKey: pub) }
        #expect(throws: Control.Failure.stale) {
            try reply.result(for: Control.Request(mac: mac, device: phone, action: .list), macKey: other.publicKeyX963())
        }
        let listener = SealedFrameListener<Control.Packet>(reusable: true, open: {
            try JSONDecoder().decode(Control.Packet.self, from: $0)
        }) { message in
            let valid = try? message.request(mac: mac) { $0 == phone ? pub : nil }
            guard let valid, let response = try? Control.Packet(Control.Reply(valid, result: .done), signer: other)
            else { return SealedFrameReply(false, finishes: false) }
            return SealedFrameReply(response, finishes: false)
        }
        defer { listener.stop() }
        let port = try await listener.start()
        let bytes = try PairingKeyExchange.frame(JSONEncoder().encode(packet))
        for _ in 0..<10 {
            let wire = try await SealedFrameClient.send(bytes, hosts: ["127.0.0.1"], port: port, connectTimeout: 2, replyTimeout: 2)
            let received = try JSONDecoder().decode(Control.Packet.self, from: wire.reply)
            guard case .done = try received.result(for: request, macKey: other.publicKeyX963()) else {
                Issue.record("Expected verified reply")
                return
            }
        }
    }

    @MainActor
    @Test("Preview is single use, owner-bound and reverts on timeout or stop")
    func preview() async throws {
        let high = Control.Mode(id: 1, width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, hz: 60)
        let low = Control.Mode(id: 2, width: 1280, height: 720, pixelWidth: 1280, pixelHeight: 720, hz: 60)
        var active = high
        let display = MacDisplayControl(timeout: .milliseconds(60), read: {
            .init(id: 8, current: active, options: [high, low])
        }, apply: { _, id in active = id == 2 ? low : high; return true })
        func send(_ action: Control.Action) -> Control.Result {
            display.handle(.init(mac: mac, device: phone, action: action))
        }
        for step in 0...2 {
            guard case let .modes(token, _, _) = send(.list),
                  case .failed = send(.preview(token: token, mode: 999)),
                  case let .previewing(ticket) = send(.preview(token: token, mode: 2)) else {
                Issue.record("Expected a valid preview")
                return
            }
            #expect(active == low)
            guard case .failed = display.handle(.init(mac: mac, device: UUID(), action: .keep(token: ticket))) else {
                Issue.record("Another device kept this preview")
                return
            }
            switch step {
            case 0: try await Task.sleep(for: .milliseconds(180))
            case 1: display.stop()
            default:
                _ = send(.keep(token: ticket))
                display.stop()
            }
            #expect(active == (step == 2 ? low : high))
            if case .previewing = send(.preview(token: token, mode: 2)) { Issue.record("Replayed preview") }
        }
    }

    @MainActor
    final class FakeMonitor: PortraitMonitor {
        var isOnline = true
        var mirrored = false
        var ended = false
        func mirror() -> Bool { mirrored = true; return true }
        func end() { ended = true }
    }

    @MainActor
    @Test("Portrait monitor needs a list token, reverts unless kept, and lasts only while renewed")
    func portrait() async throws {
        let mode = Control.Mode(id: 1, width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080, hz: 60)
        var monitors: [FakeMonitor] = []
        var changes: [Bool] = []
        let display = MacDisplayControl(
            timeout: .milliseconds(80), leaseTimeout: .milliseconds(160),
            read: { .init(id: 8, current: mode, options: [mode]) }, apply: { _, _ in true },
            makePortrait: { _, _ in let monitor = FakeMonitor(); monitors.append(monitor); return monitor }
        )
        display.onPortraitChange = { changes.append($0) }
        func send(_ action: Control.Action, from device: UUID? = nil) -> Control.Result {
            display.handle(.init(mac: mac, device: device ?? phone, action: action))
        }
        func start() throws -> UUID {
            guard case let .modes(token, _, _) = send(.list) else { throw Control.Failure.stale }
            guard case .failed = send(.portrait(token: token, width: 1200, height: 800)),
                  case .failed = send(.portrait(token: token, width: 800, height: 1600), from: UUID()),
                  case let .previewing(ticket) = send(.portrait(token: token, width: 800, height: 1600))
            else { throw Control.Failure.stale }
            if case .previewing = send(.portrait(token: token, width: 800, height: 1600)) { Issue.record("Replayed token") }
            return ticket
        }

        // Not kept: removed after the confirmation timeout.
        _ = try start()
        try await Task.sleep(for: .milliseconds(30))
        #expect(monitors.last?.mirrored == true)
        guard case .failed = send(.list) else { Issue.record("List allowed during portrait"); return }
        try await Task.sleep(for: .milliseconds(150))
        #expect(monitors.last?.ended == true)
        #expect(!display.isPortraitActive)

        // Kept and renewed: stays past the lease; only the owner can renew or end it.
        let kept = try start()
        guard case .failed = send(.renew(token: kept)) else { Issue.record("Renewed before keep"); return }
        guard case .failed = send(.keep(token: kept), from: UUID()) else { Issue.record("Kept by another device"); return }
        guard case .done = send(.keep(token: kept)) else { Issue.record("Keep failed"); return }
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(100))
            guard case .done = send(.renew(token: kept)) else { Issue.record("Renew failed"); return }
        }
        #expect(display.isPortraitActive)
        // Renewals stop: the lease expires.
        try await Task.sleep(for: .milliseconds(260))
        #expect(!display.isPortraitActive)
        #expect(monitors.last?.ended == true)

        // Restore and stop both remove it.
        let restored = try start()
        guard case .done = send(.restore(token: restored)) else { Issue.record("Restore failed"); return }
        #expect(monitors.last?.ended == true)
        _ = try start()
        display.stop()
        #expect(monitors.last?.ended == true)
        #expect(changes == [true, false, true, false, true, false, true, false])
    }

    @Test("Portrait size follows the safe area in either orientation and stays within limits")
    func portraitSize() {
        let size = Control.Portrait.size(fitting: (width: 778, height: 402), scale: 2)
        #expect(size?.width == 804 && size?.height == 1556)
        #expect(Control.Portrait.size(fitting: (width: 100, height: 200), scale: 1) == nil)
        #expect(!Control.Portrait.isValid(width: 1600, height: 900))
    }
}

#if os(macOS)
import CoreGraphics

@MainActor
@Test("Read the real main display without changing its mode", .enabled(if: ProcessInfo.processInfo.environment["REMOTESUDO_READ_DISPLAY"] == "1"))
func readDisplayModes() throws {
    let service = MacDisplayControl()
    let display = CGMainDisplayID()
    let before = try #require(CGDisplayCopyDisplayMode(display))
    let request = DisplayControl.Request(mac: UUID(), device: UUID(), action: .list)
    guard case let .modes(_, current, options) = service.handle(request) else {
        Issue.record("Could not read current display")
        return
    }
    #expect(current == before.ioDisplayModeID)
    #expect(options.contains { $0.id == current })
    #expect(CGDisplayCopyDisplayMode(display)?.ioDisplayModeID == current)
    print("Display options: \(options.count), current: \(before.width)×\(before.height)")
}
#endif

#if os(macOS)
@MainActor
@Test("Explicit live preview restores the original display mode",
      .enabled(if: ProcessInfo.processInfo.environment["REMOTESUDO_LIVE_DISPLAY_PREVIEW"] == "1"))
func liveDisplayPreview() async throws {
    let service = MacDisplayControl(timeout: .seconds(2), read: MacDisplayControl.mainScreen, apply: MacDisplayControl.switchMode)
    let display = CGMainDisplayID()
    let before = try #require(CGDisplayCopyDisplayMode(display))
    let mac = UUID(), device = UUID()
    func send(_ action: DisplayControl.Action) -> DisplayControl.Result {
        service.handle(.init(mac: mac, device: device, action: action))
    }
    guard case let .modes(token, _, options) = send(.list) else {
        Issue.record("No display modes")
        return
    }
    let target = try #require(options.first { $0.width == 1280 && $0.height == 720 && $0.pixelWidth == 1280 && $0.hz == 60 })
    print("Before: \(before.width)×\(before.height) #\(before.ioDisplayModeID)")
    defer {
        service.stop()
        if CGDisplayCopyDisplayMode(display)?.ioDisplayModeID == target.id {
            #expect(CGDisplaySetDisplayMode(display, before, nil) == .success)
        }
    }
    guard case .previewing = send(.preview(token: token, mode: target.id)) else {
        Issue.record("Preview unavailable")
        return
    }
    try await Task.sleep(for: .milliseconds(600))
    let during = try #require(CGDisplayCopyDisplayMode(display))
    print("During: \(during.width)×\(during.height) #\(during.ioDisplayModeID)")
    #expect(during.ioDisplayModeID == target.id)
    try await Task.sleep(for: .seconds(3))
    let after = try #require(CGDisplayCopyDisplayMode(display))
    print("After: \(after.width)×\(after.height) #\(after.ioDisplayModeID)")
    #expect(after.ioDisplayModeID == before.ioDisplayModeID)
}
#endif
