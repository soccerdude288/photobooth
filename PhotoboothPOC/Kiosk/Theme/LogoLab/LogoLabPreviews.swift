import CoreGraphics
import UIKit

/// The Logo lab's previews of the print places, drawn by the real `CompositeRenderer` on the Event's
/// Layout and cropped to where the logo lands. Pure; run off the main actor.
enum LogoLabPreviews {
    /// The Composite's scale for a preview: enough for a 200 pt tile on a Retina screen.
    static let scale: CGFloat = 0.5
    /// The preview original's long edge: the variants drawn for previews start from this copy.
    static let originalLongEdge: CGFloat = 600

    /// Whether `layout` draws the logo at `place`: the corner needs a logo spot, the paper a designed
    /// template's logo panel. The screens always do.
    static func uses(_ place: LogoPlace, layout: Layout) -> Bool {
        switch place {
        case .corner: layout.logo != nil
        case .paper: layout.design?.panels.contains { $0.logo != nil } ?? false
        case .start, .thankYou: true
        }
    }

    /// The print with `logo` in the corner over `photo` in every slot, cropped around the corner spot.
    static func corner(layout: Layout, photo: UIImage, logo: UIImage, backing: LogoTreatment.Backing, paperLogo: UIImage?,
                       caption: FooterCaption, images: LayoutImages) -> UIImage? {
        let geometry = LayoutGeometry(layout: layout)
        guard let spot = geometry.logoRect else { return nil }
        let print = CompositeRenderer().render(shots: Array(repeating: photo, count: layout.shotCount), layout: layout, overlay: nil,
                                               caption: caption, images: images, scale: scale, logo: logo, paperLogo: paperLogo,
                                               logoBacking: backing)
        // The spot sits at the photo's bottom-trailing corner: show more of the photo above and before it.
        let crop = CGRect(x: spot.minX - spot.width * 0.8, y: spot.minY - spot.height * 0.6,
                          width: spot.width * 2, height: spot.height * 1.8)
        return cropped(print, to: crop, canvas: geometry.canvas)
    }

    /// The print with `paperLogo` on its paper panel, cropped around the first panel's logo slot.
    static func paper(layout: Layout, shots: [UIImage], paperLogo: UIImage, cornerLogo: UIImage?,
                      cornerBacking: LogoTreatment.Backing, caption: FooterCaption, images: LayoutImages) -> UIImage? {
        let geometry = LayoutGeometry(layout: layout)
        guard let slot = geometry.panels.compactMap(\.logo).first else { return nil }
        let print = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil, caption: caption, images: images,
                                               scale: scale, logo: cornerLogo, paperLogo: paperLogo, logoBacking: cornerBacking)
        let crop = slot.insetBy(dx: -max(slot.width * 0.35, 60), dy: -max(slot.height * 0.45, 60))
        return cropped(print, to: crop, canvas: geometry.canvas)
    }

    /// `image` (the canvas at `scale`) cut to `rect` in canvas coordinates, kept inside the canvas.
    static func cropped(_ image: UIImage, to rect: CGRect, canvas: CGRect) -> UIImage? {
        var rect = rect
        // Slide back inside the canvas before clipping, so the crop keeps its size where it can.
        if rect.minX < canvas.minX { rect.origin.x = canvas.minX }
        if rect.minY < canvas.minY { rect.origin.y = canvas.minY }
        if rect.maxX > canvas.maxX { rect.origin.x = canvas.maxX - rect.width }
        if rect.maxY > canvas.maxY { rect.origin.y = canvas.maxY - rect.height }
        rect = rect.intersection(canvas)
        guard !rect.isEmpty, let cg = image.cgImage else { return nil }
        let pixels = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale).integral
        return cg.cropping(to: pixels).map { UIImage(cgImage: $0) }
    }
}
