import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

@MainActor
struct EntryTests {
    private func defaults() -> UserDefaults {
        let name = "entry-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func shutterLeadDefaultsTo200() {
        #expect(ShutterTiming.lead(in: defaults()) == .milliseconds(200))
    }

    @Test func shutterLeadIsReadLiveAndClamped() {
        let d = defaults()
        ShutterTiming.setMilliseconds(400, in: d)
        #expect(ShutterTiming.lead(in: d) == .milliseconds(400))
        d.set(9000, forKey: ShutterTiming.key)
        #expect(ShutterTiming.milliseconds(in: d) == 1500)
        d.set(-5, forKey: ShutterTiming.key)
        #expect(ShutterTiming.milliseconds(in: d) == 0)
        ShutterTiming.reset(in: d)
        #expect(ShutterTiming.milliseconds(in: d) == 200)
    }

    @Test func cameraPlacementCopy() {
        #expect(CameraPlacement.allCases.map(\.arrowSymbol) == ["arrow.up", "arrow.down", "arrow.left", "arrow.right"])
        #expect(CameraPlacement.left.lookCopy == "Look left at the camera")
        #expect(CameraPlacement.above.lookCopy == "Look up at the camera")
    }

    @Test func holdZoneIsCentredOnTheStatusLight() {
        let zone = OperatorEntryHold.zone(in: CGSize(width: 1194, height: 834))
        #expect(zone.size == CGSize(width: 100, height: 100))
        #expect(zone.midX == 1194 - 33 && zone.midY == 33)
        #expect(zone.contains(CGPoint(x: 1194 - 33, y: 33)))
        #expect(!zone.contains(CGPoint(x: 30, y: 30)))
        #expect(OperatorEntryHold.duration == .seconds(2))
    }

    @Test func routerOpensPinOnRequest() {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.requestOperatorMode()
        #expect(router.mode == .operatorPin)
    }

    @Test func testShotFiresBeforeTheFlashByTheLead() async {
        let clock = TestClock()
        let camera = FakeMainCamera(clock: clock)
        camera.shotSize = CGSize(width: 60, height: 40)
        camera.rendersInBackground = false
        camera.shotDelay = .milliseconds(900)
        let d = defaults()
        let test = ShutterTestShot(camera: camera, clock: clock, defaults: d)
        test.start()
        await clock.advance(by: .seconds(5))
        #expect(camera.shotStartTimes == [.milliseconds(2800)])
        #expect(test.phase == .done)
        #expect(test.photo != nil)
    }
}

/// Exercise the window recognizer's real touch callbacks and 2 s timer without physical input.
@MainActor
struct OperatorHoldRecognizerTests {
    private final class Touch: UITouch {
        var point = CGPoint(x: 100, y: 100)
        override func location(in view: UIView?) -> CGPoint { point }
    }

    private final class Harness {
        let view = UIView()
        let recognizer = OperatorEntryHoldView.HoldRecognizer()
        let touch = Touch()
        let event = UIEvent()
        var began = 0
        var ended = 0
        var fired = 0

        init() {
            view.addGestureRecognizer(recognizer)
            recognizer.callbacks = OperatorEntryHoldView(
                zone: CGRect(x: 50, y: 50, width: 100, height: 100),
                onBegan: { [weak self] in self?.began += 1 },
                onEnded: { [weak self] in self?.ended += 1 },
                onFired: { [weak self] in self?.fired += 1 })
        }

        func begin() { recognizer.touchesBegan([touch], with: event) }
        func move(to point: CGPoint) {
            touch.point = point
            recognizer.touchesMoved([touch], with: event)
        }
        func waitForHold() async throws {
            try await Task.sleep(for: OperatorEntryHold.duration + .milliseconds(200))
        }
    }

    @Test func rolling60PointsWithinTheZoneStillFiresAfterTwoSeconds() async throws {
        let h = Harness()
        h.touch.point = CGPoint(x: 70, y: 100)
        h.begin()
        h.move(to: CGPoint(x: 130, y: 100))
        #expect(h.began == 1 && h.ended == 0 && h.fired == 0)
        try await h.waitForHold()
        #expect(h.fired == 1 && h.ended == 0)
    }

    @Test func slidingWellOffTheZoneCancelsTheTimer() async throws {
        let h = Harness()
        h.begin()
        h.move(to: CGPoint(x: 300, y: 100))
        #expect(h.ended == 1)
        try await h.waitForHold()
        #expect(h.fired == 0)
    }

    @Test func liftingBeforeTwoSecondsCancelsTheTimer() async throws {
        let h = Harness()
        h.begin()
        h.recognizer.touchesEnded([h.touch], with: h.event)
        #expect(h.ended == 1)
        try await h.waitForHold()
        #expect(h.fired == 0)
    }

    @Test func recognizerLeavesGuestTouchesUndelayedAndUncancelled() {
        let h = Harness()
        #expect(!h.recognizer.cancelsTouchesInView)
        #expect(!h.recognizer.delaysTouchesBegan)
        #expect(!h.recognizer.delaysTouchesEnded)
        #expect(h.recognizer.gestureRecognizer(h.recognizer,
                                             shouldRecognizeSimultaneouslyWith: UITapGestureRecognizer()))
    }
}
