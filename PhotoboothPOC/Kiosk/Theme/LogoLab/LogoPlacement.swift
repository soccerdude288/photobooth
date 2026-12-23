import CoreGraphics
import UIKit

/// How a place draws a logo variant so the mark keeps its size whatever backing it carries.
///
/// A variant with a backing (`.shadow`, `.halo`, a disc's or plate's own shadow) has a clear margin
/// baked in (`LogoRendering.padding`). A place that aspect-fit the whole image would shrink the mark
/// by that margin; instead it fits the image *less its padding* (the content: the mark, or the disc or
/// plate it sits on) to its spot and lets the padding hang outside. A variant without a backing has no
/// padding and lands exactly where it always did.
enum LogoPlacement {
    enum Alignment {
        /// The corner over the photo (`CompositeRenderer.drawCornerLogo`).
        case bottomTrailing
        case centre
        /// Leading, centred vertically (a paper panel's leading lockup).
        case leading
    }

    /// The padding baked around a rendered variant whose image is `size` px with `backing`, in px.
    ///
    /// Recovered from the size alone (the variant cache keeps only the PNG): the renderer's padding grows
    /// with the content's long edge, so exactly one content size gives an image this size.
    static func padding(imagePixelSize size: CGSize, backing: LogoTreatment.Backing) -> CGFloat {
        let long = Int(max(size.width, size.height).rounded())
        let padFor: (Int) -> Int
        switch backing {
        case .none:
            return 0
        case .shadow:
            padFor = { Int(LogoTreatments.shadowPadding(markLongEdge: CGFloat($0))) }
        case .halo:
            padFor = { LogoTreatments.haloRadius(markLongEdge: CGFloat($0)) + 1 }
        case .disc, .plate:
            padFor = { Int(LogoTreatments.backingShadow(backingLongEdge: CGFloat($0)).padding) }
        }
        var content = long
        while content > 1, content + 2 * padFor(content) > long { content -= 1 }
        return CGFloat(padFor(content))
    }

    /// `image`'s padding in its own points, for a variant drawn with `backing`.
    static func padding(of image: UIImage, backing: LogoTreatment.Backing) -> CGFloat {
        guard backing != .none, image.scale > 0 else { return 0 }
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        return padding(imagePixelSize: pixels, backing: backing) / image.scale
    }

    /// Where to draw an image of `imageSize` with `padding` on every side (same units) so its content
    /// aspect-fits `rect` with `alignment`. The returned rect reaches past `rect` by the padding, scaled.
    static func rect(imageSize: CGSize, padding: CGFloat, fitting rect: CGRect, alignment: Alignment) -> CGRect {
        let content = CGSize(width: imageSize.width - 2 * padding, height: imageSize.height - 2 * padding)
        guard content.width > 0, content.height > 0, rect.width > 0, rect.height > 0 else { return .zero }
        let fit = min(rect.width / content.width, rect.height / content.height)
        let drawn = CGSize(width: content.width * fit, height: content.height * fit)
        let origin: CGPoint
        switch alignment {
        case .bottomTrailing: origin = CGPoint(x: rect.maxX - drawn.width, y: rect.maxY - drawn.height)
        case .centre: origin = CGPoint(x: rect.midX - drawn.width / 2, y: rect.midY - drawn.height / 2)
        case .leading: origin = CGPoint(x: rect.minX, y: rect.midY - drawn.height / 2)
        }
        let pad = padding * fit
        return CGRect(x: origin.x - pad, y: origin.y - pad, width: drawn.width + 2 * pad, height: drawn.height + 2 * pad)
    }
}
