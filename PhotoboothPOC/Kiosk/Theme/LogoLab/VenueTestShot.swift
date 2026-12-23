import Foundation
import Observation

/// A venue test shot for the Logo lab: the booth camera's existing Test shot (`ShutterTestShot`,
/// the Operator's 3-2-1 in Camera settings), run as is, its photo kept as a backdrop. The camera
/// is whatever `MainCamera` the booth has: the Sony, the Fallback Camera, or in the simulator the
/// fake camera (`FakeMainCamera`). Nothing in the camera or the Test shot changes.
@MainActor
final class VenueTestShot {
    /// The running Test shot, for the countdown and flash on screen (`phase`).
    let test: ShutterTestShot

    init(camera: any MainCamera, clock: any Clock<Duration> = ContinuousClock(),
         defaults: UserDefaults = KioskLaunch.storage.defaults) {
        test = ShutterTestShot(camera: camera, clock: clock, defaults: defaults)
    }

    enum Failure: LocalizedError, Equatable {
        case shotFailed

        var errorDescription: String? { "The test shot failed. Check the camera and try again." }
    }

    /// Runs the 3-2-1 and keeps the photo with the current Event. Nil when cancelled; throws when
    /// the shot fails or its photo can't be read.
    func take(into backdrops: LogoBackdrops) async throws -> LogoBackdrop? {
        test.start()
        // `start()` leaves the phase idle until its task sets the countdown.
        var started = test.isRunning
        let test = self.test
        await withTaskCancellationHandler {
            while test.isRunning || !started {
                await nextPhaseChange()
                if test.isRunning { started = true }
            }
        } onCancel: {
            Task { @MainActor in test.cancel() }
        }
        if Task.isCancelled { return nil }
        switch test.phase {
        case .done:
            guard let photo = test.photo else { throw Failure.shotFailed }
            return try await backdrops.addVenueTestShot(photo)
        case .failed:
            throw Failure.shotFailed
        case .idle, .countdown, .flash, .developing:
            return nil
        }
    }

    func cancel() { test.cancel() }

    /// Waits for `test.phase` to change. Registered in the same main-actor turn as the caller's
    /// check, so no change is missed.
    private func nextPhaseChange() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            withObservationTracking { _ = test.phase } onChange: { continuation.resume() }
        }
    }
}
