import CoreGraphics
import Foundation
import UIKit

/// Where a generated image goes in a Layout.
enum ArtworkKind: String, Codable, CaseIterable, Hashable, Sendable {
    /// `Layout.background.imageFileName`: fills the canvas behind the photos.
    case background
    /// A `LayoutSticker`: a small cut-out decoration.
    case sticker

    var title: String { self == .background ? "Background" : "Sticker" }
}

/// One `generate_image` request, kept so Regenerate can ask again without a chat turn.
struct ImageRequest: Hashable, Sendable {
    var kind: ArtworkKind
    /// The model's description, before the app adds the print constraints.
    var prompt: String
    var transparent: Bool
    /// The canvas the image is for when it was asked.
    var isPortrait: Bool
}

/// A generated image waiting for the Operator's Use this or Discard. Held in memory only: nothing is
/// written to disk until Use this (`LayoutStore.importImage`), so a discarded one leaves no file.
struct GeneratedImage: Hashable, Sendable, Identifiable {
    let id = UUID()
    var request: ImageRequest
    /// PNG data, as the provider returned it.
    var data: Data
    var check: ArtworkCheck

    /// Nil when `data` isn't an image.
    init?(request: ImageRequest, data: Data) {
        guard let check = ArtworkCheck(data: data, kind: request.kind, isPortrait: request.isPortrait) else { return nil }
        self.request = request
        self.data = data
        self.check = check
    }
}

/// The print checks on a generated image: resolution against what it fills at 300 dpi, and whether a
/// sticker has any transparent pixels. Shown to the Operator before Use this.
struct ArtworkCheck: Hashable, Sendable {
    /// Under this share of the pixels a sharp print needs, the note becomes a warning.
    static let lowResolutionFraction = 0.6

    struct Note: Hashable, Sendable {
        var text: String
        var isWarning: Bool
    }

    var kind: ArtworkKind
    var pixelWidth: Int
    var pixelHeight: Int
    /// What the image fills on the print, in canvas px: the canvas for a background, the sticker's
    /// placed rect for a sticker.
    var targetWidth: Int
    var targetHeight: Int
    var hasTransparency: Bool

    /// The image's pixels as a share of the pixels it fills on the print.
    var pixelFraction: Double {
        Double(pixelWidth * pixelHeight) / Double(max(1, targetWidth * targetHeight))
    }

    var isUpscaled: Bool { pixelFraction < 1 }
    var isLowResolution: Bool { pixelFraction < Self.lowResolutionFraction }
    /// A sticker with no transparent pixels prints as a solid rectangle.
    var isOpaqueSticker: Bool { kind == .sticker && !hasTransparency }

    var notes: [Note] {
        var notes: [Note] = []
        if isUpscaled {
            notes.append(Note(text: "Upscaled from \(pixelWidth)×\(pixelHeight) to \(targetWidth)×\(targetHeight) for print.",
                              isWarning: false))
        }
        if isLowResolution {
            let percent = Int((pixelFraction * 100).rounded())
            notes.append(Note(text: "Low resolution: \(percent)% of the pixels a sharp print needs, so it may print soft.",
                              isWarning: true))
        }
        if isOpaqueSticker {
            notes.append(Note(text: "No transparent pixels: this sticker will print as a solid rectangle.", isWarning: true))
        }
        return notes
    }

    init(kind: ArtworkKind, pixelWidth: Int, pixelHeight: Int, targetWidth: Int, targetHeight: Int, hasTransparency: Bool) {
        self.kind = kind
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.targetWidth = targetWidth
        self.targetHeight = targetHeight
        self.hasTransparency = hasTransparency
    }

    /// Decodes `data` and checks it for a canvas of that orientation. Nil when it isn't an image.
    init?(data: Data, kind: ArtworkKind, isPortrait: Bool) {
        guard let image = UIImage(data: data)?.cgImage, image.width > 0, image.height > 0 else { return nil }
        let target: CGSize
        switch kind {
        case .background:
            target = Layout.canvasSize(isPortrait: isPortrait)
        case .sticker:
            let rect = ArtworkPlacement.stickerRect(pixelWidth: image.width, pixelHeight: image.height, isPortrait: isPortrait)
            target = ArtworkPlacement.pixelSize(of: rect, isPortrait: isPortrait)
        }
        self.init(kind: kind, pixelWidth: image.width, pixelHeight: image.height,
                  targetWidth: Int(target.width.rounded()), targetHeight: Int(target.height.rounded()),
                  hasTransparency: Self.hasTransparentPixels(image))
    }

    /// Draws the image into a known RGBA buffer and looks for any alpha under 255: a PNG can carry an
    /// alpha channel that is opaque everywhere. Large images are scanned at up to 512 px, where a
    /// transparent area still shows as partial alpha.
    static func hasTransparentPixels(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        let scale = min(1, 512 / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return false }
        var index = 3
        while index < pixels.count {
            if pixels[index] < 255 { return true }
            index += 4
        }
        return false
    }
}

/// Where a kept sticker lands until the assistant or the Operator moves it.
enum ArtworkPlacement {
    /// A new sticker's long edge, in canvas px (1.2 in at 300 dpi).
    static let stickerLongEdge = 360.0
    /// Gap between the sticker and the safe margin, in canvas px.
    static let stickerGap = 20.0

    /// The top-right corner inside the safe area, keeping the image's aspect.
    static func stickerRect(pixelWidth: Int, pixelHeight: Int, isPortrait: Bool) -> LayoutRect {
        let canvas = Layout.canvasSize(isPortrait: isPortrait)
        let (cw, ch) = (Double(canvas.width), Double(canvas.height))
        let aspect = Double(pixelWidth) / Double(max(1, pixelHeight))
        let (w, h) = aspect >= 1 ? (stickerLongEdge, stickerLongEdge / aspect) : (stickerLongEdge * aspect, stickerLongEdge)
        let inset = Double(LayoutPreset.safeAreaInset) + stickerGap
        return LayoutRect(x: (cw - inset - w) / cw, y: inset / ch, width: w / cw, height: h / ch)
    }

    static func pixelSize(of rect: LayoutRect, isPortrait: Bool) -> CGSize {
        let canvas = Layout.canvasSize(isPortrait: isPortrait)
        return CGSize(width: rect.width * Double(canvas.width), height: rect.height * Double(canvas.height))
    }
}
