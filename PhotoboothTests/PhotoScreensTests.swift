import Testing
import UIKit
@testable import PhotoboothPOC

/// The state-dependent copy and helpers behind the Photo Session screens.
@MainActor
struct PhotoScreensTests {
    @Test func shotMomentTitles() {
        #expect(PhotoScreenText.shotMomentTitle(shot: 1, of: 3) == "Looking good. 2 more")
        #expect(PhotoScreenText.shotMomentTitle(shot: 2, of: 3) == "One more!")
        #expect(PhotoScreenText.shotMomentTitle(shot: 3, of: 3) == "Nailed it.")
        #expect(PhotoScreenText.shotMomentTitle(shot: 1, of: 4) == "Looking good. 3 more")
    }

    @Test func photoNumber() {
        #expect(PhotoScreenText.photoNumber(shot: 2, of: 3) == "Photo 2 of 3")
    }

    @Test func ringDrainsWithRemainingOverTotal() {
        #expect(PhotoScreenText.ringFraction(remaining: 5, total: 5) == 1)
        #expect(PhotoScreenText.ringFraction(remaining: 3, total: 5) == 0.6)
        #expect(PhotoScreenText.ringFraction(remaining: 0, total: 3) == 0)
        #expect(PhotoScreenText.ringFraction(remaining: -1, total: 3) == 0)
        #expect(PhotoScreenText.ringFraction(remaining: 7, total: 5) == 1)
        #expect(PhotoScreenText.ringFraction(remaining: 3, total: 0) == 0)
    }

    @Test func progressDots() {
        #expect(PhotoProgressDots.state(ofDot: 1, current: 2) == .taken)
        #expect(PhotoProgressDots.state(ofDot: 2, current: 2) == .current)
        #expect(PhotoProgressDots.state(ofDot: 3, current: 2) == .upcoming)
    }

    @Test func currentShotImageOnlyOnceThatShotHasDownloaded() {
        let h = FlowHarness()
        let first = UIImage()
        h.flow.pin(.shotMoment(shot: 1), shotThumbnails: [first])
        #expect(h.flow.currentShotImage === first)
        // Shot 2's moment while only Shot 1 has arrived: not the previous Shot.
        h.flow.pin(.shotMoment(shot: 2), shotThumbnails: [first])
        #expect(h.flow.currentShotImage == nil)
        #expect(h.flow.lastShotImage === first)
        h.flow.pin(.attract)
        #expect(h.flow.currentShotImage == nil)
    }

    @Test func currentShotImageDuringALiveSession() async {
        let h = FlowHarness()
        h.flow.startPhoto()
        // Shots are pipelined: at Shot moment 1, Shot 1 is still downloading.
        #expect(await h.clock.advance(until: { h.flow.screen == .shotMoment(shot: 1) }))
        #expect(h.flow.currentShotImage == nil)
        // At Shot moment 2, Shot 1 has arrived but Shot 2 hasn't.
        #expect(await h.clock.advance(until: { h.flow.screen == .shotMoment(shot: 2) }))
        #expect(h.flow.shotThumbnails.count == 1)
        #expect(h.flow.currentShotImage == nil)
        // During Making your print the current Shot (3) lands.
        #expect(await h.clock.advance(until: { h.flow.shotThumbnails.count == 3 }))
        #expect(h.flow.currentShotImage === h.flow.shotThumbnails[2])
        h.flow.stop()
    }
}
