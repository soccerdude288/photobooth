import CoreGraphics
import Foundation
import UIKit

/// A generated Overlay waiting for the Operator's Use as Overlay or Discard. Held in
/// memory only: nothing is written until the Operator approves, and then only through
/// `EventStore.importOverlay`, the same check a manually imported Overlay passes.
struct GeneratedOverlay: Hashable, Sendable, Identifiable {
    let id = UUID()
    var request: OverlayRequest
    /// The artwork as the provider returned it.
    var art: Data
    /// The Overlay PNG: exactly the canvas size, the artwork scaled to fill it, names in the caption
    /// bands, every photo slot fully transparent.
    var png: Data
    /// The artwork's resolution against the canvas (the same notes as a generated background).
    var check: ArtworkCheck

    /// Nil when `art` isn't an image.
    init?(request: OverlayRequest, art: Data) {
        guard let image = UIImage(data: art)?.cgImage, image.width > 0, image.height > 0 else { return nil }
        let canvas = request.target.layout.canvasSize
        self.request = request
        self.art = art
        check = ArtworkCheck(kind: .background, pixelWidth: image.width, pixelHeight: image.height,
                             targetWidth: Int(canvas.width), targetHeight: Int(canvas.height),
                             hasTransparency: ArtworkCheck.hasTransparentPixels(image))
        png = OverlayComposer.png(art: image, layout: request.target.layout, caption: request.caption)
    }

    var layout: Layout { request.target.layout }

    /// The resolution notes, and a warning when the artwork has no transparent pixels: checked on the
    /// artwork, since the composed Overlay always has the slot holes.
    var notes: [ArtworkCheck.Note] {
        var notes = check.notes
        if !check.hasTransparency {
            notes.append(ArtworkCheck.Note(text: "No transparent pixels: outside the photos it covers the Layout's background and decorations.",
                                           isWarning: true))
        }
        return notes
    }
}

/// Composes an Overlay PNG for a Layout from generated artwork. The app, not the model,
/// decides where the photos are: it cuts every slot out after drawing, so no artwork covers a photo.
enum OverlayComposer {
    /// The Overlay: `art` scaled to fill the canvas, `caption` in each caption band that shows the
    /// Event's name (an Overlay stands in for them, so the print still names the party), then every
    /// slot's frame cut out, tilt included.
    static func png(art: CGImage, layout: Layout, caption: String) -> Data {
        let geometry = LayoutGeometry(layout: layout)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: geometry.canvas.size, format: format).image { context in
            let cg = context.cgContext
            drawFilled(UIImage(cgImage: art), in: geometry.canvas)

            for (text, rect) in zip(layout.texts, geometry.textRects) where text.text == nil {
                var named = text
                named.text = caption
                // A date baked in now would be wrong on the day; the Operator types one into names.
                named.showDate = false
                CompositeRenderer.draw(named, caption: nil, in: rect)
            }

            cg.setBlendMode(.clear)
            cg.setShouldAntialias(false)
            for hole in holes(in: layout) {
                // Outward to whole pixels, so no edge pixel of a slot keeps any artwork.
                cg.fill(hole.frame.integral)
                if hole.tilt != 0 {
                    cg.saveGState()
                    cg.translateBy(x: hole.frame.midX, y: hole.frame.midY)
                    cg.rotate(by: CGFloat(hole.tilt * .pi / 180))
                    cg.translateBy(x: -hole.frame.midX, y: -hole.frame.midY)
                    cg.fill(hole.frame.insetBy(dx: -1, dy: -1))
                    cg.restoreGState()
                }
            }
        }
        return image.pngData() ?? Data()
    }

    /// Each slot's frame (border included) in canvas px and its tilt in degrees, as the renderer
    /// draws it.
    static func holes(in layout: Layout) -> [(frame: CGRect, tilt: Double)] {
        let geometry = LayoutGeometry(layout: layout)
        return zip(layout.slots, geometry.slots).map { slot, frame in
            let tilt = layout.style(for: slot).tilt
            return (frame, min(max(tilt, -SlotStyle.maxTilt), SlotStyle.maxTilt))
        }
    }

    private static func drawFilled(_ image: UIImage, in rect: CGRect) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        let scale = max(rect.width / image.size.width, rect.height / image.size.height)
        image.draw(in: CGRect(x: rect.midX - image.size.width * scale / 2, y: rect.midY - image.size.height * scale / 2,
                              width: image.size.width * scale, height: image.size.height * scale))
    }
}
