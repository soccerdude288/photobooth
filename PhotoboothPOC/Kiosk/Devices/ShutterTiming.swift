import Foundation
import Observation

/// When the countdown fires the Main Camera and when its flash shows. Both values are persisted in
/// UserDefaults and read live, so a change in Operator Mode applies to the next Shot.
///
/// - The **lead** (`shutterLeadMs`): how long before the countdown ends `takeShot()` is called, so
///   the flash lands near "0". It covers the iPad's usual wait before the full-press (S2) goes out
///   plus the release delay.
/// - The **release delay** (`shutterReleaseDelayMs`): from S2 going out to the exposure. When the
///   Main Camera reports its S2 moment (`MainCamera.shutterPressed(within:)`), the flash shows at
///   that moment plus this delay (`flashAt`); the screen's own latency is folded into it. Without a
///   moment (the Fallback Camera, a timeout) the flash keeps the countdown's timing.
///
/// A booth that never moved a slider has no stored value and follows the defaults, so lowering a
/// default reaches it; a stored value (one the Operator chose) is kept.
enum ShutterTiming {
    static let key = "shutterLeadMs"
    /// Measured on the A7 III (2026-10-14 bench run): S2 leaves 7–215 ms after `takeShot()`
    /// (median about 110) and the exposure follows about 75 ms later. It was 700 before the flash
    /// was timed from S2.
    static let defaultMilliseconds = 200
    static let range = 0...1500
    static let step = 50

    static let releaseDelayKey = "shutterReleaseDelayMs"
    /// The A7 III clicked 67–82 ms after S2 in 8 of 10 bench Shots.
    static let defaultReleaseDelayMilliseconds = 75
    static let releaseDelayRange = 0...300
    static let releaseDelayStep = 5

    /// How long the countdown waits for the camera to report S2 after `takeShot()` before it keeps
    /// the countdown's timing. The bench's slowest S2 left 215 ms after the call.
    static let pressTimeout: Duration = .milliseconds(400)

    /// When the flash shows, on the countdown's stopwatch: `pressed` after `firedAt` (when
    /// `takeShot()` was called) plus the release delay, so never before S2. Nil without a moment:
    /// the caller keeps its own timing.
    static func flashAt(firedAt: Duration, pressed: Duration?, releaseDelay: Duration) -> Duration? {
        pressed.map { firedAt + $0 + max(releaseDelay, .zero) }
    }

    static func clamp(_ milliseconds: Int) -> Int {
        min(max(milliseconds, range.lowerBound), range.upperBound)
    }

    static func milliseconds(in defaults: UserDefaults = KioskLaunch.storage.defaults) -> Int {
        guard let stored = defaults.object(forKey: key) as? Int else { return defaultMilliseconds }
        return clamp(stored)
    }

    static func lead(in defaults: UserDefaults = KioskLaunch.storage.defaults) -> Duration {
        .milliseconds(milliseconds(in: defaults))
    }

    static func setMilliseconds(_ milliseconds: Int, in defaults: UserDefaults = KioskLaunch.storage.defaults) {
        defaults.set(clamp(milliseconds), forKey: key)
    }

    /// Back to the default lead. Removes the stored value, so a later default reaches this booth too.
    static func reset(in defaults: UserDefaults = KioskLaunch.storage.defaults) {
        defaults.removeObject(forKey: key)
    }

    static func clampReleaseDelay(_ milliseconds: Int) -> Int {
        min(max(milliseconds, releaseDelayRange.lowerBound), releaseDelayRange.upperBound)
    }

    static func releaseDelayMilliseconds(in defaults: UserDefaults = KioskLaunch.storage.defaults) -> Int {
        guard let stored = defaults.object(forKey: releaseDelayKey) as? Int else { return defaultReleaseDelayMilliseconds }
        return clampReleaseDelay(stored)
    }

    static func releaseDelay(in defaults: UserDefaults = KioskLaunch.storage.defaults) -> Duration {
        .milliseconds(releaseDelayMilliseconds(in: defaults))
    }

    static func setReleaseDelayMilliseconds(_ milliseconds: Int, in defaults: UserDefaults = KioskLaunch.storage.defaults) {
        defaults.set(clampReleaseDelay(milliseconds), forKey: releaseDelayKey)
    }

    /// Back to the default release delay (removes the stored value).
    static func resetReleaseDelay(in defaults: UserDefaults = KioskLaunch.storage.defaults) {
        defaults.removeObject(forKey: releaseDelayKey)
    }
}

/// One countdown-and-shot for the Operator's shutter timing test: 3-2-1, the Shot starts `lead`
/// before the countdown ends, and the flash follows `SessionFlow`'s rule: at the camera's S2 moment
/// plus the release delay, else at the countdown's end.
@Observable
@MainActor
final class ShutterTestShot {
    enum Phase: Equatable {
        case idle
        case countdown(Int)
        case flash
        case developing
        case done
        case failed
    }

    private(set) var phase: Phase = .idle
    private(set) var photo: Data?

    @ObservationIgnored private let camera: any MainCamera
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Called when the flash shows: S2 after `takeShot()` (nil without a moment), the flash after
    /// `takeShot()`, the release delay used, and the flash after "0". For kit runs (`KitTimings`).
    @ObservationIgnored var onFlash: (@MainActor (_ pressed: Duration?, _ flashAfterFire: Duration, _ releaseDelay: Duration,
                                       _ flashFromZero: Duration) -> Void)?

    static let countdownSeconds = 3

    init(camera: any MainCamera, clock: any Clock<Duration> = ContinuousClock(), defaults: UserDefaults = KioskLaunch.storage.defaults) {
        self.camera = camera
        self.clock = clock
        self.defaults = defaults
    }

    var isRunning: Bool {
        switch phase {
        case .countdown, .flash, .developing: return true
        case .idle, .done, .failed: return false
        }
    }

    func start() {
        guard !isRunning else { return }
        photo = nil
        task = Task { [weak self] in await self?.run() }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if isRunning { phase = .idle }
    }

    private func run() async {
        let seconds = Self.countdownSeconds
        let total = Duration.seconds(seconds)
        let lead = min(ShutterTiming.lead(in: defaults), total)
        let releaseDelay = ShutterTiming.releaseDelay(in: defaults)
        let clock = self.clock
        let camera = self.camera
        let elapsed = stopwatch(clock)
        // The digits run on their own, so the flash can land partway through one (an early S2).
        phase = .countdown(seconds)
        let digits = Task { [weak self] in
            for remaining in stride(from: seconds - 1, through: 1, by: -1) {
                try await clock.sleep(for: max(.seconds(seconds - remaining) - elapsed(), .zero))
                try Task.checkCancellation()
                self?.phase = .countdown(remaining)
            }
            try await clock.sleep(for: max(total - elapsed(), .zero))
        }
        var shot: Task<Shot, Error>?
        // Same as a guest Shot: focus through the countdown.
        camera.prepareShot()
        do {
            try await clock.sleep(for: max(total - lead - elapsed(), .zero))
            shot = Task { try await camera.takeShot() }
            let firedAt = elapsed()
            // In the same turn as starting the Shot (no await between), so the wait sees its S2.
            let pressed = await camera.shutterPressed(within: ShutterTiming.pressTimeout)
            try Task.checkCancellation()
            if let flashAt = ShutterTiming.flashAt(firedAt: firedAt, pressed: pressed, releaseDelay: releaseDelay) {
                try await clock.sleep(for: max(flashAt - elapsed(), .zero))
            } else {
                try await digits.value
            }
            digits.cancel()
            onFlash?(pressed, elapsed() - firedAt, releaseDelay, elapsed() - total)
            phase = .flash
            try await clock.sleep(for: .milliseconds(250))
            phase = .developing
            photo = try await shot?.value.imageData
            phase = .done
        } catch is CancellationError {
            digits.cancel()
            shot?.cancel()
            phase = .idle
        } catch {
            digits.cancel()
            phase = .failed
        }
    }
}
