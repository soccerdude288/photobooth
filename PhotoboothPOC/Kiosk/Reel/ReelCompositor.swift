import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

/// What the compositor needs to draw one item of the reel.
struct ReelRenderItem: @unchecked Sendable {
    let index: Int
    let kind: ReelItem.Kind
    let url: URL?
    let start: Double
    let duration: Double
    /// The composition track a message's frames come from.
    let trackID: CMPersistentTrackID
    /// The finished title card.
    let titleImage: CGImage?
}

/// One stretch of the reel. One item draws as-is; with two, the later one dissolves in over the stretch.
final class ReelInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let items: [ReelRenderItem]
    let ground: CIColor

    init(timeRange: CMTimeRange, items: [ReelRenderItem], ground: CIColor) {
        self.timeRange = timeRange
        self.items = items
        self.ground = ground
        let ids = items.filter { $0.kind == .message }.map { NSNumber(value: $0.trackID) }
        requiredSourceTrackIDs = ids.isEmpty ? nil : ids
    }
}

/// Draws the reel frame by frame: title card, photos with a slow push-in, GIF loops and message
/// video, each fitted onto the themed ground. Photos and GIF frames are decoded when their item
/// comes up and dropped when it has passed, so memory holds a few items rather than the whole Event.
final class ReelCompositor: NSObject, AVVideoCompositing {
    static let canvas = CGSize(width: 1920, height: 1080)

    var sourcePixelBufferAttributes: [String: any Sendable]? { [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] }

    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? ReelInstruction,
              let buffer = request.renderContext.newPixelBuffer() else {
            request.finish(with: NSError(domain: "Reel", code: 1))
            return
        }
        let time = request.compositionTime.seconds
        let rect = CGRect(origin: .zero, size: Self.canvas)
        let ground = CIImage(color: instruction.ground).cropped(to: rect)
        let images = instruction.items.map { image(for: $0, at: time, request: request, ground: ground) }
        var result = images[0]
        if images.count == 2 {
            let range = instruction.timeRange
            let progress = (time - range.start.seconds) / max(range.duration.seconds, 0.001)
            let dissolve = CIFilter.dissolveTransition()
            dissolve.inputImage = images[0]
            dissolve.targetImage = images[1]
            dissolve.time = Float(min(max(progress, 0), 1))
            result = dissolve.outputImage ?? images[1]
        }
        Self.context.render(result, to: buffer, bounds: rect, colorSpace: Self.colorSpace)
        request.finish(withComposedVideoFrame: buffer)
    }

    func cancelAllPendingVideoCompositionRequests() {}

    private func image(for item: ReelRenderItem, at time: Double, request: AVAsynchronousVideoCompositionRequest, ground: CIImage) -> CIImage {
        let local = max(0, time - item.start)
        switch item.kind {
        case .title:
            return item.titleImage.map { CIImage(cgImage: $0) }?.cropped(to: ground.extent) ?? ground
        case .photo:
            guard let image = ReelImageCache.shared.photo(item) else { return ground }
            let p = min(max(local / item.duration, 0), 1)
            let eased = p * p * (3 - 2 * p)
            let direction: CGFloat = item.index % 2 == 0 ? 1 : -1
            return Self.fit(image, over: ground, scale: 1 + 0.07 * eased, pan: CGPoint(x: direction * (eased - 0.5) * 36, y: 0))
        case .gif:
            guard let image = ReelImageCache.shared.gifFrame(item, at: local) else { return ground }
            return Self.fit(image, over: ground)
        case .message:
            guard let buffer = request.sourceFrame(byTrackID: item.trackID) else { return ground }
            return Self.fit(CIImage(cvPixelBuffer: buffer), over: ground)
        }
    }

    /// `image` scaled to fit the canvas (never cropped), centred over `ground`, optionally pushed in.
    static func fit(_ image: CIImage, over ground: CIImage, scale extra: CGFloat = 1, pan: CGPoint = .zero) -> CIImage {
        let extent = image.extent
        let s = min(canvas.width / extent.width, canvas.height / extent.height) * extra
        let w = extent.width * s, h = extent.height * s
        let placed = image
            .transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: s, y: s))
            .transformed(by: CGAffineTransform(translationX: (canvas.width - w) / 2 + pan.x, y: (canvas.height - h) / 2 + pan.y))
        return placed.composited(over: ground).cropped(to: ground.extent)
    }
}

/// Decoded photos and GIF frames for the items being drawn now. Keeps the last few items only.
final class ReelImageCache: @unchecked Sendable {
    static let shared = ReelImageCache()

    private struct GifEntry {
        let frames: [CIImage]
        let starts: [Double]
        let loop: Double
    }

    private let lock = NSLock()
    private var photos: [Int: CIImage] = [:]
    private var gifs: [Int: GifEntry] = [:]
    private let keep = 3

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        photos.removeAll(); gifs.removeAll()
    }

    func photo(_ item: ReelRenderItem) -> CIImage? {
        lock.lock()
        if let cached = photos[item.index] { lock.unlock(); return cached }
        lock.unlock()
        guard let url = item.url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2400,
              ] as CFDictionary) else { return nil }
        let image = CIImage(cgImage: cg)
        lock.lock(); defer { lock.unlock() }
        photos[item.index] = image
        Self.trim(&photos, keeping: item.index, count: keep)
        return image
    }

    func gifFrame(_ item: ReelRenderItem, at time: Double) -> CIImage? {
        lock.lock()
        var entry = gifs[item.index]
        lock.unlock()
        if entry == nil {
            guard let url = item.url else { return nil }
            let frames = GifReader.frames(of: url)
            guard !frames.isEmpty else { return nil }
            var starts: [Double] = [], total = 0.0
            for f in frames { starts.append(total); total += f.delay }
            entry = GifEntry(frames: frames.map { CIImage(cgImage: $0.image) }, starts: starts, loop: total)
            lock.lock()
            gifs[item.index] = entry
            Self.trim(&gifs, keeping: item.index, count: keep)
            lock.unlock()
        }
        guard let entry else { return nil }
        let t = entry.loop > 0 ? time.truncatingRemainder(dividingBy: entry.loop) : 0
        let i = entry.starts.lastIndex { $0 <= t } ?? 0
        return entry.frames[i]
    }

    private static func trim<V>(_ dict: inout [Int: V], keeping index: Int, count: Int) {
        guard dict.count > count else { return }
        for key in dict.keys.sorted() where key < index - count + 1 { dict[key] = nil }
    }
}
