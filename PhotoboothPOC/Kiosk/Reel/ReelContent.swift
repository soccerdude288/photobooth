import Foundation
import ImageIO

/// An Event's Composites, GIFs and Guestbook Messages read straight from its folder, so a past
/// Event can be made into a reel without making it current. Test Session output and Retaken Composites
/// are left out.
struct ReelContent {
    var composites: [Composite] = []
    var messages: [GuestbookMessage] = []
    var gifs: [Gif] = []

    static func load(eventDirectory: URL) -> ReelContent {
        ReelContent(composites: items(in: eventDirectory.appendingPathComponent("Composites")) { (c: Composite, folder) in
                        var c = c; c.fileURL = folder.appendingPathComponent(c.fileURL.lastPathComponent); return c.isTest || c.retaken ? nil : c },
                    messages: items(in: eventDirectory.appendingPathComponent("Guestbook")) { (m: GuestbookMessage, folder) in
                        var m = m; m.fileURL = folder.appendingPathComponent(m.fileURL.lastPathComponent); return m.isTest ? nil : m },
                    gifs: items(in: eventDirectory.appendingPathComponent("Gifs")) { (g: Gif, folder) in
                        var g = g; g.fileURL = folder.appendingPathComponent(g.fileURL.lastPathComponent); return g.isTest ? nil : g })
    }

    private static func items<T: Decodable>(in dir: URL, rebase: (T, URL) -> T?) -> [T] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let data = try? Data(contentsOf: url), let value = try? decoder.decode(T.self, from: data) else { return nil }
            return rebase(value, dir)
        }
    }
}

/// Reads GIF files for the reel and the Gallery.
enum GifReader {
    struct Frame {
        let image: CGImage
        let delay: Double
    }

    static func delays(of url: URL) -> [Double] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [] }
        return (0..<CGImageSourceGetCount(source)).map { delay(source, $0) }
    }

    /// Seconds one pass through the GIF takes.
    static func loopDuration(of url: URL) -> Double { delays(of: url).reduce(0, +) }

    /// Every frame, no larger than `maxPixel` on its long side (nil keeps the full size).
    static func frames(of url: URL, maxPixel: Int? = nil) -> [Frame] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [] }
        return (0..<CGImageSourceGetCount(source)).compactMap { i in
            let image: CGImage?
            if let maxPixel {
                image = CGImageSourceCreateThumbnailAtIndex(source, i, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                ] as CFDictionary)
            } else {
                image = CGImageSourceCreateImageAtIndex(source, i, nil)
            }
            return image.map { Frame(image: $0, delay: delay(source, i)) }
        }
    }

    private static func delay(_ source: CGImageSource, _ index: Int) -> Double {
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let value = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        return value < 0.011 ? 0.1 : value
    }
}
