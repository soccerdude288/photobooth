import CoreGraphics

/// Pixel geometry for a Layout. All rects use the Composite's scale-1 canvas coordinates, are
/// whole pixels, and lie inside the 40 px safe area (clamped before any tilt or rotation applies),
/// except a full-bleed slot, which may reach the canvas edge.
struct LayoutGeometry: Sendable {
    let canvas: CGRect
    /// Outer frame of each photo slot (border included), in `Layout.slots` order.
    let slots: [CGRect]
    /// Where each slot's Shot is drawn: the slot rect inside its border.
    let photoRects: [CGRect]
    let textRects: [CGRect]
    let stickerRects: [CGRect]
    /// Where the host logo goes (`Layout.logo`), nil when the Layout has no logo spot.
    let logoRect: CGRect?
    /// Pixel rects of a designed template's panels, in `design.panels` order.
    let panels: [PanelRects]

    struct PanelRects: Sendable {
        let frame: CGRect?
        let lockup: CGRect
        let lockupAlone: CGRect
        let logo: CGRect?
    }

    /// The first caption band, or `.zero` when the Layout has none.
    var footer: CGRect { textRects.first ?? .zero }

    init(layout: Layout) {
        let size = layout.canvasSize
        canvas = CGRect(origin: .zero, size: size)
        func pixels(_ rect: LayoutRect) -> CGRect {
            Self.clampedToSafeArea(CGRect(x: rect.x * size.width, y: rect.y * size.height,
                                          width: rect.width * size.width, height: rect.height * size.height), canvas: size)
        }
        func bleeding(_ rect: LayoutRect) -> CGRect {
            CGRect(x: rect.x * size.width, y: rect.y * size.height, width: rect.width * size.width,
                   height: rect.height * size.height).integral.intersection(CGRect(origin: .zero, size: size))
        }
        slots = layout.slots.map { $0.bleeds ? bleeding($0.rect) : pixels($0.rect) }
        photoRects = zip(layout.slots, slots).map { slot, frame in
            let style = layout.style(for: slot)
            let side = CGFloat(style.borderWidth)
            let bottom = CGFloat(style.bottomBorderWidth ?? style.borderWidth)
            return CGRect(x: frame.minX + side, y: frame.minY + side,
                          width: max(frame.width - 2 * side, 1), height: max(frame.height - side - bottom, 1))
        }
        textRects = layout.texts.map { pixels($0.rect) }
        stickerRects = layout.stickers.map { pixels($0.rect) }
        logoRect = layout.logo.map(pixels)
        panels = (layout.design?.panels ?? []).map {
            PanelRects(frame: $0.frame.map(pixels), lockup: pixels($0.lockup), lockupAlone: pixels($0.lockupAlone),
                       logo: $0.logo.map(pixels))
        }
    }

    init(preset: LayoutPreset) { self.init(layout: preset.layout) }

    /// `rect` moved and shrunk, in that order, to fit the safe area, rounded to whole pixels.
    static func clampedToSafeArea(_ rect: CGRect, canvas: CGSize) -> CGRect {
        let inset = LayoutPreset.safeAreaInset
        let safe = CGRect(origin: .zero, size: canvas).insetBy(dx: inset, dy: inset)
        let width = min(max(rect.width, 1), safe.width).rounded()
        let height = min(max(rect.height, 1), safe.height).rounded()
        let x = min(max(rect.minX, safe.minX), safe.maxX - width).rounded()
        let y = min(max(rect.minY, safe.minY), safe.maxY - height).rounded()
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func normalized(_ rect: CGRect, canvas: CGSize) -> LayoutRect {
        LayoutRect(x: rect.minX / canvas.width, y: rect.minY / canvas.height,
                   width: rect.width / canvas.width, height: rect.height / canvas.height)
    }
}
