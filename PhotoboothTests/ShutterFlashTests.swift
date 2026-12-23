import Foundation
import Testing
@testable import PhotoboothPOC

/// The countdown flash timed from the Main Camera's full-press (S2) moment plus the release delay,
/// with the fake camera on a manual clock.
@Suite(.serialized)
@MainActor
struct ShutterFlashTests {
    /// The bench run's early, typical and late S2 (ms after `takeShot()`).
    static let pressDelays = [7, 110, 215]

    private func advance(_ h: FlowHarness, to instant: Duration) async {
        await h.clock.advance(by: instant - h.clock.elapsed)
    }

    /// A 3 s countdown, lead 200 ms, release delay 75 ms: the Shot fires at 2.8 s.
    private func harness(pressDelay: Int?) -> (FlowHarness, SavedItems) {
        let h = FlowHarness {
            $0.firstShotCountdown = 3
            $0.betweenShotsCountdown = 3
        }
        h.camera.shutterLead = .milliseconds(200)
        h.camera.shutterReleaseDelay = .milliseconds(75)
        h.camera.shutterPressDelay = pressDelay.map { .milliseconds($0) }
        let lines = SavedItems()
        h.flow.log = { lines.add($0) }
        return (h, lines)
    }

    @Test(arguments: pressDelays)
    func flashLandsAtTheShutterPressPlusTheReleaseDelay(pressDelay: Int) async {
        let (h, lines) = harness(pressDelay: pressDelay)
        let fire = Duration.milliseconds(2800)
        let press = fire + .milliseconds(pressDelay)
        let flash = press + .milliseconds(75)
        h.flow.startPhoto()

        await advance(h, to: press - .milliseconds(1))
        #expect(h.camera.shotStartTimes == [fire])
        #expect(h.flow.screen == .countdown(shot: 1, remaining: 1))
        // S2 has gone out: the last digit stays up through the release delay, even past "0".
        await advance(h, to: press)
        #expect(h.flow.screen == .countdown(shot: 1, remaining: 1))
        await advance(h, to: flash - .milliseconds(1))
        #expect(h.flow.screen == .countdown(shot: 1, remaining: 1))
        await advance(h, to: flash)
        #expect(h.flow.screen == .shotMoment(shot: 1))
        #expect(lines.all.contains("Flow: Shot 1 S2 sent +\(pressDelay) ms after takeShot, flash at +\(pressDelay + 75) ms"))
    }

    @Test func flashIsNeverBeforeTheShutterPress() async {
        let (h, _) = harness(pressDelay: 215)
        h.camera.shutterReleaseDelay = .zero
        h.flow.startPhoto()
        await advance(h, to: .milliseconds(3014))
        #expect(h.flow.screen == .countdown(shot: 1, remaining: 1))
        await advance(h, to: .milliseconds(3015))
        #expect(h.flow.screen == .shotMoment(shot: 1))
    }

    @Test func withoutAMomentTheCountdownTimingHolds() async {
        let (h, lines) = harness(pressDelay: nil)
        h.flow.startPhoto()
        await advance(h, to: .milliseconds(2999))
        #expect(h.camera.shotStartTimes == [.milliseconds(2800)])
        #expect(h.flow.screen == .countdown(shot: 1, remaining: 1))
        await advance(h, to: .seconds(3))
        #expect(h.flow.screen == .shotMoment(shot: 1))
        #expect(lines.all.contains("Flow: Shot 1 no S2 moment from the camera, flash on the countdown"))
    }

    @Test func aTimedOutWaitFlashesWhenTheWaitEnds() async {
        // S2 never goes out within the wait (400 ms): the flash comes when the wait gives up.
        let (h, _) = harness(pressDelay: 1000)
        h.flow.startPhoto()
        await advance(h, to: .milliseconds(3199))
        #expect(h.flow.screen == .countdown(shot: 1, remaining: 1))
        await advance(h, to: .milliseconds(3200))
        #expect(h.flow.screen == .shotMoment(shot: 1))
    }

    @Test func eachCollageShotWaitsForItsOwnMoment() async {
        let (h, lines) = harness(pressDelay: 7)
        h.flow.startPhoto()
        #expect(h.flow.shotCount > 1)
        // Shot 1: fires at 2.8 s, S2 7 ms later, flash at 2.882 s.
        await advance(h, to: .milliseconds(2881))
        #expect(h.flow.screen == .countdown(shot: 1, remaining: 1))
        await advance(h, to: .milliseconds(2882))
        #expect(h.flow.screen == .shotMoment(shot: 1))
        // Shot 2 sends S2 late. Its countdown starts after the 1 s Shot moment (3.882 s) and fires at 6.682 s.
        h.camera.shutterPressDelay = .milliseconds(215)
        let fire2 = Duration.milliseconds(6682)
        await advance(h, to: fire2 + .milliseconds(214))
        #expect(h.camera.shotStartTimes == [.milliseconds(2800), fire2])
        #expect(h.flow.screen == .countdown(shot: 2, remaining: 1))
        // Shot 1's moment is long gone: the flash waits for Shot 2's S2 plus the release delay.
        await advance(h, to: fire2 + .milliseconds(289))
        #expect(h.flow.screen == .countdown(shot: 2, remaining: 1))
        await advance(h, to: fire2 + .milliseconds(290))
        #expect(h.flow.screen == .shotMoment(shot: 2))
        // Shot 3 is typical.
        h.camera.shutterPressDelay = .milliseconds(110)
        let fire3 = fire2 + .milliseconds(290) + .seconds(1) + .seconds(3) - .milliseconds(200)
        await advance(h, to: fire3 + .milliseconds(184))
        #expect(h.camera.shotStartTimes.last == fire3)
        #expect(h.flow.screen == .countdown(shot: 3, remaining: 1))
        await advance(h, to: fire3 + .milliseconds(185))
        #expect(h.flow.screen == .shotMoment(shot: 3))
        #expect(lines.all.filter { $0.contains("S2 sent") } == [
            "Flow: Shot 1 S2 sent +7 ms after takeShot, flash at +82 ms",
            "Flow: Shot 2 S2 sent +215 ms after takeShot, flash at +290 ms",
            "Flow: Shot 3 S2 sent +110 ms after takeShot, flash at +185 ms",
        ])
    }

    @Test func cancellingWhileWaitingForTheShutterPress() async {
        let (h, _) = harness(pressDelay: 215)
        h.camera.shotDelay = .seconds(10)
        h.flow.startPhoto()
        await advance(h, to: .milliseconds(2900))
        h.flow.cancelSession()
        await h.clock.settle()
        #expect(h.flow.screen == .attract)
        #expect(h.camera.cancelledShots == 1)
        await h.clock.advance(by: .seconds(2))
        #expect(h.flow.screen == .attract)
    }

    // MARK: Shutter Test (the Operator's 3-2-1)

    private func testShot(pressDelay: Int?, lead: Int? = nil, releaseDelay: Int? = nil)
        -> (TestClock, FakeMainCamera, ShutterTestShot) {
        let clock = TestClock()
        let camera = FakeMainCamera(clock: clock)
        camera.shotSize = CGSize(width: 60, height: 40)
        camera.rendersInBackground = false
        camera.shotDelay = .milliseconds(900)
        camera.shutterPressDelay = pressDelay.map { .milliseconds($0) }
        let d = Self.defaults()
        if let lead { ShutterTiming.setMilliseconds(lead, in: d) }
        if let releaseDelay { ShutterTiming.setReleaseDelayMilliseconds(releaseDelay, in: d) }
        return (clock, camera, ShutterTestShot(camera: camera, clock: clock, defaults: d))
    }

    @Test(arguments: pressDelays)
    func shutterTestFlashesAtTheShutterPressPlusTheReleaseDelay(pressDelay: Int) async {
        // Defaults: lead 200 ms, release delay 75 ms.
        let (clock, camera, test) = testShot(pressDelay: pressDelay)
        test.start()
        let flash = Duration.milliseconds(2800 + pressDelay + 75)
        await clock.advance(by: flash - .milliseconds(1))
        #expect(camera.shotStartTimes == [.milliseconds(2800)])
        #expect(test.phase == .countdown(1))
        await clock.advance(by: .milliseconds(1))
        #expect(test.phase == .flash)
        await clock.advance(by: .seconds(2))
        #expect(test.phase == .done)
        #expect(test.photo != nil)
    }

    @Test func shutterTestCanFlashBeforeTheLastDigitEnds() async {
        // A long saved lead: the Shot fires at 1.5 s and the flash comes with the exposure, not at "0".
        let (clock, _, test) = testShot(pressDelay: 7, lead: 1500)
        test.start()
        await clock.advance(by: .milliseconds(1581))
        #expect(test.phase == .countdown(2))
        await clock.advance(by: .milliseconds(1))
        #expect(test.phase == .flash)
        // The digit timer doesn't come back over the flash.
        await clock.advance(by: .milliseconds(200))
        #expect(test.phase == .flash)
    }

    @Test func shutterTestWithoutAMomentFlashesAtTheEnd() async {
        let (clock, camera, test) = testShot(pressDelay: nil, releaseDelay: 150)
        test.start()
        await clock.advance(by: .milliseconds(2999))
        #expect(camera.shotStartTimes == [.milliseconds(2800)])
        #expect(test.phase == .countdown(1))
        await clock.advance(by: .milliseconds(1))
        #expect(test.phase == .flash)
    }

    @Test func shutterTestCancelledWhileWaitingForThePress() async {
        let (clock, camera, test) = testShot(pressDelay: 215)
        test.start()
        await clock.advance(by: .milliseconds(2900))
        test.cancel()
        await clock.settle()
        #expect(test.phase == .idle)
        #expect(camera.cancelledShots == 1)
        await clock.advance(by: .seconds(2))
        #expect(test.phase == .idle)
    }

    // MARK: Defaults and their migration

    private static func defaults() -> UserDefaults {
        let name = "shutter-flash-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func anUntouchedBoothGetsTheNewDefaults() {
        let d = Self.defaults()
        #expect(ShutterTiming.lead(in: d) == .milliseconds(200))
        #expect(ShutterTiming.releaseDelay(in: d) == .milliseconds(75))
    }

    @Test(arguments: [700, 400, 1000])
    func aSavedLeadIsKept(saved: Int) {
        let d = Self.defaults()
        // As Camera Profile's slider stores it.
        d.set(saved, forKey: ShutterTiming.key)
        #expect(ShutterTiming.milliseconds(in: d) == saved)
        #expect(ShutterTiming.releaseDelay(in: d) == .milliseconds(75))
        ShutterTiming.reset(in: d)
        #expect(ShutterTiming.milliseconds(in: d) == 200)
    }

    @Test func releaseDelayIsReadLiveAndClamped() {
        let d = Self.defaults()
        ShutterTiming.setReleaseDelayMilliseconds(120, in: d)
        #expect(ShutterTiming.releaseDelay(in: d) == .milliseconds(120))
        d.set(900, forKey: ShutterTiming.releaseDelayKey)
        #expect(ShutterTiming.releaseDelayMilliseconds(in: d) == 300)
        d.set(-5, forKey: ShutterTiming.releaseDelayKey)
        #expect(ShutterTiming.releaseDelayMilliseconds(in: d) == 0)
        ShutterTiming.resetReleaseDelay(in: d)
        #expect(d.object(forKey: ShutterTiming.releaseDelayKey) == nil)
        #expect(ShutterTiming.releaseDelayMilliseconds(in: d) == 75)
    }

    @Test func flashAtIsThePressPlusTheReleaseDelay() {
        #expect(ShutterTiming.flashAt(firedAt: .seconds(2), pressed: .milliseconds(110), releaseDelay: .milliseconds(75))
                == .milliseconds(2185))
        #expect(ShutterTiming.flashAt(firedAt: .seconds(2), pressed: nil, releaseDelay: .milliseconds(75)) == nil)
        #expect(ShutterTiming.flashAt(firedAt: .seconds(2), pressed: .milliseconds(7), releaseDelay: .milliseconds(-50))
                == .milliseconds(2007))
    }
}
