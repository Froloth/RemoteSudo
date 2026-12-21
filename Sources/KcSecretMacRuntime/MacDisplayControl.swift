import CoreGraphics
import Foundation
import KcSecretProtocol
import RemoteSudoVirtualDisplay

/// A virtual portrait monitor while it exists. `end()` removes it and its mirroring.
@MainActor
protocol PortraitMonitor: AnyObject {
    var isOnline: Bool { get }
    func mirror() -> Bool
    func end()
}

extension RSPortraitDisplay: PortraitMonitor {
    func mirror() -> Bool { mirrorOtherDisplays() }
    func end() { invalidate() }
}

@MainActor
public final class MacDisplayControl {
    typealias Mode = DisplayControl.Mode
    struct Screen {
        let id: CGDirectDisplayID
        let current: Mode
        let options: [Mode]
    }
    private struct Offer {
        let token: UUID
        let screen: Screen
        let expires: ContinuousClock.Instant
    }
    private struct Preview {
        let token: UUID
        let owner: UUID
        let screen: Screen
        let selected: Int32
    }
    private struct PortraitLease {
        let token: UUID
        let owner: UUID
        let monitor: any PortraitMonitor
        var kept: Bool
    }
    private var offers: [UUID: Offer] = [:]
    private var preview: Preview?
    private var timer: Task<Void, Never>?
    private var portrait: PortraitLease?
    private var portraitTimer: Task<Void, Never>?
    private let read: () -> Screen?
    private let apply: (CGDirectDisplayID, Int32) -> Bool
    private let makePortrait: (Int, Int) -> (any PortraitMonitor)?
    private let timeout: Duration
    private let leaseTimeout: Duration
    /// Called with `true` when a portrait monitor appears and `false` when it is removed.
    public var onPortraitChange: ((Bool) -> Void)?
    public var isPortraitActive: Bool { portrait != nil }

    public convenience init() {
        self.init(timeout: .seconds(30), read: Self.mainScreen, apply: Self.switchMode) { width, height in
            RSPortraitDisplay(width: UInt(width), height: UInt(height))
        }
    }

    init(
        timeout: Duration,
        leaseTimeout: Duration = .seconds(DisplayControl.Portrait.renewInterval * 3),
        read: @escaping () -> Screen?,
        apply: @escaping (CGDirectDisplayID, Int32) -> Bool,
        makePortrait: @escaping (Int, Int) -> (any PortraitMonitor)? = { _, _ in nil }
    ) {
        self.timeout = timeout
        self.leaseTimeout = leaseTimeout
        self.read = read
        self.apply = apply
        self.makePortrait = makePortrait
    }

    public func handle(_ request: DisplayControl.Request) -> DisplayControl.Result {
        let owner = request.device
        switch request.action {
        case .list:
            guard portrait == nil else { return .failed("세로 모니터를 끈 뒤 다시 시도하세요.") }
            guard preview == nil, let screen = read() else { return .failed("Mac에서 다른 해상도를 적용 중이거나 화면을 찾지 못했습니다.") }
            let token = UUID()
            offers[owner] = Offer(token: token, screen: screen, expires: .now + .seconds(120))
            return .modes(token: token, current: screen.current.id, options: screen.options)
        case let .preview(token, mode):
            guard preview == nil, portrait == nil, let offer = offers[owner], offer.token == token, offer.expires > .now,
                  let current = read(), current.id == offer.screen.id, current.current.id == offer.screen.current.id,
                  offer.screen.options.contains(where: { $0.id == mode }), current.options.contains(where: { $0.id == mode })
            else { return .failed("화면 정보가 변경됐습니다. 목록을 다시 여세요.") }
            offers.removeAll()
            guard apply(current.id, mode) else { return .failed("Mac에서 이 해상도를 적용하지 못했습니다.") }
            let ticket = UUID()
            preview = Preview(token: ticket, owner: owner, screen: current, selected: mode)
            timer = Task { [weak self, timeout] in
                do { try await Task.sleep(for: timeout) } catch { return }
                guard self?.preview?.token == ticket else { return }
                _ = self?.finish(restore: true)
            }
            return .previewing(token: ticket)
        case let .portrait(token, width, height):
            return startPortrait(owner: owner, token: token, width: width, height: height)
        case let .renew(token):
            guard let lease = portrait, lease.token == token, lease.owner == owner, lease.kept else {
                return .failed("Mac에서 세로 모니터가 꺼졌습니다.")
            }
            schedulePortraitEnd(ticket: token, after: leaseTimeout)
            return .done
        case let .keep(token), let .restore(token):
            if let lease = portrait, lease.token == token {
                guard lease.owner == owner else { return .failed("세로 모니터를 켠 기기에서만 바꿀 수 있습니다.") }
                if case .restore = request.action {
                    endPortrait()
                } else {
                    portrait?.kept = true
                    schedulePortraitEnd(ticket: token, after: leaseTimeout)
                }
                return .done
            }
            guard let preview, preview.token == token, preview.owner == owner else {
                return .failed("확인 시간이 지났습니다. 현재 해상도를 다시 확인하세요.")
            }
            let restore: Bool
            if case .restore = request.action { restore = true } else { restore = false }
            return finish(restore: restore) ? .done : .failed("Mac에서 현재 해상도를 확인하세요.")
        }
    }

    public func stop() {
        offers.removeAll()
        _ = finish(restore: true)
        endPortrait()
    }

    /// Removes the portrait monitor now, for example from the Mac's own settings.
    public func endPortrait() {
        portraitTimer?.cancel()
        portraitTimer = nil
        guard let lease = portrait else { return }
        portrait = nil
        lease.monitor.end()
        onPortraitChange?(false)
    }

    private func startPortrait(owner: UUID, token: UUID, width: Int, height: Int) -> DisplayControl.Result {
        guard preview == nil, portrait == nil, let offer = offers[owner], offer.token == token, offer.expires > .now
        else { return .failed("화면 정보가 변경됐습니다. 다시 시도하세요.") }
        guard DisplayControl.Portrait.isValid(width: width, height: height) else {
            return .failed("세로 모니터 크기가 올바르지 않습니다.")
        }
        offers.removeAll()
        guard let monitor = makePortrait(width, height) else {
            return .failed("이 Mac에서 세로 모니터를 만들지 못했습니다.")
        }
        let ticket = UUID()
        portrait = PortraitLease(token: ticket, owner: owner, monitor: monitor, kept: false)
        onPortraitChange?(true)
        schedulePortraitEnd(ticket: ticket, after: timeout)
        // The virtual monitor comes online asynchronously; mirror it once macOS lists it.
        Task { [weak self] in
            for _ in 0..<40 {
                guard let self, self.portrait?.token == ticket else { return }
                if monitor.isOnline {
                    if !monitor.mirror() { self.endPortrait() }
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if self?.portrait?.token == ticket { self?.endPortrait() }
        }
        return .previewing(token: ticket)
    }

    /// Ends the portrait monitor unless it is kept or renewed before `delay` passes.
    private func schedulePortraitEnd(ticket: UUID, after delay: Duration) {
        portraitTimer?.cancel()
        portraitTimer = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard self?.portrait?.token == ticket else { return }
            self?.endPortrait()
        }
    }

    private func finish(restore: Bool) -> Bool {
        timer?.cancel()
        timer = nil
        guard let pending = preview else { return false }
        preview = nil
        // Don't undo an independent change made locally or on a newly attached monitor.
        guard let screen = read(), screen.id == pending.screen.id, screen.current.id == pending.selected else { return false }
        return !restore || apply(screen.id, pending.screen.current.id)
    }

    private static func describe(_ mode: CGDisplayMode) -> Mode {
        Mode(id: mode.ioDisplayModeID, width: mode.width, height: mode.height,
             pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight, hz: Int(mode.refreshRate.rounded()))
    }

    // The default list can omit the active HiDPI mode if a 1× mode shares its logical size.
    private static func allModes(_ id: CGDirectDisplayID) -> [CGDisplayMode]? {
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        return CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode]
    }

    static func mainScreen() -> Screen? {
        let id = CGMainDisplayID()
        guard let active = CGDisplayCopyDisplayMode(id),
              let modes = allModes(id) else { return nil }
        let current = describe(active)
        let candidates = modes.filter { $0.isUsableForDesktopGUI() }.map(describe)
        guard candidates.contains(where: { $0.id == current.id }) else { return nil }
        var options: [Mode] = [current]
        for mode in candidates.sorted(by: { $0.hz > $1.hz }) {
            if !options.contains(where: { $0.width == mode.width && $0.height == mode.height &&
                $0.pixelWidth == mode.pixelWidth && $0.pixelHeight == mode.pixelHeight }) {
                options.append(mode)
            }
        }
        return Screen(id: id, current: current, options: options.sorted { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight })
    }

    static func switchMode(_ display: CGDirectDisplayID, _ id: Int32) -> Bool {
        guard display == CGMainDisplayID(),
              let modes = allModes(display),
              let mode = modes.first(where: { $0.ioDisplayModeID == id && $0.isUsableForDesktopGUI() })
        else { return false }
        return CGDisplaySetDisplayMode(display, mode, nil) == .success
    }
}
