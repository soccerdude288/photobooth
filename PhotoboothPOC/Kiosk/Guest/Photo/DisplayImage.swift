import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UIKit

/// Images prepared at the size they are drawn (points × screen scale), so SwiftUI never has to
/// shrink a 1800×1200 Composite or enlarge a 1600 px thumbnail, and then tilt the result, in one
/// soft resample. The Review card, the Making-your-print fan and the Shot moment use these.
///
/// Everything here is `nonisolated` pure drawing: call it off the main actor.
enum DisplayImage {
    /// A size in points as whole device pixels (rounded up, so an edge is never cut).
    nonisolated static func pixels(of points: CGSize, scale: CGFloat) -> CGSize {
        CGSize(width: (points.width * scale).rounded(.up), height: (points.height * scale).rounded(.up))
    }

    /// `source` scaled to fit inside `box`, aspect kept, snapped down to whole pixels at `scale`.
    nonisolated static func fitSize(of source: CGSize, in box: CGSize, scale: CGFloat) -> CGSize {
        guard source.width > 0, source.height > 0, box.width > 0, box.height > 0 else { return .zero }
        let factor = min(box.width / source.width, box.height / source.height)
        return CGSize(width: (source.width * factor * scale).rounded(.down) / scale,
                      height: (source.height * factor * scale).rounded(.down) / scale)
    }

    /// The longest side, in pixels, an image of `source` size needs to fill `box` (points × `scale`)
    /// with aspect fill, never more than the source has.
    nonisolated static func fillLongSide(of source: CGSize, filling box: CGSize, scale: CGFloat) -> Int {
        guard source.width > 0, source.height > 0 else { return 0 }
        let target = pixels(of: box, scale: scale)
        let factor = max(target.width / source.width, target.height / source.height)
        return Int((max(source.width, source.height) * min(factor, 1)).rounded(.up))
    }

    /// Shared by every Lanczos downscale (a CIContext is expensive to make and safe to share).
    private nonisolated static let lanczosContext = CIContext(options: [.cacheIntermediates: false])

    /// `image` drawn at exactly `size` points × `scale` (cropped to fill). A downscale goes through
    /// Core Image's Lanczos filter, which keeps text and edges crisp; an enlargement is drawn with
    /// high-quality interpolation.
    nonisolated static func filled(_ image: UIImage, size: CGSize, scale: CGFloat) -> UIImage {
        if let lanczos = lanczosFilled(image, size: size, scale: scale) { return lanczos }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let source = image.size
        guard source.width > 0, source.height > 0 else { return image }
        let factor = max(size.width / source.width, size.height / source.height)
        let drawn = CGSize(width: source.width * factor, height: source.height * factor)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            context.cgContext.interpolationQuality = .high
            image.draw(in: CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2,
                                  width: drawn.width, height: drawn.height))
        }
    }

    private nonisolated static func lanczosFilled(_ image: UIImage, size: CGSize, scale: CGFloat) -> UIImage? {
        guard let cg = image.cgImage, image.imageOrientation == .up, cg.width > 0, cg.height > 0 else { return nil }
        let target = pixels(of: size, scale: scale)
        let factor = max(target.width / CGFloat(cg.width), target.height / CGFloat(cg.height))
        guard factor < 1, target.width >= 1, target.height >= 1 else { return nil }
        let filter = CIFilter.lanczosScaleTransform()
        filter.inputImage = CIImage(cgImage: cg).clampedToExtent()
        filter.scale = Float(factor)
        filter.aspectRatio = 1
        guard let scaled = filter.outputImage else { return nil }
        let drawn = CGSize(width: CGFloat(cg.width) * factor, height: CGFloat(cg.height) * factor)
        let crop = CGRect(x: ((drawn.width - target.width) / 2).rounded(.down),
                          y: ((drawn.height - target.height) / 2).rounded(.down),
                          width: target.width, height: target.height)
        guard let out = lanczosContext.createCGImage(scaled, from: crop, format: .RGBA8,
                                                     colorSpace: cg.colorSpace ?? CGColorSpaceCreateDeviceRGB()) else { return nil }
        return UIImage(cgImage: out, scale: scale, orientation: .up)
    }

    /// A camera JPEG decoded straight to the pixels needed to fill `box` at `scale` (ImageIO's
    /// downsampling, EXIF orientation applied), instead of through a 1600 px thumbnail.
    nonisolated static func filled(jpeg: Data, box: CGSize, scale: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
        // EXIF orientations 5...8 are the quarter turns.
        let turned = ((properties[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
        let upright = turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let side = fillLongSide(of: upright, filling: box, scale: scale)
        guard side > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }

    /// What the Review card looks like, sized for the screen.
    struct Card: Sendable {
        /// Padding between the card's edge and the Composite, in points.
        var padding: CGFloat
        var cornerRadius: CGFloat
        var borderColor: UIColor
        var borderWidth: CGFloat = 2
        var tiltDegrees: Double = -2
    }

    /// The Review card: the Composite fitted into `box` (points) on a white mat with a border, drawn
    /// tilted at `scale`. Two passes, so nothing is shrunk and rotated at once: the Composite is first
    /// downsampled to the pixels it occupies, then the finished card is drawn rotated at 1:1.
    /// The result is the card's bounding box (a little larger than `box` because of the tilt), in
    /// points at `scale`, with transparent corners. Shadow it in SwiftUI.
    nonisolated static func tiltedCard(of composite: UIImage, in box: CGSize, scale: CGFloat, card: Card) -> UIImage {
        let inner = CGSize(width: max(box.width - card.padding * 2, 1), height: max(box.height - card.padding * 2, 1))
        let imageSize = fitSize(of: composite.size, in: inner, scale: scale)
        let cardSize = CGSize(width: imageSize.width + card.padding * 2, height: imageSize.height + card.padding * 2)
        let fitted = filled(composite, size: imageSize, scale: scale)

        let angle = card.tiltDegrees * .pi / 180
        let cos = abs(Foundation.cos(angle)), sin = abs(Foundation.sin(angle))
        let bounds = CGSize(
            width: ((cardSize.width * cos + cardSize.height * sin) * scale).rounded(.up) / scale + 1 / scale,
            height: ((cardSize.width * sin + cardSize.height * cos) * scale).rounded(.up) / scale + 1 / scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: bounds, format: format).image { context in
            let cg = context.cgContext
            cg.interpolationQuality = .high
            cg.translateBy(x: bounds.width / 2, y: bounds.height / 2)
            cg.rotate(by: angle)
            cg.translateBy(x: -cardSize.width / 2, y: -cardSize.height / 2)
            let outline = CGRect(origin: .zero, size: cardSize)
            let shape = UIBezierPath(roundedRect: outline, cornerRadius: card.cornerRadius)
            UIColor.white.withAlphaComponent(0.95).setFill()
            shape.fill()
            cg.saveGState()
            shape.addClip()
            // The Composite sits on whole pixels of the card, so the mat's edge stays crisp.
            fitted.draw(in: CGRect(x: card.padding, y: card.padding, width: imageSize.width, height: imageSize.height))
            cg.restoreGState()
            let inset = outline.insetBy(dx: card.borderWidth / 2, dy: card.borderWidth / 2)
            let border = UIBezierPath(roundedRect: inset, cornerRadius: max(card.cornerRadius - card.borderWidth / 2, 0))
            border.lineWidth = card.borderWidth
            card.borderColor.setStroke()
            border.stroke()
        }
    }
}
