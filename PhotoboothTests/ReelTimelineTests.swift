import Foundation
import Testing
@testable import PhotoboothPOC

struct ReelTimelineTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private func source(_ kind: ReelSource.Kind, at seconds: Double, natural: Double = 0) -> ReelSource {
        ReelSource(kind: kind, date: base.addingTimeInterval(seconds), url: URL(fileURLWithPath: "/tmp/\(kind)-\(seconds)"), natural: natural)
    }

    @Test func itemsFollowTheOrderTheyHappened() {
        let timeline = ReelTimeline.make(sources: [
            source(.gif, at: 30, natural: 1), source(.photo, at: 10), source(.message, at: 20, natural: 8), source(.photo, at: 40),
        ])
        #expect(timeline.items.map(\.kind) == [.title, .photo, .message, .gif, .photo])
        #expect(timeline.items.map(\.index) == [0, 1, 2, 3, 4])
    }

    @Test func eachItemCrossfadesIntoTheNext() {
        let timeline = ReelTimeline.make(sources: [source(.photo, at: 1), source(.message, at: 2, natural: 10)])
        let title = timeline.items[0], photo = timeline.items[1], message = timeline.items[2]
        #expect(title.start == 0 && title.duration == ReelTiming.titleCard && title.fadeIn == 0)
        #expect(photo.start == ReelTiming.titleCard - ReelTiming.crossfade)
        #expect(photo.duration == ReelTiming.photo)
        #expect(message.start == photo.end - ReelTiming.crossfade)
        #expect(timeline.duration == message.end)
        // 3 + 3 + 10 less two 0.6 s overlaps
        #expect(abs(timeline.duration - 14.8) < 1e-9)
    }

    @Test func messagesPlayInFullAndGifsLoopTwice() {
        #expect(ReelTimeline.make(sources: [source(.message, at: 1, natural: 27.5)]).items[1].duration == 27.5)
        #expect(ReelTiming.gifDuration(loop: 2.5) == 5)
        // A very short loop still shows for at least minGif, in whole loops.
        #expect(ReelTiming.gifDuration(loop: 0.4) == 2.0)
        #expect(ReelTiming.gifDuration(loop: 0.3) >= ReelTiming.minGif)
        #expect(ReelTiming.gifDuration(loop: 0) == ReelTiming.minGif)
    }

    @Test func noTitleCardMeansTheFirstItemStartsAtZero() {
        let timeline = ReelTimeline.make(sources: [source(.photo, at: 1)], hasTitleCard: false)
        #expect(timeline.items.count == 1 && timeline.items[0].start == 0)
    }

    @Test func tinyItemsNeverOverlapTwoOthers() {
        let timeline = ReelTimeline.make(sources: (0..<5).map { source(.message, at: Double($0), natural: 0.6) })
        for segment in timeline.segments() { #expect(segment.itemIndices.count <= 2) }
        for (a, b) in zip(timeline.items, timeline.items.dropFirst()) { #expect(b.start >= a.start && b.start <= a.end) }
    }

    @Test func segmentsTileTheWholeReel() {
        let timeline = ReelTimeline.make(sources: [source(.photo, at: 1), source(.gif, at: 2, natural: 1), source(.photo, at: 3)])
        let segments = timeline.segments()
        #expect(segments.first?.start == 0)
        #expect(segments.last?.end == timeline.duration)
        for (a, b) in zip(segments, segments.dropFirst()) { #expect(a.end == b.start) }
        #expect(segments.contains { $0.itemIndices.count == 2 })
    }

    @Test func emptyEventHasOnlyATitleCard() {
        let timeline = ReelTimeline.make(sources: [])
        #expect(timeline.items.count == 1 && timeline.duration == ReelTiming.titleCard)
    }

    // MARK: music

    @Test func musicDucksUnderAMessageAndComesBack() {
        let ramps = ReelMusicMix.ramps(messageRanges: [10...20], total: 60)
        #expect(ramps.count == 3)
        #expect(ramps[0] == .init(start: 9.6, end: 10.0, from: ReelMusicMix.normal, to: ReelMusicMix.ducked))
        #expect(ramps[1] == .init(start: 20, end: 20.4, from: ReelMusicMix.ducked, to: ReelMusicMix.normal))
        #expect(ramps[2] == .init(start: 57.5, end: 60, from: ReelMusicMix.normal, to: 0))
        #expect(ReelMusicMix.volume(at: 0, ramps: ramps) == ReelMusicMix.normal)
        #expect(ReelMusicMix.volume(at: 15, ramps: ramps) == ReelMusicMix.ducked)
        #expect(ReelMusicMix.volume(at: 30, ramps: ramps) == ReelMusicMix.normal)
        #expect(ReelMusicMix.volume(at: 60, ramps: ramps) == 0)
    }

    @Test func backToBackMessagesKeepTheMusicDucked() {
        let ramps = ReelMusicMix.ramps(messageRanges: [10...20, 20.2...30], total: 60)
        #expect(ReelMusicMix.volume(at: 20.1, ramps: ramps) == ReelMusicMix.ducked)
        #expect(ramps.count == 3)
    }

    @Test func rampsNeverOverlapAndEndInSilence() {
        let ramps = ReelMusicMix.ramps(messageRanges: [2...5, 9...12, 50...58.5], total: 60)
        for (a, b) in zip(ramps, ramps.dropFirst()) { #expect(a.end <= b.start + 1e-9) }
        #expect(ramps.last?.to == 0 && ramps.last?.end == 60)
        #expect(ReelMusicMix.volume(at: 59, ramps: ramps) > 0)
    }

    @Test func aMessageRunningIntoTheFadeOutIsCutOffCleanly() {
        let ramps = ReelMusicMix.ramps(messageRanges: [50...59], total: 60)
        #expect(ReelMusicMix.volume(at: 56, ramps: ramps) < ReelMusicMix.normal)
        #expect(ramps.last == .init(start: 57.5, end: 60, from: ReelMusicMix.ducked, to: 0))
    }

    @Test func shortReelFadesFromTheStart() {
        let ramps = ReelMusicMix.ramps(messageRanges: [], total: 2)
        #expect(ramps == [.init(start: 0, end: 2, from: ReelMusicMix.normal, to: 0)])
    }
}
