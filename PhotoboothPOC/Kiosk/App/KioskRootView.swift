import SwiftUI

/// The kiosk's root: guest screens (with the Status Light, which opens the PIN pad when held),
/// Operator Mode, or first-time setup. Injects `SessionFlow`, `PrintQueue`, `EventStore` and `KioskRouter` into the
/// environment for every screen.
struct KioskRootView: View {
    @Environment(AppEnvironment.self) private var env
    @AppStorage(CameraPlacement.defaultsKey) private var cameraPlacement = CameraPlacement.above
    @AppStorage(BoothOrientation.defaultsKey) private var boothOrientation = ""

    var body: some View {
        Group {
            switch env.router.mode {
            case .guest, .operatorPin:
                GuestLayer()
            case .operatorMode:
                OperatorModeView()
            case .onboarding:
                OnboardingView()
            }
        }
        .environment(env.flow)
        .environment(env.printQueue)
        .environment(env.store)
        .environment(env.router)
        .environment(\.cameraPlacement, cameraPlacement)
        .environment(\.boothTheme, env.store.event.look)
        .preferredColorScheme(.dark)
        .launchSplash()
        .task { await env.start() }
        .onAppear {
            Self.keepAwake()
            updateOrientation()
        }
        .onChange(of: env.router.mode) { updateOrientation() }
        // An automatic booth turns only between Sessions; the Operator's choice applies at once.
        .onChange(of: env.flow.screen == .attract) { updateOrientation() }
        .onChange(of: boothOrientation) { updateOrientation() }
        // The interface turned (by hand, on an iPad that ignores the app's orientations): lock it there if it fits.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in updateOrientation() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Self.keepAwake()
            updateOrientation()
        }
    }

    private func updateOrientation() {
        OrientationPolicy.update(operatorMode: env.router.mode.isOperatorFacing, inSession: env.flow.screen != .attract)
    }

    @Environment(\.scenePhase) private var scenePhase

    /// An unattended booth must never auto-lock mid-party.
    private static func keepAwake() {
        guard !KioskLaunch.isHostingUnitTests else { return }
        UIApplication.shared.isIdleTimerDisabled = true
    }
}

/// The guest screen for `flow.screen`, the Status Light, and the PIN pad
/// over the blurred guest layer. Sizes every guest screen for its window (`GuestMetrics`).
private struct GuestLayer: View {
    var body: some View {
        // Read the insets inside the safe area (a reader that ignores it reports none), then draw
        // the layer over the whole window.
        GeometryReader { proxy in
            let safe = proxy.safeAreaInsets
            let window = CGSize(width: proxy.size.width + safe.leading + safe.trailing,
                                height: proxy.size.height + safe.top + safe.bottom)
            let fit = GuestMetrics.fit(window)
            if fit < 1 {
                // A window smaller than the booth's: lay out at booth size, then shrink to fill it.
                let layout = CGSize(width: window.width / fit, height: window.height / fit)
                GuestLayerContent(metrics: GuestMetrics(size: layout, safeArea: safe), fit: fit)
                    .frame(width: layout.width, height: layout.height)
                    .scaleEffect(fit, anchor: .topLeading)
                    .frame(width: window.width, height: window.height, alignment: .topLeading)
                    .ignoresSafeArea()
            } else {
                GuestLayerContent(metrics: GuestMetrics(size: window, safeArea: safe))
                    .ignoresSafeArea()
            }
        }
    }
}

private struct GuestLayerContent: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(SessionFlow.self) private var flow
    @Environment(KioskRouter.self) private var router
    @Environment(EventStore.self) private var store
    @Environment(\.boothLook) private var look
    @Environment(\.cameraPlacement) private var cameraPlacement
    let metrics: GuestMetrics
    /// The scale the layer is drawn at in its window (`GuestMetrics.fit`); 1 unless it's shrunk.
    var fit: CGFloat = 1

    /// When the current hold on the Status Light began; nil when nobody is holding it.
    @State private var holdStart: Date?
    @State private var holdsBegun = 0
    @State private var holdsFired = 0
    @State private var orientation = InterfaceOrientation.current

    var body: some View {
        let showingPIN = router.mode == .operatorPin
        ZStack {
            // As an overlay on a screen-sized base, an oversized screen can't widen the ZStack.
            Color.black
                .overlay {
                    // No cross-screen transition: the old screen is removed at once, so a fade-in
                    // dips to black, and the one shared live preview can't be in both screens.
                    // Screens animate their own content in.
                    GuestScreenView()
                        .blur(radius: showingPIN ? 40 : 0)
                        .allowsHitTesting(!showingPIN)
                }
                .clipped()

            if !showingPIN {
                // One clock for the ring and the cue, so they agree on how long is left.
                TimelineView(.animation(paused: holdStart == nil)) { context in
                    let progress = holdStart.map { min(1, context.date.timeIntervalSince($0) / OperatorEntryHold.durationSeconds) } ?? 0
                    ZStack {
                        StatusLightView(level: env.statusLevel, holdProgress: progress)
                            .position(metrics.statusLightCenter)
                        if holdStart != nil {
                            OperatorHoldCue(progress: progress)
                                .position(OperatorHoldCue.center(light: metrics.statusLightCenter, metrics: metrics))
                                .transition(.opacity)
                        }
                    }
                }
                .allowsHitTesting(false)

                // Once, after first-time setup: where the way into Operator Mode is.
                if store.operatorHoldHintPending, holdStart == nil, flow.screen == .attract {
                    OperatorHoldHint { store.operatorHoldHintPending = false }
                        .position(OperatorHoldHint.center(light: metrics.statusLightCenter, metrics: metrics))
                        .transition(.opacity)
                }

                // A stable handle for UI tests: the current guest screen, whatever each screen draws.
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityIdentifier("guestScreen")
                    .accessibilityValue(flow.screen.name)
                    .allowsHitTesting(false)

                // Which way the guest layer faces, as the app lays it out. A held booth (`OrientationLock`)
                // can face against the device, and UI tests read frames in the device's coordinates.
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityIdentifier("guestLayout")
                    .accessibilityValue(metrics.isPortrait ? "portrait" : "landscape")
                    .allowsHitTesting(false)
            } else {
                OperatorPinView()
            }
        }
        .background(Color.black)
        .ignoresSafeArea()
        .background {
            // The hold recognizer works in window points, so shrink the zone with the layer.
            OperatorEntryHoldView(zone: metrics.operatorHoldZone.applying(CGAffineTransform(scaleX: fit, y: fit)), onBegan: beginHold, onEnded: endHold, onFired: fireHold)
                .allowsHitTesting(false)
        }
        .environment(\.guestMetrics, metrics)
        .environment(\.boothLook, look.sized(for: metrics))
        .environment(\.cameraPlacement, effectivePlacement)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onChange(of: showingPIN) { _, _ in endHold() }
        // A tap when the hold registers and when it opens the PIN pad (iPhone; the iPad has no haptics).
        .sensoryFeedback(.impact(weight: .light), trigger: holdsBegun)
        .sensoryFeedback(.success, trigger: holdsFired)
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            orientation = InterfaceOrientation.current
        }
        // Back from portrait Operator Mode the interface turns without the device moving.
        .onChange(of: metrics.size) { orientation = InterfaceOrientation.current }
    }

    /// Where guests should look. The Operator's setting describes the Main Camera; when a phone's
    /// front camera is in use (the Fallback Camera, or recording a Guestbook Message), the lens is in
    /// the phone's top edge, whichever way that faces.
    private var effectivePlacement: CameraPlacement {
        guard metrics.isCompact, usesFrontCamera, let side = orientation.frontCameraSide else { return cameraPlacement }
        return side
    }

    private var usesFrontCamera: Bool {
        if env.switchingCamera?.isFallbackCamera == true { return true }
        return (env.recorder as? AvailableGuestbookRecorder)?.isPrepared == true
    }

    private func beginHold() {
        holdStart = Date()
        holdsBegun += 1
    }

    private func endHold() {
        withAnimation(.easeOut(duration: 0.15)) { holdStart = nil }
    }

    private func fireHold() {
        holdsFired += 1
        endHold()
        router.requestOperatorMode()
    }
}

/// The window scene's interface orientation, for where a phone's front camera sits.
private enum InterfaceOrientation {
    case portrait, landscapeLeft, landscapeRight, other

    @MainActor static var current: InterfaceOrientation {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        switch scene?.effectiveGeometry.interfaceOrientation {
        case .portrait: return .portrait
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        default: return .other
        }
    }

    /// A phone's front camera is in its top edge, which is on the right in landscape-left.
    var frontCameraSide: CameraPlacement? {
        switch self {
        case .portrait: return .above
        case .landscapeLeft: return .right
        case .landscapeRight: return .left
        case .other: return nil
        }
    }
}

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

/// Routes `flow.screen` to its screen. Screens take no parameters; they read the flow.
private struct GuestScreenView: View {
    @Environment(SessionFlow.self) private var flow

    var body: some View {
        Group {
            switch flow.screen {
            case .attract: AttractScreen()
            case .photoChoice: SessionChoiceScreen(kind: .photo)
            case .gifChoice: SessionChoiceScreen(kind: .gif)
            case .gifCountdown, .gifCapture: GifCaptureScreen()
            case .gifReview: GifReviewScreen()
            case .countdown: CountdownScreen()
            case .shotMoment: ShotMomentScreen()
            case .makingPrint: MakingPrintScreen()
            case .review: ReviewScreen()
            case .getReady: GetReadyScreen()
            case .recording: RecordingScreen()
            case .playback: PlaybackScreen()
            case .thankYou: ThankYouScreen()
            case .hangOn: HangOnScreen()
            case .breather: BreatherScreen()
            case .quickReview: QuickReviewScreen()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

