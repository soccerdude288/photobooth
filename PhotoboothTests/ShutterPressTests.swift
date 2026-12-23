import Foundation
import Testing
@testable import PhotoboothPOC

/// `MainCamera.shutterPressed(within:)`: when the full-press (S2) went out, for the Shot just
/// started.
@MainActor
struct ShutterPressTests {
    private func makeCamera(_ clock: TestClock, pressDelay: Duration?) -> FakeMainCamera {
        let camera = FakeMainCamera(clock: clock)
        camera.shotSize = CGSize(width: 30, height: 20)
        camera.rendersInBackground = false
        camera.shotDelay = .milliseconds(1500)
        camera.shutterPressDelay = pressDelay
        return camera
    }

    /// Starts a Shot and the wait in one main-actor turn, as `SessionFlow` will.
    private func startShot(_ camera: FakeMainCamera, within timeout: Duration = .seconds(1))
        -> (shot: Task<Shot, Error>, press: Task<Duration?, Never>) {
        let shot = Task { try await camera.takeShot() }
        let press = Task { await camera.shutterPressed(within: timeout) }
        return (shot, press)
    }

    @Test func returnsTheScriptedMoment() async throws {
        for delay in [7, 110, 215] {
            let clock = TestClock()
            let camera = makeCamera(clock, pressDelay: .milliseconds(delay))
            let (shot, press) = startShot(camera)
            await clock.advance(by: .seconds(2))
            #expect(await press.value == .milliseconds(delay))
            _ = try await shot.value
            #expect(clock.elapsed == .seconds(2))
        }
    }

    @Test func theShotStillTakesItsUsualTime() async throws {
        let clock = TestClock()
        let camera = makeCamera(clock, pressDelay: .milliseconds(110))
        let (shot, _) = startShot(camera)
        await clock.advance(by: .milliseconds(1499))
        #expect(camera.shotsTaken == 0)
        await clock.advance(by: .milliseconds(1))
        _ = try await shot.value
        #expect(camera.shotsTaken == 1)
    }

    @Test func nilOnTimeout() async throws {
        let clock = TestClock()
        let camera = makeCamera(clock, pressDelay: .milliseconds(300))
        let (shot, press) = startShot(camera, within: .milliseconds(200))
        await clock.advance(by: .milliseconds(250))
        #expect(await press.value == nil)
        await clock.advance(by: .seconds(2))
        _ = try await shot.value // the late press finds no waiter
    }

    @Test func nilOnDisconnect() async {
        let clock = TestClock()
        let camera = makeCamera(clock, pressDelay: .milliseconds(300))
        let (shot, press) = startShot(camera, within: .seconds(5))
        await clock.advance(by: .milliseconds(100))
        camera.simulateDrop()
        await clock.settle()
        #expect(await press.value == nil)
        await clock.advance(by: .seconds(2))
        await #expect(throws: KioskError.self) { try await shot.value }
    }

    @Test func nilAtOnceWhenDisconnected() async {
        let camera = makeCamera(TestClock(), pressDelay: .milliseconds(100))
        camera.simulateDrop()
        #expect(await camera.shutterPressed(within: .seconds(5)) == nil)
    }

    @Test func nilWhenCancelled() async {
        let clock = TestClock()
        let camera = makeCamera(clock, pressDelay: .milliseconds(300))
        let (shot, press) = startShot(camera, within: .seconds(5))
        await clock.advance(by: .milliseconds(100))
        press.cancel()
        await clock.settle()
        #expect(await press.value == nil)
        shot.cancel()
    }

    /// Back to back on a clock that doesn't move between Shots, the second wait still gets the
    /// second Shot's press, not the first's.
    @Test func neverTakesThePreviousShotsMoment() async throws {
        let clock = TestClock()
        let camera = makeCamera(clock, pressDelay: .milliseconds(50))
        let first = startShot(camera)
        await clock.advance(by: .seconds(2))
        #expect(await first.press.value == .milliseconds(50))
        _ = try await first.shot.value

        camera.shutterPressDelay = .milliseconds(200)
        let second = startShot(camera)
        await clock.advance(by: .seconds(2))
        #expect(await second.press.value == .milliseconds(200))
        _ = try await second.shot.value
    }

    /// Waiting after the previous Shot's press, while it still downloads: the moment is the next
    /// Shot's press, timed from the call.
    @Test func aWaitDuringTheDownloadGetsTheNextPress() async throws {
        let clock = TestClock()
        let camera = makeCamera(clock, pressDelay: .milliseconds(50))
        let first = Task { try await camera.takeShot() }
        await clock.advance(by: .milliseconds(100)) // pressed at 50, still downloading
        let press = Task { await camera.shutterPressed(within: .seconds(5)) }
        await clock.advance(by: .milliseconds(1400)) // first Shot lands at 1500
        _ = try await first.value
        let second = Task { try await camera.takeShot() } // pressed at 1550
        await clock.advance(by: .seconds(2))
        #expect(await press.value == .milliseconds(1450))
        _ = try await second.value
    }

    @Test func nilAtOnceWithoutAScriptedMoment() async {
        let camera = makeCamera(TestClock(), pressDelay: nil)
        let shot = Task { try await camera.takeShot() }
        #expect(await camera.shutterPressed(within: .seconds(5)) == nil)
        shot.cancel()
    }

    @Test func theFallbackCameraReportsNone() async {
        let front = FakeFallbackCamera()
        #expect(await front.shutterPressed(within: .seconds(5)) == nil)
    }

    @Test func theSwitchingCameraForwardsToTheMainCamera() async throws {
        let clock = TestClock()
        let sony = makeCamera(clock, pressDelay: .milliseconds(110))
        let front = FakeFallbackCamera()
        let defaults = UserDefaults(suiteName: "ShutterPressTests-\(UUID().uuidString)")!
        let camera = SwitchingMainCamera(primary: sony, fallback: front, fallbackAfter: .seconds(60),
                                         firstFallbackAfter: .seconds(60), clock: clock, defaults: defaults)
        await camera.evaluate()
        let shot = Task { try await camera.takeShot() }
        let press = Task { await camera.shutterPressed(within: .seconds(1)) }
        await clock.advance(by: .seconds(2))
        #expect(await press.value == .milliseconds(110))
        _ = try await shot.value

        await camera.setMode(.ipadCamera)
        #expect(camera.isFallbackCamera)
        #expect(await camera.shutterPressed(within: .seconds(1)) == nil)
    }
}
