import Foundation

/// How long things last in a party reel.
enum ReelTiming {
    static let titleCard = 3.0
    static let photo = 3.0
    /// Longest crossfade; shortened between very short items so no item overlaps two others.
    static let crossfade = 0.6
    static let gifLoops = 2
    static let minGif = 2.0

    /// How long a GIF plays: about two loops, never under `minGif`.
    static func gifDuration(loop: Double) -> Double {
        guard loop > 0.01 else { return minGif }
        let loops = max(Double(gifLoops), (minGif / loop).rounded(.up))
        return loop * loops
    }
}

/// Something that happened at the Event, ready to go in the reel.
struct ReelSource: Equatable, Sendable {
    enum Kind: Sendable { case photo, message, gif }
    let kind: Kind
    let date: Date
    let url: URL
    /// A message's length, or a GIF's single loop, in seconds. Unused for photos.
    let natural: Double
    /// The Composite's, GIF's or Guestbook Message's own id, so a choice to leave it out can be remembered.
    var id = UUID()

    /// How long it shows in the reel.
    var duration: Double {
        switch kind {
        case .photo: ReelTiming.photo
        case .message: max(natural, 0.5)
        case .gif: ReelTiming.gifDuration(loop: natural)
        }
    }
}

struct ReelItem: Equatable, Sendable {
    enum Kind: Sendable { case title, photo, message, gif }
    let index: Int
    let kind: Kind
    let url: URL?
    let start: Double
    let duration: Double
    /// How long this item crossfades in over the one before (0 for the first).
    let fadeIn: Double
    /// A GIF's single loop.
    let loop: Double
    var end: Double { start + duration }
}

/// The reel laid out in time: an optional title card, then every source in the order it happened,
/// each crossfading into the next. Pure data, so ordering and durations can be unit-tested.
struct ReelTimeline: Equatable, Sendable {
    let items: [ReelItem]

    var duration: Double { items.last?.end ?? 0 }
    var photoCount: Int { items.filter { $0.kind == .photo }.count }
    var messageCount: Int { items.filter { $0.kind == .message }.count }
    var gifCount: Int { items.filter { $0.kind == .gif }.count }

    static func make(sources: [ReelSource], hasTitleCard: Bool = true) -> ReelTimeline {
        var items: [ReelItem] = []
        func add(_ kind: ReelItem.Kind, url: URL?, duration: Double, loop: Double = 0) {
            let fade = items.last.map { min(ReelTiming.crossfade, 0.4 * $0.duration, 0.4 * duration) } ?? 0
            let start = (items.last?.end ?? 0) - fade
            items.append(ReelItem(index: items.count, kind: kind, url: url, start: start, duration: duration, fadeIn: fade, loop: loop))
        }
        if hasTitleCard { add(.title, url: nil, duration: ReelTiming.titleCard) }
        for source in inOrder(sources) {
            switch source.kind {
            case .photo: add(.photo, url: source.url, duration: source.duration)
            case .message: add(.message, url: source.url, duration: source.duration)
            case .gif: add(.gif, url: source.url, duration: source.duration, loop: source.natural)
            }
        }
        return ReelTimeline(items: items)
    }

    /// Sorted on date; the same instant keeps photos, then messages, then GIFs.
    static func inOrder(_ sources: [ReelSource]) -> [ReelSource] {
        let order: [ReelSource.Kind: Int] = [.photo: 0, .message: 1, .gif: 2]
        return sources.enumerated().sorted { a, b in
            if a.element.date != b.element.date { return a.element.date < b.element.date }
            if a.element.kind != b.element.kind { return order[a.element.kind]! < order[b.element.kind]! }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// A stretch of the timeline with the same items on screen. With two, the later one fades in
    /// over the whole stretch.
    struct Segment: Equatable {
        let start: Double
        let end: Double
        let itemIndices: [Int]
    }

    func segments() -> [Segment] {
        let eps = 1e-6
        var cuts = Set<Double>()
        for item in items { cuts.insert(item.start); cuts.insert(item.end) }
        let sorted = cuts.sorted()
        var result: [Segment] = []
        for (a, b) in zip(sorted, sorted.dropFirst()) where b - a > eps {
            let active = items.filter { $0.start <= a + eps && $0.end >= b - eps }.map(\.index)
            if !active.isEmpty { result.append(Segment(start: a, end: b, itemIndices: active)) }
        }
        return result
    }
}

/// Background music levels: ducked while a message's sound plays, faded out at the end.
enum ReelMusicMix {
    static let normal: Float = 0.8
    static let ducked: Float = 0.15
    static let ramp = 0.4
    static let fadeOut = 2.5

    struct Ramp: Equatable {
        let start: Double
        let end: Double
        let from: Float
        let to: Float
    }

    /// Ordered, non-overlapping volume ramps. The music starts at `normal`.
    static func ramps(messageRanges: [ClosedRange<Double>], total: Double) -> [Ramp] {
        var merged: [ClosedRange<Double>] = []
        for range in messageRanges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound - last.upperBound < 2 * ramp {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        var all: [Ramp] = []
        for range in merged {
            let downStart = max(0, range.lowerBound - ramp)
            all.append(Ramp(start: downStart, end: downStart + ramp, from: normal, to: ducked))
            all.append(Ramp(start: range.upperBound, end: range.upperBound + ramp, from: ducked, to: normal))
        }
        let fadeStart = max(0, total - fadeOut)
        var result: [Ramp] = []
        for r in all {
            if r.start >= fadeStart { break }
            if r.end > fadeStart {
                let f = Float((fadeStart - r.start) / (r.end - r.start))
                result.append(Ramp(start: r.start, end: fadeStart, from: r.from, to: r.from + (r.to - r.from) * f))
            } else {
                result.append(r)
            }
        }
        let levelAtFade = result.last?.to ?? normal
        result.append(Ramp(start: fadeStart, end: total, from: levelAtFade, to: 0))
        return result
    }

    /// The volume at a moment, from the ramps (for tests).
    static func volume(at time: Double, ramps: [Ramp]) -> Float {
        var level = normal
        for r in ramps {
            if time < r.start { break }
            if time >= r.end { level = r.to; continue }
            return r.from + (r.to - r.from) * Float((time - r.start) / (r.end - r.start))
        }
        return level
    }
}
