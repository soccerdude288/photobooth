import Observation
import SwiftUI

/// A stand-in Main Camera the booth can carry on with: the device's front camera.
/// `SwitchingMainCamera` starts it only while it is needed (the iPad generally can't run the front
/// camera and the Capture Card at the same time) and stops it when the Sony is back.
@MainActor
protocol FallbackCamera: MainCamera {
    /// Starts the camera. `connection` becomes `.connected` once it can take Shots, or `.gone` if it can't.
    func activate() async
    /// Stops the camera and releases it.
    func deactivate()
    /// A fresh live preview, mirrored like a selfie camera, filling its frame.
    func makePreviewView() -> AnyView
    /// The system paused the camera; it comes back by itself (`activate()` waits for that).
    var isInterrupted: Bool { get }
}

/// Which camera the booth should use. Booth-level, persisted, set by the Operator on the Status dashboard.
enum CameraMode: String, CaseIterable, Identifiable, Sendable {
    /// The front camera takes over by itself when the Main Camera stays gone, and hands back when it returns.
    case auto
    /// Never the front camera, even if the Main Camera is gone.
    case mainCamera
    /// The front camera now, even if the Main Camera is fine.
    case ipadCamera

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: "Auto"
        case .mainCamera: "Main Camera"
        case .ipadCamera: "Front camera"
        }
    }
}

/// Forwards to the real Main Camera while it is connected. When it has been unavailable for
/// `fallbackAfter` (about 60 s), or `firstFallbackAfter` if it hasn't connected since launch
/// (`launchCheck`, behind the launch splash),
/// the Fallback Camera takes over, silently for guests: this camera then
/// reports the fallback's connection and `isFallbackCamera = true`. When the Main Camera is back and
/// no Session is running, the fallback is stopped and the Main Camera used again.
///
/// The Operator can override that with a `CameraMode`. A change applies at once between Sessions;
/// during a Session it waits until the Session ends (`isModePending`), so the camera never switches mid-Session.
@Observable
@MainActor
final class SwitchingMainCamera: MainCamera {
    let primary: any MainCamera
    let fallback: any FallbackCamera

    /// Whether the Fallback Camera is the active camera (it may still be starting up or unavailable).
    private(set) var isFallbackActive = false

    /// What the Operator asked for. Persisted; may not be applied yet while a Session runs.
    private(set) var mode: CameraMode
    /// The mode `evaluate()` is acting on: `mode`, once no Session is running.
    private(set) var appliedMode: CameraMode
    /// The Operator's choice is waiting for the running Session to end.
    var isModePending: Bool { mode != appliedMode }

    /// How long a launch waits for the Main Camera before the fallback takes over (`LaunchSplash` covers it).
    static let launchCheck: Duration = .seconds(3)

    /// How long the Main Camera must be unavailable before the fallback takes over.
    @ObservationIgnored let fallbackAfter: Duration
    /// The same, while the Main Camera hasn't connected since launch.
    @ObservationIgnored let firstFallbackAfter: Duration
    /// How often a fallback that should be running but isn't (an error, not an interruption) is restarted.
    @ObservationIgnored let retryAfter: Duration
    /// Where decisions go; wired to the camera log by the app.
    @ObservationIgnored var log: (String) -> Void = { _ in }
    @ObservationIgnored let pollInterval: Duration
    /// True while a Session is running; the switch back waits for it to be false.
    @ObservationIgnored var isSessionRunning: () -> Bool = { false }

    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored static let modeKey = "cameraMode"
    @ObservationIgnored private var unavailableFor: (() -> Duration)?
    @ObservationIgnored private var primaryEverConnected = false
    /// Time since the fallback was last (re)started.
    @ObservationIgnored private var sinceFallbackStart: (() -> Duration)?
    @ObservationIgnored private var monitor: Task<Void, Never>?
    /// A front-camera Guestbook recorder has the front camera; `evaluate()` leaves the fallback alone.
    @ObservationIgnored private var reservedForGuestbook = false

    /// Hands the front camera to a Guestbook recorder: stops the fallback (if it is running) and
    /// returns once its session has let go of the device.
    func reserveFrontCamera() async {
        guard !reservedForGuestbook else { return }
        reservedForGuestbook = true
        if let front = fallback as? FrontFallbackCamera { await front.suspend() } else { fallback.deactivate() }
    }

    /// Takes the front camera back after the recorder has stopped its session, restarting the
    /// fallback if it is the active camera.
    func releaseFrontCamera() async {
        guard reservedForGuestbook else { return }
        reservedForGuestbook = false
        if isFallbackActive { await fallback.activate() }
    }

    init(primary: any MainCamera, fallback: any FallbackCamera, fallbackAfter: Duration = .seconds(60),
         firstFallbackAfter: Duration = launchCheck, retryAfter: Duration = .seconds(5),
         pollInterval: Duration = .seconds(1), clock: any Clock<Duration> = ContinuousClock(),
         defaults: UserDefaults = KioskLaunch.storage.defaults) {
        let saved = defaults.string(forKey: Self.modeKey).flatMap(CameraMode.init(rawValue:)) ?? .auto
        self.mode = saved
        self.appliedMode = saved
        self.defaults = defaults
        self.primary = primary
        self.fallback = fallback
        self.fallbackAfter = fallbackAfter
        self.firstFallbackAfter = firstFallbackAfter
        self.retryAfter = retryAfter
        self.pollInterval = pollInterval
        self.clock = clock
    }

    /// Starts watching the Main Camera. Idempotent.
    func start() {
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.evaluate()
                try? await self.clock.sleep(for: self.pollInterval)
            }
        }
    }

    /// Sets the camera mode and saves it. Applies now unless a Session is running.
    func setMode(_ newMode: CameraMode) async {
        mode = newMode
        defaults.set(newMode.rawValue, forKey: Self.modeKey)
        await evaluate()
    }

    /// One decision step; the monitor calls it every `pollInterval`.
    func evaluate() async {
        if reservedForGuestbook { return }
        if primary.connection == .connected { primaryEverConnected = true }
        if mode != appliedMode, !isSessionRunning() {
            appliedMode = mode
            unavailableFor = nil
        }
        switch appliedMode {
        case .auto: await evaluateAuto()
        case .mainCamera:
            if isFallbackActive, !isSessionRunning() {
                fallback.deactivate()
                isFallbackActive = false
            }
        case .ipadCamera:
            if !isFallbackActive {
                await startFallback("Front camera mode")
            } else {
                await restartFallbackIfDown()
            }
        }
    }

    private func startFallback(_ why: String) async {
        log("Switching to the front camera: \(why)")
        isFallbackActive = true
        sinceFallbackStart = stopwatch(clock)
        await fallback.activate()
    }

    /// An active fallback that went `.gone` (a runtime error) gets another start every `retryAfter`.
    /// An interrupted front camera ignores `activate()` until the interruption ends.
    private func restartFallbackIfDown() async {
        guard fallback.connection == .gone else { return }
        if let since = sinceFallbackStart, since() < retryAfter { return }
        sinceFallbackStart = stopwatch(clock)
        await fallback.activate()
    }

    private func evaluateAuto() async {
        if isFallbackActive {
            guard primary.connection == .connected, !isSessionRunning() else {
                await restartFallbackIfDown()
                return
            }
            log("Main Camera is back; leaving the front camera")
            fallback.deactivate()
            isFallbackActive = false
            unavailableFor = nil
        } else if primary.connection == .connected {
            unavailableFor = nil
        } else {
            if unavailableFor == nil { unavailableFor = stopwatch(clock) }
            let wait = primaryEverConnected ? fallbackAfter : firstFallbackAfter
            guard let elapsed = unavailableFor, elapsed() >= wait else { return }
            await startFallback("Main Camera unavailable for \(wait)")
        }
    }

    // MARK: - MainCamera

    private var current: any MainCamera { isFallbackActive ? fallback : primary }

    var connection: CameraConnection { current.connection }
    var displayName: String? { primary.displayName }
    var batteryPercent: Int? { primary.batteryPercent }
    var cardShotsRemaining: Int? { primary.cardShotsRemaining }
    var isOverheating: Bool { primary.isOverheating }
    var dialMode: DialMode? { primary.dialMode }
    var savesToCard: Bool? { primary.savesToCard }
    /// The Sony's, unless the front camera is standing in (it has no drive mode to report).
    var singleShotDrive: Bool? { current.singleShotDrive }
    /// The Sony's, unless the front camera is standing in (it has no focus mode to report).
    var focusModeName: String? { current.focusModeName }
    /// True only while the front camera is really standing in; a fallback that can't start is just "no camera".
    var isFallbackCamera: Bool { isFallbackActive && fallback.connection == .connected }
    /// The Operator forced the front camera (as applied), rather than it taking over on its own.
    var isFallbackForced: Bool { appliedMode == .ipadCamera && isFallbackCamera }
    var shutterLead: Duration { current.shutterLead }
    var shutterReleaseDelay: Duration { current.shutterReleaseDelay }

    func takeShot() async throws -> Shot { try await current.takeShot() }
    func prepareShot() { current.prepareShot() }
    func cancelPreparedShot() { current.cancelPreparedShot() }
    func refocus() { current.refocus() }
    func shutterPressed(within timeout: Duration) async -> Duration? { await current.shutterPressed(within: timeout) }
    func apply(_ profile: CameraProfile) async { await primary.apply(profile) }
}

/// The preview that goes with `SwitchingMainCamera`: the Fallback Camera's own preview while it is
/// standing in, otherwise `base` (Capture Card or USB live view).
@Observable
@MainActor
final class SwitchingPreviewSource: PreviewSource {
    let base: any PreviewSource
    let camera: SwitchingMainCamera

    init(base: any PreviewSource, camera: SwitchingMainCamera) {
        self.base = base
        self.camera = camera
    }

    var activeSource: PreviewSourceKind { camera.isFallbackCamera ? .fallbackCamera : base.activeSource }
    var isCaptureCardConnected: Bool { base.isCaptureCardConnected }

    var framing: PreviewFraming? {
        if camera.isFallbackCamera || (camera.isFallbackActive && camera.fallback.isInterrupted) { return .frontCamera }
        return base.framing
    }

    func makeView() -> AnyView { AnyView(SwitchingPreviewView(source: self)) }
}

private struct SwitchingPreviewView: View {
    let source: SwitchingPreviewSource

    var body: some View {
        // Kept through an interruption, which ends by itself, so a brief one doesn't tear the preview
        // down and rebuild it. A front camera that can't start at all leaves the base preview showing.
        if source.camera.isFallbackCamera || (source.camera.isFallbackActive && source.camera.fallback.isInterrupted) {
            source.camera.fallback.makePreviewView()
        } else {
            source.base.makeView()
        }
    }
}
