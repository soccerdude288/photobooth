import Foundation

/// One song in an Event's reel soundtrack, as remembered between sessions.
struct ReelSong: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var title: String
    /// The copy inside the Event's `Reel/Music` folder.
    var fileName: String
    /// Length in seconds.
    var duration: Double
}

/// Lays several songs end to end with crossfades, looping or trimming to fit the reel, and works out
/// the volume curves (crossfade, message ducking, fade-out) that go into the audio mix. Pure data.
enum ReelPlaylist {
    /// Longest crossfade between two songs; shortened for very short songs.
    static let crossfade = 2.0
    /// Songs shorter than this are ignored.
    static let minSong = 1.0

    /// One stretch of a song placed on the reel.
    struct Placement: Equatable {
        /// Which of two audio tracks plays it. Placements alternate, so neighbours can overlap.
        let slot: Int
        /// Index into the durations passed to `placements`.
        let song: Int
        let start: Double
        /// Seconds of the song used, from its beginning.
        let length: Double
        /// Seconds it fades in over the previous song (0 for the first).
        let fadeIn: Double
        /// Seconds it fades out under the next song (0 for the last).
        var fadeOut: Double
        var end: Double { start + length }
    }

    /// Songs play in order, back to back with a crossfade. Past the last song the playlist starts over;
    /// the song running at the end of the reel is cut off there.
    static func placements(durations: [Double], total: Double) -> [Placement] {
        let usable = durations.enumerated().filter { $0.element >= minSong }
        guard !usable.isEmpty, total > 0 else { return [] }
        var result: [Placement] = []
        var next = 0
        while (result.last?.end ?? 0) < total - 1e-6 {
            let (song, length) = usable[next % usable.count]
            next += 1
            let fade = result.last.map { min(crossfade, 0.4 * $0.length, 0.4 * length) } ?? 0
            let start = (result.last?.end ?? 0) - fade
            if !result.isEmpty { result[result.count - 1].fadeOut = fade }
            result.append(Placement(slot: result.count % 2, song: song, start: start,
                                    length: min(length, total - start), fadeIn: fade, fadeOut: 0))
        }
        return result
    }

    /// A song's own gain over time: 0...1, rising over `fadeIn` and falling over `fadeOut`.
    static func gain(of p: Placement, at t: Double) -> Float {
        var g: Float = 1
        if p.fadeIn > 0, t < p.start + p.fadeIn { g = min(g, Float(max(0, (t - p.start) / p.fadeIn))) }
        if p.fadeOut > 0, t > p.end - p.fadeOut { g = min(g, Float(max(0, (p.end - t) / p.fadeOut))) }
        return g
    }

    /// One audio track's volume: the level it starts at, then ramps in order.
    struct TrackVolume: Equatable {
        let initial: Float
        let ramps: [ReelMusicMix.Ramp]
    }

    /// The volume for one track: each song's gain times the reel-wide level (ducking under messages,
    /// fade-out at the end). `setVolumeRamp` ranges can't overlap on a track, so the two curves are
    /// merged into one set of ramps; where both bend at once the product is cut into short steps.
    static func trackVolume(slot: Int, placements: [Placement], messageRanges: [ClosedRange<Double>], total: Double) -> TrackVolume {
        let level = ReelMusicMix.ramps(messageRanges: messageRanges, total: total)
        let mine = placements.filter { $0.slot == slot }
        guard let first = mine.first else { return TrackVolume(initial: 0, ramps: []) }
        func volume(_ p: Placement, _ t: Double) -> Float { gain(of: p, at: t) * ReelMusicMix.volume(at: t, ramps: level) }

        var ramps: [ReelMusicMix.Ramp] = []
        for p in mine {
            var cuts: Set<Double> = [p.start, p.start + p.fadeIn, p.end - p.fadeOut, p.end]
            for r in level {
                for t in [r.start, r.end] where t > p.start && t < p.end { cuts.insert(t) }
            }
            let sorted = cuts.sorted()
            for (a, b) in zip(sorted, sorted.dropFirst()) where b - a > 1e-6 {
                let songBends = (p.fadeIn > 0 && a < p.start + p.fadeIn) || (p.fadeOut > 0 && b > p.end - p.fadeOut)
                let levelBends = level.contains { a < $0.end && b > $0.start }
                let steps = songBends && levelBends ? 8 : 1
                for i in 0..<steps {
                    let s = a + (b - a) * Double(i) / Double(steps), e = a + (b - a) * Double(i + 1) / Double(steps)
                    ramps.append(.init(start: s, end: e, from: volume(p, s), to: volume(p, e)))
                }
            }
        }
        return TrackVolume(initial: volume(first, first.start), ramps: ramps)
    }

    /// The volume of a track at a moment (for tests); it holds its last level between ramps.
    static func volume(at time: Double, of track: TrackVolume) -> Float {
        var level = track.initial
        for r in track.ramps {
            if time < r.start { break }
            if time >= r.end { level = r.to; continue }
            return r.from + (r.to - r.from) * Float((time - r.start) / (r.end - r.start))
        }
        return level
    }
}
