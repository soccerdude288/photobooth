import AVFoundation
import Foundation
import Testing
@testable import PhotoboothPOC

/// Records the GIF sounds a flow plays, next to the spy camera's bursts.
@MainActor
final class CueLog: GifCuePlaying {
    var entries: [String] = []
    func play(_ cue: GifCue) { entries.append("\(cue)") }
    var sounds: [String] { entries.filter { $0 != "burst" } }
}

@Suite(.serialized)
@MainActor
struct GifCueTests {
    private struct Run {
        let harness: FlowHarness
        let log: CueLog
        /// Each distinct banner seen, starting with none.
        let banners: [GifBanner?]
        /// How long "Done!" was up before GIF Review.
        let doneShown: Duration?
    }

    private func run(_ style: GifStyle, sounds: Bool) async -> Run {
        let spy = SpyGifCamera()
        let log = CueLog()
        spy.onBurst = { log.entries.append("burst") }
        let h = FlowHarness(gifCamera: spy) {
            $0.sessionKinds = .all
            $0.countdownSounds = sounds
        }
        spy.clock = h.clock
        h.flow.gifCues = log
        h.flow.offerGifChoice()
        h.flow.chooseGif(style)
        var banners: [GifBanner?] = [nil]
        var doneAt: Duration?
        let reviewed = await h.clock.advance(until: {
            if banners.last != h.flow.gifBanner {
                banners.append(h.flow.gifBanner)
                if h.flow.gifBanner == .done { doneAt = h.clock.elapsed }
            }
            return h.flow.screen == .gifReview
        }, step: .milliseconds(100), limit: .seconds(30))
        #expect(reviewed)
        return Run(harness: h, log: log, banners: banners, doneShown: doneAt.map { h.clock.elapsed - $0 })
    }

    @Test func stopMotionTicksThenOneShutterPerPoseAtItsBurst() async {
        let r = await run(.stopMotion, sounds: true)
        let poses = Array(repeating: ["burst", "shutter"], count: 5).flatMap { $0 }
        #expect(r.log.entries == ["tick", "tick", "tick"] + poses)
        // One flash per pose, from the same moment.
        #expect(r.harness.flow.gifPosesTaken == 5)
        #expect(r.banners == [nil])
    }

    @Test func boomerangPlaysStartThenDoneWithItsBanners() async {
        let r = await run(.boomerang, sounds: true)
        #expect(r.log.entries == ["tick", "tick", "tick", "recordingStarted", "done"])
        #expect(r.banners == [nil, .recording, .done])
        #expect((r.doneShown ?? .zero) >= SessionFlow.gifDoneBanner)
    }

    @Test(arguments: [GifStyle.stopMotion, .boomerang])
    func countdownSoundsOffIsSilentButKeepsTheBanners(style: GifStyle) async {
        let r = await run(style, sounds: false)
        #expect(r.log.sounds.isEmpty)
        if style == .boomerang {
            #expect(r.banners == [nil, .recording, .done])
        } else {
            #expect(r.log.entries == Array(repeating: "burst", count: 5))
            #expect(r.harness.flow.gifPosesTaken == 5)
        }
    }

    @Test func synthesizedTonesPlay() throws {
        let start = try AVAudioPlayer(data: GifTones.startWAV)
        let done = try AVAudioPlayer(data: GifTones.doneWAV)
        #expect(abs(start.duration - 0.18) < 0.01)
        #expect(abs(done.duration - 0.45) < 0.01)
    }
}
