import Foundation
import Testing
@testable import PhotoboothPOC

struct ReelPlaylistTests {
    private typealias P = ReelPlaylist

    // MARK: sequencing

    @Test func songsPlayBackToBackWithACrossfade() {
        let p = P.placements(durations: [60, 90, 120], total: 400)
        #expect(p.map(\.song) == [0, 1, 2, 0, 1])
        #expect(p.map(\.slot) == [0, 1, 0, 1, 0])
        #expect(p[0].start == 0 && p[0].fadeIn == 0)
        #expect(p[1].start == 58 && p[1].fadeIn == 2 && p[0].fadeOut == 2)
        #expect(p[2].start == 58 + 90 - 2)
        for (a, b) in zip(p, p.dropFirst()) { #expect(b.start == a.end - b.fadeIn) }
    }

    @Test func aLongPlaylistIsCutOffAtTheEndOfTheReel() {
        let p = P.placements(durations: [100, 100], total: 150)
        #expect(p.count == 2)
        #expect(p.last?.end == 150)
        #expect(abs((p.last?.length ?? 0) - 52) < 1e-9)
        #expect(p.last?.fadeOut == 0)
    }

    @Test func aShortPlaylistStartsOverFromTheTop() {
        let p = P.placements(durations: [30, 40], total: 200)
        #expect(Array(p.map(\.song).prefix(4)) == [0, 1, 0, 1])
        #expect(p.last?.end == 200)
        // Alternating tracks, so a song never overlaps itself on one track.
        for (a, b) in zip(p, p.dropFirst()) { #expect(a.slot != b.slot) }
        for (a, c) in zip(p, p.dropFirst(2)) { #expect(c.start >= a.end) }
    }

    @Test func oneSongLoopsOntoItself() {
        let p = P.placements(durations: [20], total: 70)
        #expect(p.map(\.slot) == [0, 1, 0, 1])
        #expect(p.allSatisfy { $0.song == 0 })
        #expect(p.last?.end == 70)
    }

    @Test func shortSongsGetAShorterCrossfade() {
        let p = P.placements(durations: [3, 3], total: 10)
        #expect(abs(p[1].fadeIn - 1.2) < 1e-9)
    }

    @Test func tinyOrUnreadableSongsAreIgnoredAndNothingMeansNoMusic() {
        #expect(P.placements(durations: [], total: 30).isEmpty)
        #expect(P.placements(durations: [0, 0.5], total: 30).isEmpty)
        #expect(P.placements(durations: [30], total: 0).isEmpty)
        #expect(P.placements(durations: [0, 20], total: 30).map(\.song) == [1, 1])
    }

    // MARK: volume

    private func volumes(_ durations: [Double], total: Double, messages: [ClosedRange<Double>] = []) -> (A: P.TrackVolume, B: P.TrackVolume, p: [P.Placement]) {
        let p = P.placements(durations: durations, total: total)
        return (P.trackVolume(slot: 0, placements: p, messageRanges: messages, total: total),
                P.trackVolume(slot: 1, placements: p, messageRanges: messages, total: total), p)
    }

    @Test func crossfadeHandsTheVolumeFromOneSongToTheNext() {
        let v = volumes([60, 60, 60], total: 400)
        let normal = ReelMusicMix.normal
        #expect(P.volume(at: 0, of: v.A) == normal)
        #expect(P.volume(at: 30, of: v.A) == normal)
        #expect(P.volume(at: 30, of: v.B) == 0)
        // Mid-crossfade (58...60) each is half; together they are the normal level throughout.
        #expect(abs(P.volume(at: 59, of: v.A) - normal / 2) < 1e-5)
        #expect(abs(P.volume(at: 59, of: v.B) - normal / 2) < 1e-5)
        for t in stride(from: 57.0, through: 61.0, by: 0.25) {
            #expect(abs(P.volume(at: t, of: v.A) + P.volume(at: t, of: v.B) - normal) < 1e-4, "t=\(t)")
        }
        // Second boundary: B hands over to A again.
        #expect(abs(P.volume(at: 117, of: v.B) - normal / 2) < 1e-5)
        #expect(abs(P.volume(at: 117, of: v.A) - normal / 2) < 1e-5)
        #expect(P.volume(at: 90, of: v.A) == 0 || P.volume(at: 90, of: v.B) == normal)
    }

    @Test func duckingContinuesAcrossASongBoundary() {
        // A message spans the crossfade at 58...60.
        let v = volumes([60, 60, 60], total: 400, messages: [50...70])
        let ducked = ReelMusicMix.ducked
        for t in stride(from: 52.0, through: 68.0, by: 0.5) {
            #expect(abs(P.volume(at: t, of: v.A) + P.volume(at: t, of: v.B) - ducked) < 0.01, "t=\(t)")
        }
        // Back up after the message.
        #expect(abs(P.volume(at: 80, of: v.B) - ReelMusicMix.normal) < 1e-5)
    }

    @Test func duckingRampingInsideACrossfadeStaysSmooth() {
        // The message starts while the songs are mid-crossfade.
        let v = volumes([60, 60], total: 400, messages: [59.5...80])
        for t in stride(from: 57.0, through: 61.0, by: 0.1) {
            let sum = P.volume(at: t, of: v.A) + P.volume(at: t, of: v.B)
            let expected = ReelMusicMix.volume(at: t, ramps: ReelMusicMix.ramps(messageRanges: [59.5...80], total: 400))
            #expect(abs(sum - expected) < 0.02, "t=\(t)")
        }
    }

    @Test func theLastSongFadesOutAtTheEndOfTheReel() {
        let v = volumes([30, 30, 30], total: 70)
        let p = v.p
        #expect(p.count == 3 && p.last?.end == 70)
        let last = p[2].slot == 0 ? v.A : v.B
        #expect(P.volume(at: 60, of: last) > 0)
        #expect(P.volume(at: 70, of: last) == 0)
        #expect(P.volume(at: 69, of: last) < ReelMusicMix.normal / 2)
    }

    @Test func rampsNeverOverlapOnATrack() {
        let v = volumes([40, 35, 50], total: 300, messages: [10...20, 38...45, 120...150, 280...296])
        for track in [v.A, v.B] {
            for (a, b) in zip(track.ramps, track.ramps.dropFirst()) { #expect(a.end <= b.start + 1e-9) }
            #expect(track.ramps.allSatisfy { $0.end > $0.start })
        }
    }

    @Test func aTrackWithNothingOnItIsSilent() {
        let p = P.placements(durations: [100], total: 50)
        let b = P.trackVolume(slot: 1, placements: p, messageRanges: [], total: 50)
        #expect(b.ramps.isEmpty && b.initial == 0)
    }
}

struct ReelReviewTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private func source(_ kind: ReelSource.Kind, at seconds: Double, natural: Double = 0) -> ReelSource {
        ReelSource(kind: kind, date: base.addingTimeInterval(seconds), url: URL(fileURLWithPath: "/tmp/\(kind)-\(seconds)"), natural: natural)
    }

    private func plan(_ sources: [ReelSource], excluded: Set<UUID> = []) -> ReelBuilder.Plan {
        ReelBuilder.Plan(event: Event(name: "Test"), candidates: sources, excluded: excluded)
    }

    @Test func theTimelineUsesOnlyIncludedItemsInOrder() {
        let a = source(.photo, at: 10), b = source(.message, at: 20, natural: 8), c = source(.gif, at: 30, natural: 1), d = source(.photo, at: 40)
        let p = plan([a, b, c, d], excluded: [b.id])
        #expect(p.timeline.items.map(\.kind) == [.title, .photo, .gif, .photo])
        #expect(p.timeline.items.compactMap(\.url) == [a.url, c.url, d.url])
        #expect(p.candidates.count == 4)
    }

    @Test func excludingChangesTheLengthLive() {
        let a = source(.photo, at: 1), b = source(.photo, at: 2), c = source(.message, at: 3, natural: 12)
        let all = plan([a, b, c])
        let fewer = all.excluding([c.id])
        #expect(fewer.duration < all.duration - 11)
        #expect(fewer.timeline.messageCount == 0 && fewer.timeline.photoCount == 2)
        #expect(fewer.excluding([]).timeline == all.timeline)
    }

    @Test func leavingEverythingOutLeavesOnlyTheTitleCard() {
        let a = source(.photo, at: 1)
        #expect(plan([a], excluded: [a.id]).timeline.items.map(\.kind) == [.title])
    }

    @Test func itemsKeepTheirIdentityThroughOrdering() {
        let late = source(.photo, at: 50), early = source(.photo, at: 5)
        #expect(ReelTimeline.inOrder([late, early]).map(\.id) == [early.id, late.id])
    }
}

@MainActor
struct ReelSettingsTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ReelSettings-\(UUID().uuidString)")
    }

    @Test func exclusionsAndSongsComeBackAfterARestart() async throws {
        let dir = directory()
        let tone = try ReelRenderTests.makeTone(seconds: 2)
        let named = FileManager.default.temporaryDirectory.appendingPathComponent("Dancing Queen.wav")
        try? FileManager.default.removeItem(at: named)
        try FileManager.default.copyItem(at: tone, to: named)

        let store = ReelSettingsStore(eventDirectory: dir)
        let song = try await store.addSong(from: named)
        let gone = UUID(), alsoGone = UUID()
        store.save(ReelSettings(excluded: [gone, alsoGone], songs: [song]))

        let again = ReelSettingsStore(eventDirectory: dir).load()
        #expect(again.excluded == [gone, alsoGone])
        #expect(again.songs == [song])
        #expect(song.title == "Dancing Queen")
        #expect(abs(song.duration - 2) < 0.1)
        #expect(FileManager.default.fileExists(atPath: store.url(for: song).path))
        // The copy lives inside the Event, so the original can go.
        #expect(store.url(for: song).path.hasPrefix(dir.path))
    }

    @Test func aMissingStoreIsJustEmpty() {
        #expect(ReelSettingsStore(eventDirectory: directory()).load() == ReelSettings())
    }

    @Test func aSongWhoseFileWentMissingIsDropped() async throws {
        let dir = directory()
        let store = ReelSettingsStore(eventDirectory: dir)
        let song = try await store.addSong(from: try ReelRenderTests.makeTone(seconds: 2))
        store.save(ReelSettings(songs: [song]))
        store.removeFile(of: song)
        #expect(store.load().songs.isEmpty)
    }

    @Test func aFileThatIsNotAudioIsRefusedAndNotKept() async throws {
        let dir = directory()
        let fake = FileManager.default.temporaryDirectory.appendingPathComponent("not-music-\(UUID().uuidString).mp3")
        try Data("hello".utf8).write(to: fake)
        let store = ReelSettingsStore(eventDirectory: dir)
        await #expect(throws: (any Error).self) { _ = try await store.addSong(from: fake) }
        let kept = (try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("Reel/Music").path)) ?? []
        #expect(kept.isEmpty)
    }

    @Test func theExportLeavesTheReelFolderOut() async throws {
        let root = directory()
        let store = EventStore(rootURL: root, defaults: UserDefaults(suiteName: "ReelSettings-\(UUID().uuidString)")!)
        let reel = ReelSettingsStore(eventDirectory: store.eventDirectory)
        let song = try await reel.addSong(from: try ReelRenderTests.makeTone(seconds: 2))
        reel.save(ReelSettings(songs: [song]))
        let archive = try store.exportArchive(forEvent: store.event.id)
        defer { try? FileManager.default.removeItem(at: archive) }
        // A zip lists its file names in the clear.
        let bytes = try Data(contentsOf: archive)
        #expect(bytes.range(of: Data("event.json".utf8)) != nil)
        #expect(bytes.range(of: Data("reel.json".utf8)) == nil)
        #expect(bytes.range(of: Data(song.fileName.utf8)) == nil)
    }
}
