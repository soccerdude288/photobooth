import ImageIO
import UIKit

/// Starting Overlay PNG for an Operator to customize for an Event, and the check an Overlay
/// the Operator loads must pass.
enum OverlayTemplate {
    enum ValidationError: Error, Equatable, LocalizedError {
        case notAnImage
        case notPNG
        case wrongSize(found: CGSize, expected: CGSize)

        var errorDescription: String? {
            switch self {
            case .notAnImage: return "That file isn't an image."
            case .notPNG: return "The Overlay must be a PNG."
            case .wrongSize(let found, let expected):
                return "The Overlay must be exactly \(Int(expected.width)) × \(Int(expected.height)) px for this Layout. "
                    + "This one is \(Int(found.width)) × \(Int(found.height)) px."
            }
        }
    }

    /// Pixel size of encoded image data, read without decoding the bitmap.
    static func pixelSize(of data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: width, height: height)
    }

    /// Throws unless `data` is a PNG exactly the Layout's canvas size.
    static func validate(pngData data: Data, for preset: LayoutPreset) throws {
        try validate(pngData: data, canvas: preset.canvasSize)
    }

    static func validate(pngData data: Data, canvas: CGSize) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let size = pixelSize(of: data) else {
            throw ValidationError.notAnImage
        }
        guard CGImageSourceGetType(source) as String? == "public.png" else { throw ValidationError.notPNG }
        guard size == canvas else {
            throw ValidationError.wrongSize(found: size, expected: canvas)
        }
    }

    static func png(for preset: LayoutPreset, eventName: String) -> Data {
        png(for: preset.layout, eventName: eventName)
    }

    /// A starting Overlay: an outline, transparent photo slots, and a paper band behind each
    /// caption showing the Event name and a `[date]` placeholder.
    static func png(for layout: Layout, eventName: String) -> Data {
        let geometry = LayoutGeometry(layout: layout)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: layout.canvasSize, format: format).image { context in
            let ink = UIColor(red: 28 / 255, green: 28 / 255, blue: 30 / 255, alpha: 1)
            let subtle = UIColor(red: 107 / 255, green: 107 / 255, blue: 112 / 255, alpha: 1)

            context.cgContext.setStrokeColor(ink.cgColor)
            context.cgContext.setLineWidth(2)
            context.cgContext.stroke(geometry.canvas.insetBy(dx: 20, dy: 20))

            // Slots stay alpha-zero; each caption band supplies a legible paper surface.
            for (text, band) in zip(layout.texts, geometry.textRects) where text.text == nil {
                UIColor(red: 244 / 255, green: 239 / 255, blue: 230 / 255, alpha: 1).setFill()
                context.fill(band)

                let titleSize = min(band.width < 1200 ? 43 : 64, band.height * 0.45)
                let serif = UIFont.systemFont(ofSize: titleSize).fontDescriptor.withDesign(.serif)
                let titleFont = serif.map { UIFont(descriptor: $0, size: titleSize) }
                    ?? UIFont.systemFont(ofSize: titleSize)
                let dateFont = UIFont.systemFont(ofSize: band.width < 1200 ? 20 : 24, weight: .semibold)
                let title = NSAttributedString(string: eventName, attributes: [.font: titleFont, .foregroundColor: ink])
                let date = NSAttributedString(string: "[date]", attributes: [.font: dateFont, .foregroundColor: subtle])
                let titleBounds = title.boundingRect(with: band.size, options: [.usesLineFragmentOrigin], context: nil)
                let dateBounds = date.boundingRect(with: band.size, options: [.usesLineFragmentOrigin], context: nil)
                let spacing: CGFloat = band.width < 1200 ? 3 : 12
                let top = band.midY - (titleBounds.height + spacing + dateBounds.height) / 2
                context.cgContext.saveGState()
                context.cgContext.clip(to: band)
                title.draw(at: CGPoint(x: band.midX - titleBounds.width / 2, y: top))
                date.draw(at: CGPoint(x: band.midX - dateBounds.width / 2, y: top + titleBounds.height + spacing))
                context.cgContext.restoreGState()
            }
        }
        return image.pngData() ?? Data()
    }
}
