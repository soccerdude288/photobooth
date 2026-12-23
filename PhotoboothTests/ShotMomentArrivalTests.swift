import Testing
import UIKit
@testable import PhotoboothPOC

/// Shot moment shows the Shot sharp when its download lands inside the moment,
/// without the flow waiting for it.
@Suite(.serialized)
@MainActor
struct ShotMomentArrivalTests {
    private struct Run {
        let h: FlowHarness
        /// When the Shot was published for Shot moment 1, from the moment's start. Nil: it wasn't.
        var arrival: Duration?
        /// What the flow had collected, and `currentShotImage`, at that moment.
        var thumbnailsAtArrival: Int?
        var currentImageAtArrival: UIImage?
        /// When Shot 2's countdown began, from the moment's start.
        var next: Duration?
    }

    /// Steps 100 ms at a time through Shot moment 1.
    private func runFirstMoment(shotDelay: Duration) async -> Run {
        let h = FlowHarness()
        h.camera.shotDelay = shotDelay
        h.flow.startPhoto()
        #expect(await h.clock.advance(until: { h.flow.screen == .shotMoment(shot: 1) }, step: .milliseconds(100)))
        let moment = h.clock.elapsed
        var run = Run(h: h)
        while run.next == nil, h.clock.elapsed - moment < .seconds(3) {
            await h.clock.advance(by: .milliseconds(100))
            if run.arrival == nil, h.flow.screen == .shotMoment(shot: 1), h.flow.arrivedShot?.number == 1 {
                run.arrival = h.clock.elapsed - moment
                run.thumbnailsAtArrival = h.flow.shotThumbnails.count
                run.currentImageAtArrival = h.flow.currentShotImage
            }
            if case .countdown(shot: 2, _) = h.flow.screen { run.next = h.clock.elapsed - moment }
        }
        return run
    }

    @Test func aShotThatLandsDuringTheMomentIsPublishedForIt() async throws {
        let run = await runFirstMoment(shotDelay: .milliseconds(300))
        let arrival = try #require(run.arrival)
        #expect(arrival <= run.h.flow.timings.shotMoment)
        // The flow still collects the Shot as before, and drops the early copy.
        #expect(await run.h.clock.advance(until: { run.h.flow.shotThumbnails.count == 1 }))
        #expect(run.h.flow.arrivedShot == nil)
        run.h.flow.cancelSession()
    }

    @Test func aShotThatLandsAfterTheMomentIsNotThere() async {
        let run = await runFirstMoment(shotDelay: .seconds(10))
        #expect(run.arrival == nil)
        #expect(run.h.flow.arrivedShot == nil)
        run.h.flow.cancelSession()
    }

    @Test func theMomentLastsTheSameWhateverTheDownloadTakes() async {
        let quick = await runFirstMoment(shotDelay: .milliseconds(300))
        let slow = await runFirstMoment(shotDelay: .seconds(10))
        #expect(quick.next == quick.h.flow.timings.shotMoment)
        #expect(slow.next == quick.next)
        quick.h.flow.cancelSession()
        slow.h.flow.cancelSession()
    }

    @Test func theEarlyCopyLeavesCurrentShotImageAlone() async {
        let run = await runFirstMoment(shotDelay: .milliseconds(300))
        // Pipelining's rule stands: no thumbnail (so no currentShotImage) until the flow collects the Shot.
        #expect(run.arrival != nil)
        #expect(run.thumbnailsAtArrival == 0)
        #expect(run.currentImageAtArrival == nil)
        run.h.flow.cancelSession()
    }

    @Test func cancellingTheSessionDropsTheEarlyCopy() async {
        let run = await runFirstMoment(shotDelay: .milliseconds(300))
        run.h.flow.cancelSession()
        await run.h.clock.settle()
        #expect(run.h.flow.arrivedShot == nil)
    }
}
