import CoreGraphics
import UIKit

/// How one print sheet is fitted around the dead bands (`PrintDeadZone`). Works on the portrait 1200×1800 sheet
/// `PrintImage` sends, in top-left pixel coordinates.
///
/// A strip sheet is two 2×6 strips the printer cuts down the middle (x = 600), so each half is fitted on its own:
/// a band on the left or right edge touches one strip, a band on the top or bottom touches both, and nothing
/// moves across the cut. A Layout whose content already keeps clear of the bands is printed as it is; only the
/// bands are painted with the background.
struct DeadZoneSheet: Sendable {
    static let size = CGSize(width: 1200, height: 1800)
    static let bounds = CGRect(origin: .zero, size: size)
    /// Content this close to a band still counts as touching it (about 1 mm).
    static let clearance: CGFloat = 12

    enum Plan: Equatable, Sendable {
        /// No band reaches this part of the sheet.
        case untouched
        /// The content keeps clear of the bands: paint them, move nothing.
        case fillBand
        /// Draw the part's content into `destination`, clipped to `clip`, then paint the bands.
        case redraw(destination: CGRect, clip: CGRect)
    }

    struct Part: Equatable, Sendable {
        let region: CGRect
        /// The bands inside `region`.
        let bands: [CGRect]
        let plan: Plan
    }

    let zone: PrintDeadZone
    let kind: PrintSheetKind
    /// Where the Layout puts anything, in sheet pixels. Nil when unknown: the whole sheet.
    let content: CGRect?
    /// The template's background, or white.
    let background: UIColor

    init(zone: PrintDeadZone, kind: PrintSheetKind, layout: Layout?) {
        self.zone = zone
        self.kind = kind
        content = layout.flatMap(Self.contentBounds(of:))
        background = Self.background(of: layout)
    }

    init(zone: PrintDeadZone, kind: PrintSheetKind, content: CGRect?, background: UIColor) {
        self.zone = zone
        self.kind = kind
        self.content = content
        self.background = background
    }

    /// One edge's whole band, across the sheet; nil when that edge has none.
    func band(_ edge: PrintDeadZone.Edge) -> CGRect? {
        let w = zone.widthPixels(edge), s = Self.size
        guard w > 0 else { return nil }
        switch edge {
        case .top: return CGRect(x: 0, y: 0, width: s.width, height: w)
        case .bottom: return CGRect(x: 0, y: s.height - w, width: s.width, height: w)
        case .left: return CGRect(x: 0, y: 0, width: w, height: s.height)
        case .right: return CGRect(x: s.width - w, y: 0, width: w, height: s.height)
        }
    }

    /// Every band, in `Edge` order.
    var bands: [CGRect] { PrintDeadZone.Edge.allCases.compactMap(band) }

    /// The whole sheet, or each strip of a strip sheet.
    static func regions(_ kind: PrintSheetKind) -> [CGRect] {
        guard kind == .strips else { return [bounds] }
        let half = size.width / 2
        return [CGRect(x: 0, y: 0, width: half, height: size.height), CGRect(x: half, y: 0, width: half, height: size.height)]
    }

    var parts: [Part] {
        Self.regions(kind).map { region in
            // How far each edge's band reaches into this region.
            var inset: [PrintDeadZone.Edge: CGFloat] = [:]
            var hits: [CGRect] = []
            for edge in PrintDeadZone.Edge.allCases {
                guard let band = band(edge) else { continue }
                let hit = region.intersection(band)
                guard !hit.isNull, hit.width > 0, hit.height > 0 else { continue }
                hits.append(hit)
                inset[edge] = edge == .top || edge == .bottom ? hit.height : hit.width
            }
            guard !hits.isEmpty else { return Part(region: region, bands: [], plan: .untouched) }
            let top = inset[.top] ?? 0, bottom = inset[.bottom] ?? 0, left = inset[.left] ?? 0, right = inset[.right] ?? 0
            let usable = CGRect(x: region.minX + left, y: region.minY + top,
                                width: max(region.width - left - right, 1), height: max(region.height - top - bottom, 1))
            let inRegion = (content ?? Self.bounds).intersection(region)
            if !inRegion.isNull,
               !hits.contains(where: { inRegion.intersects($0.insetBy(dx: -Self.clearance, dy: -Self.clearance)) }) {
                return Part(region: region, bands: hits, plan: .fillBand)
            }
            switch zone.mode {
            case .shrinkToFit:
                let scale = min(usable.width / region.width, usable.height / region.height)
                let size = CGSize(width: region.width * scale, height: region.height * scale)
                let destination = CGRect(x: usable.midX - size.width / 2, y: usable.midY - size.height / 2,
                                         width: size.width, height: size.height)
                // Clip to the shrunk part itself: the rest of the sheet comes along in the draw, and on a strip sheet
                // the neighbouring strip would otherwise show in the gap beside the cut.
                return Part(region: region, bands: hits,
                            plan: .redraw(destination: destination, clip: destination.intersection(usable)))
            case .shift:
                // Away from a single band by its width; between two opposite bands, by the difference.
                return Part(region: region, bands: hits,
                            plan: .redraw(destination: region.offsetBy(dx: left - right, dy: top - bottom), clip: usable))
            }
        }
    }

    /// Which strips a band touches, 0 = left, 1 = right. Empty for a whole 4×6.
    var stripsTouched: [Int] {
        guard kind == .strips else { return [] }
        return parts.enumerated().compactMap { $0.element.plan == .untouched ? nil : $0.offset }
    }

    /// No band makes anything move: each one misses the sheet or the Layout already keeps clear of it.
    var needsNoScaling: Bool { parts.allSatisfy { !$0.plan.redraws } }

    /// The sheet fitted around the bands. `sheet` is the 1200×1800 portrait sheet.
    func apply(to sheet: CGImage) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let source = UIImage(cgImage: sheet)
        let image = UIGraphicsImageRenderer(size: Self.size, format: format).image { context in
            let cg = context.cgContext
            cg.interpolationQuality = .high
            source.draw(in: Self.bounds)
            for part in parts {
                switch part.plan {
                case .untouched: continue
                case .fillBand: break
                case let .redraw(destination, clip):
                    background.setFill()
                    cg.fill(part.region)
                    cg.saveGState()
                    cg.clip(to: clip)
                    // Scale the region onto `destination`, taking the rest of the sheet along so the clip decides.
                    let scale = destination.width / part.region.width
                    source.draw(in: CGRect(x: destination.minX - part.region.minX * scale,
                                           y: destination.minY - part.region.minY * scale,
                                           width: Self.size.width * scale, height: Self.size.height * scale))
                    cg.restoreGState()
                }
                background.setFill()
                for band in part.bands { cg.fill(band) }
            }
        }
        return image.cgImage ?? sheet
    }

    // MARK: - Layout facts

    /// The colour the band is painted: a designed template's ground, else the Layout's background colour, else white.
    static func background(of layout: Layout?) -> UIColor {
        guard let layout else { return .white }
        if let design = layout.design, let style = PrintLook.style(id: design.lookID) {
            return LayoutColor.ui(style.palette.ground, fallback: .white)
        }
        return LayoutColor.ui(layout.background.colorHex, fallback: .white)
    }

    /// Everything the Layout draws, on the portrait sheet. Designed templates and background images reach the
    /// whole sheet. Doesn't know about the Event's Overlay: any of it inside the band is lost either way.
    static func contentBounds(of layout: Layout) -> CGRect {
        if layout.design != nil || layout.background.imageFileName != nil { return bounds }
        let geometry = LayoutGeometry(layout: layout)
        // Tilted slots and shadows reach a little past their frame.
        let slots = zip(layout.slots, geometry.slots).map { slot, frame -> CGRect in
            let style = layout.style(for: slot)
            let reach = (style.shadow ? 24 : 0) + abs(style.tilt) / SlotStyle.maxTilt * 0.07 * max(frame.width, frame.height)
            return frame.insetBy(dx: -reach, dy: -reach)
        }
        let rects = slots + geometry.textRects + geometry.stickerRects + [geometry.logoRect].compactMap { $0 }
        guard let first = rects.first else { return .null }
        let union = rects.dropFirst().reduce(first) { $0.union($1) }
        return toSheet(union, canvas: geometry.canvas.size).intersection(bounds)
    }

    /// A rect on the Composite's canvas, on the portrait sheet. A landscape canvas is turned as `PrintImage` turns it:
    /// its top edge becomes the sheet's left, its left edge the sheet's bottom.
    static func toSheet(_ rect: CGRect, canvas: CGSize) -> CGRect {
        if canvas.height >= canvas.width {
            let sx = size.width / canvas.width, sy = size.height / canvas.height
            return CGRect(x: rect.minX * sx, y: rect.minY * sy, width: rect.width * sx, height: rect.height * sy)
        }
        let u = rect.minX / canvas.width, v = rect.minY / canvas.height
        let w = rect.width / canvas.width, h = rect.height / canvas.height
        return CGRect(x: v * size.width, y: (1 - u - w) * size.height, width: h * size.width, height: w * size.height)
    }
}

extension DeadZoneSheet.Plan {
    var redraws: Bool { if case .redraw = self { true } else { false } }
}
