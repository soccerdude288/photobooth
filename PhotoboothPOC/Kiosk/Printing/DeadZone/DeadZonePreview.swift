import UIKit

/// The Operator's preview of a print with the dead band: the sheet as it is sent (fitted when the workaround is
/// on), the band shaded where the head leaves the paper blank, the 2×6 cut on a strip sheet, and each edge named
/// as the calibration print names it.
enum DeadZonePreview {
    struct Rendered {
        let image: UIImage
        let sheet: DeadZoneSheet
    }

    /// Renders `layout` with sample Shots as the printer would get it.
    nonisolated static func render(layout: Layout, zone: PrintDeadZone, overlay: UIImage?, caption: FooterCaption,
                                   images: LayoutImages, shots: [UIImage], displayWidth: CGFloat = 480) -> Rendered? {
        let composite = CompositeRenderer().render(shots: shots, layout: layout, overlay: overlay, caption: caption,
                                                   images: images, scale: 1)
        guard let cg = composite.cgImage, let portrait = PrintImage.portraitSheet(cg) else { return nil }
        let sheet = DeadZoneSheet(zone: zone, kind: PrintSheetKind(layoutID: layout.id), layout: layout)
        let printed = zone.isEnabled ? sheet.apply(to: portrait) : portrait
        return Rendered(image: annotate(printed, sheet: sheet, displayWidth: displayWidth), sheet: sheet)
    }

    nonisolated static func annotate(_ printed: CGImage, sheet: DeadZoneSheet, displayWidth: CGFloat) -> UIImage {
        let label: CGFloat = 34
        let scale = displayWidth / DeadZoneSheet.size.width
        let page = CGRect(x: label, y: label, width: displayWidth, height: DeadZoneSheet.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        let size = CGSize(width: page.maxX + label, height: page.maxY + label)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            UIImage(cgImage: printed).draw(in: page)
            UIColor.black.withAlphaComponent(0.4).setStroke()
            cg.stroke(page, width: 1)

            func onPage(_ rect: CGRect) -> CGRect {
                CGRect(x: page.minX + rect.minX * scale, y: page.minY + rect.minY * scale,
                       width: rect.width * scale, height: rect.height * scale)
            }
            // Each band: translucent red with diagonal hatching.
            for band in sheet.bands.map(onPage) {
                cg.saveGState()
                cg.clip(to: band)
                UIColor.systemRed.withAlphaComponent(0.28).setFill()
                cg.fill(band)
                UIColor.systemRed.withAlphaComponent(0.7).setStroke()
                cg.setLineWidth(1.5)
                var x = band.minX - band.height
                while x < band.maxX + band.height {
                    cg.move(to: CGPoint(x: x, y: band.maxY)); cg.addLine(to: CGPoint(x: x + band.height, y: band.minY))
                    x += 8
                }
                cg.strokePath()
                cg.restoreGState()
            }

            if sheet.kind == .strips {
                let midX = page.midX
                UIColor.systemBlue.setStroke()
                cg.setLineWidth(1.5)
                cg.setLineDash(phase: 0, lengths: [6, 4])
                cg.move(to: CGPoint(x: midX, y: page.minY)); cg.addLine(to: CGPoint(x: midX, y: page.maxY))
                cg.strokePath()
                cg.setLineDash(phase: 0, lengths: [])
            }

            let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                                                             .foregroundColor: UIColor.systemGray]
            for edge in PrintDeadZone.Edge.allCases {
                let text = edge.displayName.uppercased() as NSString
                let textSize = text.size(withAttributes: attributes)
                let hot = sheet.zone.activeEdges.contains(edge)
                var attrs = attributes
                if hot { attrs[.foregroundColor] = UIColor.systemRed }
                cg.saveGState()
                switch edge {
                case .top:
                    text.draw(at: CGPoint(x: page.midX - textSize.width / 2, y: (label - textSize.height) / 2), withAttributes: attrs)
                case .bottom:
                    text.draw(at: CGPoint(x: page.midX - textSize.width / 2, y: page.maxY + (label - textSize.height) / 2),
                              withAttributes: attrs)
                case .left:
                    cg.translateBy(x: label / 2, y: page.midY)
                    cg.rotate(by: -.pi / 2)
                    text.draw(at: CGPoint(x: -textSize.width / 2, y: -textSize.height / 2), withAttributes: attrs)
                case .right:
                    cg.translateBy(x: page.maxX + label / 2, y: page.midY)
                    cg.rotate(by: .pi / 2)
                    text.draw(at: CGPoint(x: -textSize.width / 2, y: -textSize.height / 2), withAttributes: attrs)
                }
                cg.restoreGState()
            }
        }
    }

    /// One line on what happens to this Layout's prints.
    static func explanation(_ sheet: DeadZoneSheet) -> String {
        var lines: [String] = []
        switch sheet.stripsTouched {
        case [0]: lines.append("The bands fall on the left strip only; the right strip prints as it is.")
        case [1]: lines.append("The bands fall on the right strip only; the left strip prints as it is.")
        case [0, 1]: lines.append("The bands reach both strips; each is fitted on its own, so the cut stays in the middle.")
        default: break
        }
        if sheet.zone.activeEdges.isEmpty {
            lines.append("No edge has a band: the print is sent as it is.")
        } else if !sheet.zone.isEnabled {
            lines.append("The workaround is off: whatever sits in the shaded bands is lost.")
        } else if sheet.needsNoScaling {
            lines.append("This Layout already keeps clear of the bands: it prints as it is, with the bands painted in its background.")
        } else {
            lines.append(sheet.zone.mode == .shrinkToFit
                         ? "The print is shrunk into the space between the bands and centred; the bands are painted in the Layout's background."
                         : "The print is moved away from the bands (centred between opposite ones); whatever passes the far edge is cropped.")
        }
        return lines.joined(separator: " ")
    }
}
