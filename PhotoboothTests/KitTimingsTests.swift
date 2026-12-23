import Foundation
import Testing
@testable import PhotoboothPOC

/// The S2 timings a kit run reads from `kitTimings`:
/// each guest Shot's full-press and its flash after it, and the Operator's Shutter Test.
@Suite(.serialized)
@MainActor
struct KitTimingsTests {
    /// Advances the manual clock in small steps until `done`, or 60 s.
    private func run(_ clock: TestClock, until done: () -> Bool) async {
        for _ in 0..<1200 where !done() { await clock.advance(by: .milliseconds(50)) }
    }

    @Test func eachCollageShotRecordsItsShutterPressAndTheFlashAfterIt() async {
        let h = FlowHarness {
            $0.firstShotCountdown = 3
            $0.betweenShotsCountdown = 3
        }
        h.camera.shutterLead = .milliseconds(200)
        h.camera.shutterReleaseDelay = .milliseconds(75)
        h.camera.shutterPressDelay = .milliseconds(110)
        h.flow.startPhoto()
        let shots = h.flow.shotCount
        #expect(shots > 1)
        await run(h.clock) { h.flow.kitTimings.shutterPresses.count == shots }
        #expect(h.flow.kitTimings.shutterPresses == Array(repeating: .milliseconds(110), count: shots))
        #expect(h.flow.kitTimings.flashesAfterPress == Array(repeating: .milliseconds(75), count: shots))
        #expect(h.flow.kitTimings.releaseDelays == Array(repeating: .milliseconds(75), count: shots))
        #expect(h.flow.kitTimings.flashOffsets.count == shots)
    }

    @Test func aCameraWithoutAMomentRecordsNoShutterPress() async {
        let h = FlowHarness {
            $0.firstShotCountdown = 3
            $0.betweenShotsCountdown = 3
        }
        h.camera.shutterLead = .milliseconds(200)
        h.flow.startPhoto()
        await run(h.clock) { h.flow.kitTimings.flashOffsets.count == h.flow.shotCount }
        #expect(h.flow.kitTimings.flashOffsets.count == h.flow.shotCount)
        #expect(h.flow.kitTimings.shutterPresses.isEmpty)
        #expect(h.flow.kitTimings.flashesAfterPress.isEmpty)
    }

    @Test func theShutterTestReportsItsFlashToTheKitTimings() async {
        let h = FlowHarness()
        let clock = TestClock()
        let camera = FakeMainCamera(clock: clock)
        camera.shotSize = CGSize(width: 60, height: 40)
        camera.rendersInBackground = false
        camera.shotDelay = .milliseconds(900)
        camera.shutterPressDelay = .milliseconds(110)
        let name = "kit-timings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        // Defaults: lead 200 ms, release delay 75 ms. The Shot fires at 2.8 s, S2 at 2.91 s, the flash at 2.985 s.
        let test = ShutterTestShot(camera: camera, clock: clock, defaults: defaults)
        test.onFlash = { h.flow.noteShutterTest(pressed: $0, flashAfterFire: $1, releaseDelay: $2, flashFromZero: $3) }
        test.start()
        await clock.advance(by: .milliseconds(2985))
        #expect(test.phase == .flash)
        let timings = h.flow.kitTimings
        #expect(timings.screens == ["shutterTest@0.00"])
        #expect(timings.shutterPresses == [.milliseconds(110)])
        #expect(timings.flashesAfterPress == [.milliseconds(75)])
        #expect(timings.releaseDelays == [.milliseconds(75)])
        #expect(timings.flashOffsets == [.milliseconds(-15)])
        #expect(KitReadout.milliseconds(timings.flashesAfterPress[0]) == "75")
    }

    @Test func aShutterTestWithoutAMomentRecordsOnlyItsFlash() {
        let h = FlowHarness()
        h.flow.noteShutterTest(pressed: nil, flashAfterFire: .milliseconds(200), releaseDelay: .milliseconds(75), flashFromZero: .zero)
        #expect(h.flow.kitTimings.screens == ["shutterTest@0.00"])
        #expect(h.flow.kitTimings.shutterPresses.isEmpty)
        #expect(h.flow.kitTimings.flashOffsets == [.zero])
    }
}
