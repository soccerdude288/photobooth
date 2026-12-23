import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// The small JPEGs a Remote's Gallery shows: a Composite, a GIF's first frame or a Guestbook
/// Message's poster frame, about `RemoteMediaThumbnail.longEdge` px on the long edge. Nothing here
/// touches the main actor; `RemoteHost` calls it from a utility-priority task. Nothing is cached:
/// the Remote fetches thumbnails each visit.
enum RemoteThumbnails {
    /// The file a thumbnail is made from.
    struct Source: Hashable, Sendable {
        var url: URL
        var kind: RemoteMediaItem.Kind
        /// A Guestbook Message's length in seconds; 0 otherwise.
        var duration: TimeInterval = 0
    }

    /// The thumbnail's JPEG, or nil when the file can't be read.
    static func jpeg(for source: Source, longEdge: Int = RemoteMediaThumbnail.longEdge,
                     maxBytes: Int = RemoteMediaThumbnail.maxBytes) async -> Data? {
        let image: CGImage?
        switch source.kind {
        case .composite, .gif: image = still(source.url, longEdge: longEdge)
        case .message: image = await posterFrame(source.url, duration: source.duration, longEdge: longEdge)
        }
        return image.flatMap { encode($0, maxBytes: maxBytes) }
    }

    /// The first image in the file, decoded straight to the thumbnail's size (never at full size).
    private static func still(_ url: URL, longEdge: Int) -> CGImage? {
        guard let file = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(file, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
        ] as CFDictionary)
    }

    /// A frame just after the Message starts, as the Party Reel's grid shows it.
    private static func posterFrame(_ url: URL, duration: TimeInterval, longEdge: Int) async -> CGImage? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: longEdge, height: longEdge)
        let time = CMTime(seconds: min(0.5, duration / 2), preferredTimescale: 600)
        return try? await generator.image(at: time).image
    }

    /// JPEG at falling quality until it fits in `maxBytes`.
    private static func encode(_ image: CGImage, maxBytes: Int) -> Data? {
        for quality in [0.7, 0.5, 0.3] {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            if data.length <= maxBytes { return data as Data }
        }
        return nil
    }
}
