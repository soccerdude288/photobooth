import Foundation
import ImageIO
import Observation
import UIKit

/// One finished Composite or GIF the Attract Screen can show off.
struct RecentItem: Identifiable, Hashable, Sendable {
    enum Kind: Sendable { case composite, gif }

    let id: UUID
    let kind: Kind
    let fileURL: URL
    let createdAt: Date

    /// The Event's newest non-test Composites and GIFs, newest first.
    static func select(composites: [Composite], gifs: [Gif], limit: Int = 6) -> [RecentItem] {
        let all = composites.filter { !$0.isTest }.map { RecentItem(id: $0.id, kind: .composite, fileURL: $0.fileURL, createdAt: $0.createdAt) }
            + gifs.filter { !$0.isTest }.map { RecentItem(id: $0.id, kind: .gif, fileURL: $0.fileURL, createdAt: $0.createdAt) }
        return Array(all.sorted { $0.createdAt > $1.createdAt }.prefix(max(limit, 0)))
    }
}

/// A downsized, decoded image (or GIF frames) ready to draw. Decoded once, never per frame.
final class RecentMedia: @unchecked Sendable {
    let frames: [UIImage]
    /// Seconds for one pass through `frames` (0 for a still).
    let duration: TimeInterval

    init(frames: [UIImage], duration: TimeInterval = 0) {
        self.frames = frames
        self.duration = duration
    }

    var still: UIImage? { frames.first }
    var isAnimated: Bool { frames.count > 1 }
    var aspectRatio: CGFloat { still.map { $0.size.width / max($0.size.height, 1) } ?? 1 }
}

enum RecentMediaLoader {
    /// Longest edge of a decoded thumbnail, in pixels (about 2× the largest on-screen use).
    static let stillPixels = 1100
    static let gifFramePixels = 560
    static let maxGifFrames = 24

    static func load(_ item: RecentItem) -> RecentMedia? {
        guard let source = CGImageSourceCreateWithURL(item.fileURL as CFURL, nil) else { return nil }
        switch item.kind {
        case .composite:
            guard let image = thumbnail(source, index: 0, pixels: stillPixels) else { return nil }
            return RecentMedia(frames: [image])
        case .gif:
            let count = CGImageSourceGetCount(source)
            guard count > 0 else { return nil }
            let stride = max(1, Int((Double(count) / Double(maxGifFrames)).rounded(.up)))
            let indices = Swift.stride(from: 0, to: count, by: stride)
            let frames = indices.compactMap { thumbnail(source, index: $0, pixels: gifFramePixels) }
            guard !frames.isEmpty else { return nil }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0.5
            return RecentMedia(frames: frames, duration: Double(count) * max(delay, 0.05))
        }
    }

    private static func thumbnail(_ source: CGImageSource, index: Int, pixels: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

/// What the Attract Screen shows besides the live preview: a small "Recently at the booth" card
/// that cycles through the Event's latest Composites and GIFs, and (after a while with no touch)
/// a full-screen showcase of them. A touch always returns to the live view.
@Observable
@MainActor
final class AttractRecentsModel {
    enum Mode: Equatable { case strip, showcase }

    struct Timings: Sendable {
        /// How long each item stays up.
        var itemDuration: Duration = .seconds(4)
        /// No touch for this long starts the showcase.
        var idleBeforeShowcase: Duration = .seconds(60)
        var showcaseDuration: Duration = .seconds(15)
        /// Granularity of the loop; the other durations should be multiples of it.
        var step: Duration = .seconds(1)
    }

    private(set) var mode: Mode = .strip
    private(set) var index = 0
    /// Items whose media decoded, newest first. Empty while `showRecents` is off.
    private(set) var items: [RecentItem] = []
    private(set) var media: [UUID: RecentMedia] = [:]

    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let timings: Timings
    @ObservationIgnored private let loader: @Sendable (RecentItem) -> RecentMedia?
    @ObservationIgnored private var loaded: [RecentItem] = []
    @ObservationIgnored private var showRecents = true
    @ObservationIgnored private var showcaseEnabled = true
    @ObservationIgnored private var sinceRotation = Duration.zero
    @ObservationIgnored private var sinceTouch = Duration.zero
    @ObservationIgnored private var inShowcase = Duration.zero

    init(clock: any Clock<Duration> = ContinuousClock(), timings: Timings = Timings(),
         loader: @escaping @Sendable (RecentItem) -> RecentMedia? = RecentMediaLoader.load) {
        self.clock = clock
        self.timings = timings
        self.loader = loader
    }

    var current: RecentItem? { items.isEmpty ? nil : items[index % items.count] }
    var currentMedia: RecentMedia? { current.flatMap { media[$0.id] } }
    var showcaseActive: Bool { mode == .showcase && !items.isEmpty }

    /// The Event's operator settings. Turning recents off hides everything.
    func apply(showRecents: Bool, showcase: Bool) {
        self.showRecents = showRecents
        showcaseEnabled = showcase
        publish()
    }

    /// Picks the newest items and decodes any not yet cached (in the background); the cache is
    /// pruned to what is still wanted, so it never grows past `limit` items.
    func refresh(composites: [Composite], gifs: [Gif], limit: Int = 6) async {
        let wanted = RecentItem.select(composites: composites, gifs: gifs, limit: limit)
        let have = media
        let loader = loader
        let fresh: [UUID: RecentMedia] = await Task.detached {
            var result: [UUID: RecentMedia] = [:]
            for item in wanted where have[item.id] == nil {
                if let decoded = loader(item) { result[item.id] = decoded }
            }
            return result
        }.value
        var next: [UUID: RecentMedia] = [:]
        for item in wanted { if let m = have[item.id] ?? fresh[item.id] { next[item.id] = m } }
        media = next
        loaded = wanted.filter { next[$0.id] != nil }
        publish()
    }

    /// Any touch: back to the live view, and the idle clock restarts.
    func touched() {
        sinceTouch = .zero
        if mode == .showcase {
            mode = .strip
            sinceRotation = .zero
        }
    }

    /// Rotates items and runs the idle showcase until cancelled.
    func run() async {
        while !Task.isCancelled {
            do { try await clock.sleep(for: timings.step) } catch { return }
            tick()
        }
    }

    private func tick() {
        guard !items.isEmpty else {
            sinceRotation = .zero
            sinceTouch += timings.step
            return
        }
        sinceRotation += timings.step
        if sinceRotation >= timings.itemDuration {
            sinceRotation = .zero
            index = (index + 1) % items.count
        }
        switch mode {
        case .strip:
            sinceTouch += timings.step
            if showcaseEnabled, sinceTouch >= timings.idleBeforeShowcase {
                mode = .showcase
                inShowcase = .zero
            }
        case .showcase:
            inShowcase += timings.step
            if inShowcase >= timings.showcaseDuration {
                mode = .strip
                sinceTouch = .zero
            }
        }
    }

    /// Debug/preview: start in the showcase.
    func startShowcaseNow() { if !items.isEmpty { mode = .showcase; inShowcase = .zero } }

    private func publish() {
        let previous = current?.id
        items = showRecents ? loaded : []
        index = previous.flatMap { id in items.firstIndex { $0.id == id } } ?? 0
        if items.isEmpty { mode = .strip }
    }
}
