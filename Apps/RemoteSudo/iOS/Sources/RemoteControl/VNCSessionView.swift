import KcSecretDesign
import KcSecretDomain
import KcSecretProtocol
import RFBKit
import SwiftUI

/// Fullscreen remote Mac session view hosting the Metal viewport, status HUD, error/reconnect
/// overlays, and the compact on-screen modifier bar. HUD chrome is the only place that uses materials.
struct VNCSessionView: View {
    @State private var session: VNCSessionController
    @State private var username: String
    @State private var password = ""
    @State private var isHUDCollapsed = false
    @AppStorage("remotesudo.vnc.hudCorner") private var hudCornerRaw = HUDCorner.bottomTrailing.rawValue
    @State private var hudDragOffset: CGSize = .zero
    @State private var hudAreaSize: CGSize = .zero
    @AppStorage("remotesudo.vnc.portraitFitHeight") private var portraitFitHeight = true
    @State private var isPortrait = false
    @State private var portraitFitApplied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var showingResolution = false
    @State private var showsStatistics = false
    @AppStorage("remotesudo.vnc.autoRestoreResolution") private var autoRestoreResolution = true
    @State private var originalDisplayModeID: Int32?
    @State private var pendingPreview: (token: UUID, label: String, isPortrait: Bool)?
    /// Kept portrait monitor on the Mac; renewed while this view exists, removed when it closes.
    @State private var portraitToken: UUID?
    @State private var portraitRenewTask: Task<Void, Never>?
    @State private var safeAreaSize: CGSize = .zero
    @State private var resolutionNotice: String?
    @State private var resolutionTask: Task<Void, Never>?
    let displayRequest: @MainActor (DisplayControl.Action) async throws -> DisplayControl.Result
    let onBeforeReconnect: (@MainActor () async -> Void)?
    let onClose: () -> Void

    init(
        profile: RemoteHostProfile,
        displayRequest: @escaping @MainActor (DisplayControl.Action) async throws -> DisplayControl.Result,
        passwordProvider: @escaping @MainActor (RemoteHostProfile) async throws -> String,
        onConnected: @escaping @MainActor (UUID) -> Void,
        transportFactory: @escaping @Sendable (String, UInt16, TimeInterval) -> any RFBTransport = { host, port, timeout in
            NWConnectionTransport(host: host, port: port, connectTimeoutSeconds: timeout)
        },
        onBeforeReconnect: (@MainActor () async -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        _username = State(initialValue: profile.username)
        self._session = State(
            initialValue: VNCSessionController(
                profile: profile,
                passwordProvider: passwordProvider,
                onConnected: onConnected,
                transportFactory: transportFactory
            )
        )
        self.displayRequest = displayRequest
        self.onBeforeReconnect = onBeforeReconnect
        self.onClose = onClose
    }

    var body: some View {
        ZStack {
            DesignTokens.Colors.canvas
                .ignoresSafeArea()

            if session.needsLogin {
                loginForm
            } else if session.isConnected {
                VNCViewportView(session: session)
                    .ignoresSafeArea()
                controls
                if isHUDCollapsed {
                    collapsedHUDButton
                }
                if session.showDisplayHelp {
                    overlayPanel {
                        Text(session.framesReceived == 0 ? "Mac 화면을 기다리고 있습니다" : "Mac 화면이 계속 검게 보이나요?")
                            .font(DesignTokens.Typography.headline)
                        Text("Mac을 깨운 뒤 새로고침하세요. 계속 검으면 Mac의 화면 공유 또는 원격 관리를 다시 켠 뒤 재연결하세요.")
                            .font(DesignTokens.Typography.subheadline)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: IOSLayout.popoverWidth)
                        HStack(spacing: DesignTokens.Spacing.md) {
                            Button("닫기") { session.showDisplayHelp = false }
                            Button("새로고침") { session.requestFullRefresh() }
                            Button("재연결") { session.connect(beforeDial: onBeforeReconnect) }
                        }
                        .buttonStyle(.bordered)
                    }
                }
            } else {
                statusOverlay
                // Screen Sharing may drop while the Mac display changes: keep the confirm buttons reachable.
                VStack {
                    previewBanners
                    Spacer()
                }
                .padding(.top, DesignTokens.Spacing.md)
            }
        }
        .environment(\.colorScheme, .dark)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        // The Mac Dock sits on the bottom edge: the first swipe there stays with the remote screen.
        .defersSystemGestures(on: .bottom)
        .onGeometryChange(for: Bool.self) { $0.size.height > $0.size.width } action: { isPortrait = $0 }
        .onGeometryChange(for: CGSize.self) { proxy in
            CGSize(width: proxy.size.width - proxy.safeAreaInsets.leading - proxy.safeAreaInsets.trailing,
                   height: proxy.size.height - proxy.safeAreaInsets.top - proxy.safeAreaInsets.bottom)
        } action: { safeAreaSize = $0 }
        .onChange(of: isPortrait) { applyPortraitFit() }
        .onChange(of: portraitFitHeight) { applyPortraitFit() }
        .onChange(of: session.remoteSize) { applyPortraitFit() }
        .onChange(of: session.remoteTouchCount) { collapseHUDForRemoteTouch() }
        .designMotion(trigger: session.lastClipboardNotice)
        .sheet(isPresented: $showingResolution) {
            MacResolutionSheet(request: displayRequest)
                .presentationDetents([.medium, .large])
        }
        .onChange(of: session.isConnected) { _, connected in
            if !connected { showingResolution = false }
        }
        .onAppear { session.connect() }
        .onDisappear {
            password = ""
            resolutionTask?.cancel()
            restoreResolutionOnExitIfNeeded()
            session.disconnect()
        }
    }

    private var loginForm: some View {
        NavigationStack {
            Form {
                Section("접속할 Mac") {
                    Text(session.profile.displayTitle)
                    Text(session.profile.endpointSummary)
                        .font(DesignTokens.Typography.caption2Mono)
                }
                Section {
                    if let notice = session.loginNotice {
                        Text(notice).foregroundStyle(DesignTokens.Colors.warning)
                    }
                    if session.profile.authKind.requiresUsername {
                        TextField("Mac 계정 이름", text: $username)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    SecureField(session.profile.authKind.requiresUsername ? "Mac 로그인 암호" : "VNC 암호", text: $password)
                        .textContentType(.password)
                        .submitLabel(.go)
                        .onSubmit { login() }
                } footer: {
                    Text("입력한 정보는 이번 연결에만 사용합니다. 저장하려면 Mac 카드에서 연결을 편집하세요.")
                }
                Button("로그인", action: login)
                    .disabled(!canLogin)
            }
            .navigationTitle("화면 제어")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("취소", action: onClose)
                }
            }
        }
    }

    private var canLogin: Bool {
        !password.isEmpty && (!session.profile.authKind.requiresUsername ||
            !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func login() {
        guard canLogin else { return }
        session.connect(username: username, password: password)
        password = ""
    }

    private var controls: some View {
        VStack(spacing: DesignTokens.Spacing.sm) {
            if !isHUDCollapsed {
                topStatusBar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            previewBanners
            if showsStatistics, let debugLine = session.debugTelemetrySummary {
                HStack(spacing: DesignTokens.Spacing.sm) {
                    Text(debugLine)
                        .font(DesignTokens.Typography.caption2Mono)
                        .foregroundStyle(DesignTokens.Colors.textSecondary)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: DesignTokens.Spacing.xs)
                    Button("Zlib") {
                        session.switchEncodingsAndRefresh([.zlib, .copyRect, .raw, .desktopSize])
                    }
                    .font(DesignTokens.Typography.caption2Mono)
                    .buttonStyle(.bordered)
                    Button("Raw") {
                        session.switchEncodingsAndRefresh([.raw, .copyRect, .desktopSize])
                    }
                    .font(DesignTokens.Typography.caption2Mono)
                    .buttonStyle(.bordered)
                    Button("ZRLE") {
                        session.switchEncodingsAndRefresh([.zrle, .copyRect, .raw, .desktopSize])
                    }
                    .font(DesignTokens.Typography.caption2Mono)
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, DesignTokens.Spacing.xs)
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.md, style: .continuous))
                .padding(.horizontal, DesignTokens.Spacing.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer()
            if !isHUDCollapsed {
                VNCModifierBar(session: session) {
                    session.disconnect()
                    onClose()
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    @ViewBuilder
    private var previewBanners: some View {
            if let preview = pendingPreview {
                HStack(spacing: DesignTokens.Spacing.sm) {
                    Image(systemName: "display")
                        .foregroundStyle(DesignTokens.Colors.accent)
                        .accessibilityHidden(true)
                    Text("\(preview.label) 적용됨 (30초 내 유지하지 않으면 자동 복원)")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Colors.textPrimary)
                    Spacer(minLength: DesignTokens.Spacing.xs)
                    Button("유지") { confirmPreview(keep: true) }
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .tint(DesignTokens.Colors.accent)
                    Button("되돌리기") { confirmPreview(keep: false) }
                        .font(DesignTokens.Typography.caption)
                        .buttonStyle(.bordered)
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, DesignTokens.Spacing.xs)
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.md, style: .continuous))
                .padding(.horizontal, DesignTokens.Spacing.lg)
            } else if let resolutionNotice {
                HStack(spacing: DesignTokens.Spacing.sm) {
                    Text(resolutionNotice)
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Colors.textSecondary)
                    Spacer(minLength: DesignTokens.Spacing.xs)
                    Button("닫기") { self.resolutionNotice = nil }
                        .font(DesignTokens.Typography.caption)
                        .buttonStyle(.bordered)
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, DesignTokens.Spacing.xs)
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.md, style: .continuous))
                .padding(.horizontal, DesignTokens.Spacing.lg)
            }
    }

    private var stateTone: RemoteSudoStatusTone {
        switch session.connectionState {
        case .connected: return .success
        case .connecting, .authenticating: return .neutral
        case .failed: return .danger
        case .disconnected: return .warning
        }
    }

    private var stateSymbol: String {
        switch session.connectionState {
        case .connected: return "checkmark.circle.fill"
        case .connecting, .authenticating: return "arrow.triangle.2.circlepath"
        case .failed: return "exclamationmark.triangle.fill"
        case .disconnected: return "bolt.slash.fill"
        }
    }

    private var topStatusBar: some View {
        HStack(spacing: DesignTokens.Spacing.rowGap) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                Image(systemName: stateSymbol)
                    .foregroundStyle(stateTone.foregroundColor)
                    .accessibilityHidden(true)
                // Two lines so the connection detail keeps its width next to the buttons in portrait.
                VStack(alignment: .leading, spacing: 0) {
                    Text(session.profile.displayTitle)
                        .font(DesignTokens.Typography.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(session.statusLabel)
                        .font(DesignTokens.Typography.caption)
                        .monospacedDigit()
                        .foregroundStyle(DesignTokens.Colors.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .padding(.horizontal, DesignTokens.Spacing.md)
            .padding(.vertical, DesignTokens.Spacing.sm)
            .background(.ultraThinMaterial)
            .clipShape(Capsule())
            .accessibilityElement(children: .combine)

            if let notice = session.lastClipboardNotice {
                Label(notice, systemImage: "doc.on.clipboard.fill")
                    .font(DesignTokens.Typography.caption.weight(.medium))
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .padding(.vertical, DesignTokens.Spacing.sm)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                    .transition(.opacity)
            }

            Spacer()

            if session.isConnected {
                Menu {
                    Button("전체 보기", systemImage: "arrow.down.right.and.arrow.up.left") {
                        session.resetZoom()
                    }
                    Button("화면 채우기", systemImage: "arrow.up.left.and.arrow.down.right") {
                        session.renderer.transform.fill()
                    }
                    Toggle("세로 모드에서 높이 맞춤", isOn: $portraitFitHeight)
                    Toggle("전송 통계", isOn: $showsStatistics)
                    Divider()
                    Picker(
                        "화질",
                        selection: Binding(
                            get: { session.colorQuality },
                            set: { session.setColorQuality($0) }
                        )
                    ) {
                        ForEach(VNCColorQuality.allCases) { quality in
                            Text(quality.label).tag(quality)
                        }
                    }
                    Divider()
                    Menu("원격 해상도", systemImage: "display") {
                        Button("고속 (1280×720 · 전송량↓)") {
                            applyResolutionPreset(targetWidth: 1280)
                        }
                        Button("표준 (1920×1080)") {
                            applyResolutionPreset(targetWidth: 1920)
                        }
                        if originalDisplayModeID != nil {
                            Button("원래 해상도로 복원", systemImage: "arrow.uturn.backward") {
                                restoreOriginalResolution()
                            }
                        }
                        Divider()
                        if portraitToken != nil {
                            Button("세로 모니터 끄기", systemImage: "rectangle.portrait.slash") { endPortrait() }
                        } else {
                            ForEach(PortraitPreset.allCases, id: \.self) { preset in
                                let size = portraitSize(preset)
                                Button(size.map { "세로 모니터 · \(preset.title) (\($0.width)×\($0.height))" } ?? "세로 모니터 · \(preset.title)",
                                       systemImage: "rectangle.portrait") {
                                    applyPortrait(preset)
                                }
                                .disabled(size == nil)
                            }
                        }
                        Divider()
                        Toggle("연결 종료 시 원래 해상도 복원", isOn: $autoRestoreResolution)
                        Button("세부 해상도 목록…", systemImage: "list.bullet") {
                            showingResolution = true
                        }
                    }
                } label: {
                    Label("화면 크기", systemImage: "arrow.up.left.and.arrow.down.right.circle.fill")
                        .labelStyle(.iconOnly)
                        .font(DesignTokens.Typography.title)
                        .frame(minWidth: IOSLayout.minTapTarget, minHeight: IOSLayout.minTapTarget)
                        .background(.ultraThinMaterial)
                        .clipShape(Circle())
                }
                Button {
                    session.requestFullRefresh()
                } label: {
                    Label("화면 새로고침", systemImage: "arrow.clockwise.circle.fill")
                        .labelStyle(.iconOnly)
                        .font(DesignTokens.Typography.title)
                        .frame(minWidth: IOSLayout.minTapTarget, minHeight: IOSLayout.minTapTarget)
                        .background(.ultraThinMaterial)
                        .clipShape(Circle())
                }
            }

            Button {
                setHUDCollapsed(true)
            } label: {
                Label("제어 막대 접기", systemImage: "chevron.down.circle.fill")
                .labelStyle(.iconOnly)
                .font(DesignTokens.Typography.title)
                .frame(minWidth: IOSLayout.minTapTarget, minHeight: IOSLayout.minTapTarget)
                .background(.ultraThinMaterial)
                .clipShape(Circle())
            }
            // No Esc shortcut here: hardware Esc must reach the remote Mac.
        }
        .padding(.horizontal, DesignTokens.Spacing.lg)
        .padding(.top, DesignTokens.Spacing.md)
    }

    private var hudCorner: HUDCorner {
        HUDCorner(rawValue: hudCornerRaw) ?? .bottomTrailing
    }

    private static let hudSpace = "vncHUD"

    /// Collapsed HUD: one round button the user can drag to any corner, away from the Dock or menu bar.
    private var collapsedHUDButton: some View {
        Button {
            setHUDCollapsed(false)
        } label: {
            Label("제어 막대 보기", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .font(DesignTokens.Typography.headline)
                .foregroundStyle(DesignTokens.Colors.textPrimary)
                .frame(width: IOSLayout.minTapTarget, height: IOSLayout.minTapTarget)
                .background(.ultraThinMaterial)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(DesignTokens.Colors.border, lineWidth: IOSLayout.cardBorderWidth))
        }
        .buttonStyle(.plain)
        .accessibilityHint("끌어서 다른 모서리로 옮길 수 있습니다.")
        .offset(hudDragOffset)
        .highPriorityGesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .named(Self.hudSpace))
                .onChanged { hudDragOffset = $0.translation }
                .onEnded { value in
                    withAnimation(DesignTokens.Motion.standard(reduceMotion: reduceMotion)) {
                        hudCornerRaw = HUDCorner.nearest(to: value.location, in: hudAreaSize).rawValue
                        hudDragOffset = .zero
                    }
                }
        )
        .padding(DesignTokens.Spacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: hudCorner.alignment)
        .coordinateSpace(.named(Self.hudSpace))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { hudAreaSize = $0 }
        .transition(.opacity.combined(with: .scale))
    }

    private func setHUDCollapsed(_ collapsed: Bool) {
        guard isHUDCollapsed != collapsed else { return }
        withAnimation(DesignTokens.Motion.standard(reduceMotion: reduceMotion)) {
            isHUDCollapsed = collapsed
        }
    }

    /// Touching the remote screen collapses the HUD at once, unless the bar is still in use:
    /// a held modifier, the software keyboard, or VoiceOver (which needs stable targets).
    private func collapseHUDForRemoteTouch() {
        guard session.stickyModifiers.isEmpty,
              !session.isSoftwareKeyboardVisible,
              !voiceOverEnabled else { return }
        setHUDCollapsed(true)
    }

    /// In portrait, a landscape Mac screen fitted to the width is a thin strip. Fill the height
    /// instead; Trackpad mode already pans to keep the pointer in view. Undone on rotating back.
    private func applyPortraitFit() {
        let remote = session.remoteSize
        guard remote.width > 0, remote.height > 0 else {
            portraitFitApplied = false
            return
        }
        if isPortrait, portraitFitHeight, remote.width > remote.height {
            guard !portraitFitApplied else { return }
            session.renderer.transform.fill()
            portraitFitApplied = true
        } else if portraitFitApplied {
            if session.renderer.transform.fillsView { session.resetZoom() }
            portraitFitApplied = false
        }
    }

    @ViewBuilder
    private var statusOverlay: some View {
        switch session.connectionState {
        case .connecting, .authenticating:
            overlayPanel {
                ProgressView()
                    .controlSize(.large)
                Text(session.statusLabel)
                    .font(DesignTokens.Typography.headline)
                    .multilineTextAlignment(.center)
                Button("취소") {
                    session.disconnect()
                    onClose()
                }
                .buttonStyle(.bordered)
            }

        case .failed(let message):
            overlayPanel {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(DesignTokens.Typography.display)
                    .foregroundStyle(DesignTokens.Colors.warning)
                Text("연결하지 못했습니다")
                    .font(DesignTokens.Typography.headline)
                Text(message)
                    .font(DesignTokens.Typography.subheadline)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: IOSLayout.popoverWidth)
                Text(session.profile.endpointSummary)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: IOSLayout.popoverWidth)
                recoveryButtons
            }

        case .disconnected:
            overlayPanel {
                Image(systemName: "bolt.slash.fill")
                    .font(DesignTokens.Typography.display)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
                Text("연결이 끊겼습니다")
                    .font(DesignTokens.Typography.headline)
                recoveryButtons
            }

        case .connected:
            EmptyView()
        }
    }

    private var recoveryButtons: some View {
        HStack(spacing: DesignTokens.Spacing.md) {
            Button("호스트 목록") {
                session.disconnect()
                onClose()
            }
            .buttonStyle(.bordered)
            Button("재연결") {
                session.connect(beforeDial: onBeforeReconnect)
            }
            .buttonStyle(.borderedProminent)
            .tint(DesignTokens.Colors.accent)
        }
    }

    private func overlayPanel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: DesignTokens.Spacing.md, content: content)
            .padding(DesignTokens.Spacing.xl)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.sheet, style: .continuous))
    }

    private func applyResolutionPreset(targetWidth: Int) {
        resolutionTask?.cancel()
        resolutionNotice = "Mac 해상도를 변경하는 중…"
        resolutionTask = Task {
            do {
                let listReply = try await displayRequest(.list)
                guard !Task.isCancelled else { return }
                guard case let .modes(token, current, options) = listReply else {
                    if case let .failed(message) = listReply {
                        resolutionNotice = message
                    } else {
                        resolutionNotice = "Mac 해상도 목록을 가져오지 못했습니다."
                    }
                    return
                }
                guard let target = DisplayControl.Mode.recommendedRemoteMode(in: options, targetWidth: targetWidth) else {
                    resolutionNotice = "적용할 수 있는 해상도를 찾지 못했습니다."
                    return
                }
                if target.id == current {
                    resolutionNotice = "이미 \(target.pixelWidth)×\(target.pixelHeight) 해상도입니다."
                    return
                }
                if originalDisplayModeID == nil {
                    originalDisplayModeID = current
                }
                let previewReply = try await displayRequest(.preview(token: token, mode: target.id))
                guard !Task.isCancelled else { return }
                switch previewReply {
                case let .previewing(previewToken):
                    resolutionNotice = nil
                    pendingPreview = (token: previewToken, label: "\(target.pixelWidth)×\(target.pixelHeight)", isPortrait: false)
                case let .failed(message):
                    resolutionNotice = message
                default:
                    resolutionNotice = nil
                }
            } catch DisplayControl.Failure.untrusted {
                resolutionNotice = "Mac과 이 기기의 페어링을 확인하세요."
            } catch {
                guard !Task.isCancelled else { return }
                resolutionNotice = "Mac에 연결하지 못했습니다. Mac에서 RemoteSudo가 실행 중인지 확인하세요."
            }
        }
    }

    private func portraitSize(_ preset: PortraitPreset) -> (width: Int, height: Int)? {
        DisplayControl.Portrait.size(
            fitting: (width: Double(safeAreaSize.width), height: Double(safeAreaSize.height)),
            scale: preset.scale
        )
    }

    /// Adds a virtual portrait monitor on the Mac sized to this device's safe area. The physical
    /// displays mirror it, so Screen Sharing sends only the portrait screen.
    private func applyPortrait(_ preset: PortraitPreset) {
        guard let size = portraitSize(preset) else { return }
        resolutionTask?.cancel()
        resolutionNotice = "Mac에 세로 모니터를 만드는 중…"
        resolutionTask = Task {
            do {
                let listReply = try await displayRequest(.list)
                guard !Task.isCancelled else { return }
                guard case let .modes(token, _, _) = listReply else {
                    if case let .failed(message) = listReply {
                        resolutionNotice = message
                    } else {
                        resolutionNotice = "Mac 화면 정보를 가져오지 못했습니다."
                    }
                    return
                }
                let reply = try await displayRequest(.portrait(token: token, width: size.width, height: size.height))
                guard !Task.isCancelled else { return }
                switch reply {
                case let .previewing(ticket):
                    resolutionNotice = nil
                    pendingPreview = (token: ticket, label: "세로 모니터 \(size.width)×\(size.height)", isPortrait: true)
                case let .failed(message):
                    resolutionNotice = message
                default:
                    resolutionNotice = nil
                }
            } catch DisplayControl.Failure.untrusted {
                resolutionNotice = "Mac과 이 기기의 페어링을 확인하세요."
            } catch {
                guard !Task.isCancelled else { return }
                resolutionNotice = "Mac에 연결하지 못했습니다. Mac에서 RemoteSudo가 실행 중인지 확인하세요."
            }
        }
    }

    private func startPortraitRenewal(_ token: UUID) {
        portraitToken = token
        portraitRenewTask?.cancel()
        let request = displayRequest
        portraitRenewTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(DisplayControl.Portrait.renewInterval))
                guard !Task.isCancelled else { return }
                // A network error is retried on the next tick; only a refusal ends it here.
                if case .some(.failed) = try? await request(.renew(token: token)) {
                    guard portraitToken == token else { return }
                    portraitToken = nil
                    resolutionNotice = "Mac에서 세로 모니터가 꺼졌습니다."
                    return
                }
            }
        }
    }

    private func endPortrait() {
        guard let token = portraitToken else { return }
        portraitToken = nil
        portraitRenewTask?.cancel()
        resolutionTask?.cancel()
        resolutionNotice = "세로 모니터를 끄는 중…"
        resolutionTask = Task {
            let reply = try? await displayRequest(.restore(token: token))
            guard !Task.isCancelled else { return }
            if case let .some(.failed(message)) = reply {
                resolutionNotice = message
            } else {
                resolutionNotice = reply == nil ? "세로 모니터를 끄지 못했습니다. 잠시 뒤 Mac이 자동으로 끕니다." : "세로 모니터를 껐습니다."
            }
        }
    }

    private func confirmPreview(keep: Bool) {
        guard let preview = pendingPreview else { return }
        pendingPreview = nil
        resolutionTask?.cancel()
        resolutionTask = Task {
            do {
                let reply = try await displayRequest(keep ? .keep(token: preview.token) : .restore(token: preview.token))
                guard !Task.isCancelled else { return }
                if case let .failed(message) = reply {
                    resolutionNotice = message
                } else if preview.isPortrait {
                    if keep {
                        resolutionNotice = nil
                        startPortraitRenewal(preview.token)
                    } else {
                        resolutionNotice = "세로 모니터를 껐습니다."
                    }
                } else if !keep {
                    originalDisplayModeID = nil
                    resolutionNotice = "이전 해상도로 복원했습니다."
                } else {
                    resolutionNotice = nil
                }
            } catch {
                guard !Task.isCancelled else { return }
                resolutionNotice = "해상도 확정 요청을 보내지 못했습니다."
            }
        }
    }

    private func restoreOriginalResolution() {
        guard let originalID = originalDisplayModeID else { return }
        if let preview = pendingPreview {
            confirmPreview(keep: false)
            return
        }
        resolutionTask?.cancel()
        resolutionNotice = "원래 해상도로 복원하는 중…"
        resolutionTask = Task {
            do {
                let listReply = try await displayRequest(.list)
                guard !Task.isCancelled else { return }
                guard case let .modes(token, current, _) = listReply else {
                    resolutionNotice = "원래 해상도를 복원하지 못했습니다."
                    return
                }
                if current == originalID {
                    originalDisplayModeID = nil
                    resolutionNotice = "이미 원래 해상도입니다."
                    return
                }
                if case let .previewing(previewToken) = try await displayRequest(.preview(token: token, mode: originalID)) {
                    _ = try await displayRequest(.keep(token: previewToken))
                    originalDisplayModeID = nil
                    resolutionNotice = "원래 해상도로 복원했습니다."
                }
            } catch {
                guard !Task.isCancelled else { return }
                resolutionNotice = "원래 해상도를 복원하지 못했습니다."
            }
        }
    }

    private func restoreResolutionOnExitIfNeeded() {
        let previewToken = pendingPreview?.token
        let originalID = autoRestoreResolution ? originalDisplayModeID : nil
        // The portrait monitor always ends with the session; the Mac also drops it when renewals stop.
        let portrait = portraitToken
        portraitToken = nil
        portraitRenewTask?.cancel()
        pendingPreview = nil
        originalDisplayModeID = nil
        guard previewToken != nil || originalID != nil || portrait != nil else { return }
        let request = displayRequest
        Task { @MainActor in
            if let portrait {
                _ = try? await request(.restore(token: portrait))
            }
            if let previewToken {
                _ = try? await request(.restore(token: previewToken))
                return
            }
            guard let originalID else { return }
            guard case let .modes(token, current, _) = try? await request(.list),
                  current != originalID,
                  case let .previewing(nextToken) = try? await request(.preview(token: token, mode: originalID))
            else { return }
            _ = try? await request(.keep(token: nextToken))
        }
    }
}

private enum PortraitPreset: CaseIterable {
    case large, wide

    var title: String {
        switch self {
        case .large: return "크게"
        case .wide: return "넓게"
        }
    }

    /// Mac pixels per iPhone point: lower shows larger text, higher fits more on the screen.
    var scale: Double {
        switch self {
        case .large: return 2.0
        case .wide: return 2.5
        }
    }
}

private enum HUDCorner: String {
    case topLeading, topTrailing, bottomLeading, bottomTrailing

    var alignment: Alignment {
        switch self {
        case .topLeading: return .topLeading
        case .topTrailing: return .topTrailing
        case .bottomLeading: return .bottomLeading
        case .bottomTrailing: return .bottomTrailing
        }
    }

    static func nearest(to point: CGPoint, in size: CGSize) -> HUDCorner {
        let leading = point.x < size.width / 2
        let top = point.y < size.height / 2
        switch (top, leading) {
        case (true, true): return .topLeading
        case (true, false): return .topTrailing
        case (false, true): return .bottomLeading
        case (false, false): return .bottomTrailing
        }
    }
}

private struct MacResolutionSheet: View {
    let request: @MainActor (DisplayControl.Action) async throws -> DisplayControl.Result
    @Environment(\.dismiss) private var dismiss
    @State private var result: DisplayControl.Result?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                switch result {
                case let .modes(token, current, options):
                    Section {
                        ForEach(options) { mode in
                            Button {
                                run(.preview(token: token, mode: mode.id))
                            } label: {
                                HStack {
                                    Text("\(mode.width.description) × \(mode.height.description)")
                                        .monospacedDigit()
                                    if mode.pixelWidth > mode.width { Text("HiDPI") }
                                    if mode.hz > 0 { Text("\(mode.hz) Hz") }
                                    Spacer()
                                    if current == mode.id { Image(systemName: "checkmark") }
                                }
                            }
                            .disabled(current == mode.id)
                        }
                    } header: {
                        Text("Mac 주 모니터")
                    } footer: {
                        Text("Mac의 실제 화면도 바뀝니다. 전송량을 줄이려면 HiDPI 표시가 없는 낮은 해상도를 선택하세요.")
                    }
                case .previewing(let token):
                    Text("화면이 잘 보이나요? 변경한 뒤 30초 안에 유지하지 않으면 이전 해상도로 돌아갑니다.")
                    Button("이 해상도 유지") { run(.keep(token: token)) }
                    Button("이전 해상도로 복원") { run(.restore(token: token)) }
                case .failed(let message):
                    Text(message)
                    Button("다시 확인") { run(.list) }
                case .done:
                    Text("해상도 설정을 완료했습니다.")
                case nil:
                    ProgressView("Mac에 요청 중…")
                }
            }
            .navigationTitle("Mac 해상도")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { dismiss() }
                }
            }
        }
        .onAppear { run(.list) }
        .onDisappear { operation?.cancel() }
    }

    private func run(_ action: DisplayControl.Action) {
        operation?.cancel()
        result = nil
        operation = Task {
            do {
                let reply = try await request(action)
                guard !Task.isCancelled else { return }
                result = reply
                if case .done = reply { dismiss() }
            } catch DisplayControl.Failure.untrusted {
                result = .failed("Mac과 이 기기의 페어링을 확인하고 기기 목록을 동기화하세요.")
            } catch {
                guard !Task.isCancelled else { return }
                result = .failed("Mac에 연결하지 못했습니다. Mac에서 RemoteSudo가 실행 중인지 확인한 뒤 다시 확인하세요.")
            }
        }
    }
}
