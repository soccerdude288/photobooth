import AVFoundation
import AVKit
import ImageIO
import SwiftUI

/// Small pictures of reel items for the review grid, decoded off the main thread and cached.
enum ReelThumbnails {
    private static let cache = NSCache<NSString, UIImage>()

    /// A picture no larger than `maxPixel` on its long side: a photo, a GIF's first frame, or a message's opening frame.
    static func image(for source: ReelSource, maxPixel: Int) async -> UIImage? {
        let key = "\(source.url.path)#\(maxPixel)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let url = source.url, kind = source.kind, natural = source.natural
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            switch kind {
            case .photo, .gif:
                guard let file = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let thumbnail = CGImageSourceCreateThumbnailAtIndex(file, 0, [
                          kCGImageSourceCreateThumbnailFromImageAlways: true,
                          kCGImageSourceCreateThumbnailWithTransform: true,
                          kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                      ] as CFDictionary) else { return nil }
                return UIImage(cgImage: thumbnail)
            case .message:
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
                let time = CMTime(seconds: min(0.5, natural / 2), preferredTimescale: 600)
                guard let frame = try? await generator.image(at: time).image else { return nil }
                return UIImage(cgImage: frame)
            }
        }.value
        if let image { cache.setObject(image, forKey: key) }
        return image
    }
}

/// An item's thumbnail, filled to its frame.
struct ReelThumbnailView: View {
    let source: ReelSource
    var maxPixel = 480
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(.tertiarySystemFill)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: source.kind == .message ? "video" : "photo").foregroundStyle(.secondary)
            }
        }
        .clipped()
        .task(id: source.id) { image = await ReelThumbnails.image(for: source, maxPixel: maxPixel) }
    }
}

/// A large look at one item: the photo, the GIF playing, or the message playing with its sound.
struct ReelItemPreview: View {
    let source: ReelSource
    let close: () -> Void
    @State private var photo: UIImage?
    @State private var player: AVPlayer?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(0.88).ignoresSafeArea()
                .onTapGesture(perform: close)
            content
                .padding(24)
                .allowsHitTesting(source.kind == .message)
            Button(action: close) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 30)).symbolRenderingMode(.hierarchical)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .foregroundStyle(.white)
            .padding(12)
            .accessibilityLabel("Close preview")
            .accessibilityIdentifier("closeReelPreview")
        }
        .task(id: source.id) {
            if source.kind == .photo { photo = await ReelThumbnails.image(for: source, maxPixel: 1800) }
        }
        .onDisappear { player?.pause() }
    }

    @ViewBuilder private var content: some View {
        switch source.kind {
        case .photo:
            if let photo { Image(uiImage: photo).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8)) }
            else { ProgressView().tint(.white) }
        case .gif:
            AnimatedGif(url: source.url, maxPixel: 900)
        case .message:
            VideoPlayer(player: player)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .onAppear {
                    AudioRoute.useSpeaker()
                    let player = AVPlayer(url: source.url)
                    self.player = player
                    player.play()
                }
        }
    }
}
