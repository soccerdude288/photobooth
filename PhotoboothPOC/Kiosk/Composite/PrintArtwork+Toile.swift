import UIKit

/// Toile's print artwork: full-perimeter copperplate botanical borders, circular monogram seals,
/// arched conservatory mullions, archival photo-corner mounts, pressed botanical sprigs, and the
/// staggered calligraphy signature lockup.
extension PrintArtwork {
    /// Draws Toile's paper-layer engravings and architectural stationers' marks (under the photos).
    static func drawToileGround(style: PrintStyle, canvas: CGRect, design: PrintDesign?, slots: [CGRect], in cg: CGContext) {
        let engraving = style.secondary
        let accent = style.accent
        let foldColour = style.palette.extras.dropFirst().first.map { LayoutColor.ui($0) } ?? accent.withAlphaComponent(0.25)

        switch design?.variant {
        case "invitation":
            // Full-perimeter engraved toile botanical border around the 1200×1800 portrait invitation.
            ToileArt.drawCutting(.borderPortrait, in: canvas, colour: engraving, alpha: 0.92, fill: true, in: cg)

        case "folio":
            // Open folded stationery card: crisp vertical fold line down the middle (x = 900).
            cg.saveGState()
            cg.setStrokeColor(foldColour.cgColor)
            cg.setLineWidth(3)
            cg.move(to: CGPoint(x: canvas.midX, y: 54))
            cg.addLine(to: CGPoint(x: canvas.midX, y: canvas.height - 54))
            cg.strokePath()
            cg.restoreGState()

            // Balanced botanical whisper in the bottom-left corner + quiet eye divider under the left plates.
            ToileArt.drawCutting(.cornerBR, in: CGRect(x: 54, y: 884, width: 276, height: 276),
                                 colour: engraving, alpha: 0.62, flipX: true, in: cg)
            ToileArt.drawEyeDivider(centre: CGPoint(x: 466, y: 1038), width: 220, height: 18,
                                    colour: accent.withAlphaComponent(0.65), lineWidth: 2, in: cg)

            // Right page: heirloom circular seal medallion hugged by our engraved half-wreath arc.
            let sealCentre = CGPoint(x: 1334, y: 548)
            let sealRadius: CGFloat = 302
            let wreathRect = CGRect(x: sealCentre.x - 398, y: sealCentre.y - 248, width: 696, height: 696)
            ToileArt.drawCutting(.wreathArc, in: wreathRect, colour: engraving, alpha: 0.9, in: cg)

            // Double hairline circular seal ring.
            cg.saveGState()
            cg.setStrokeColor(accent.cgColor)
            cg.setLineWidth(3.2)
            cg.strokeEllipse(in: CGRect(x: sealCentre.x - sealRadius, y: sealCentre.y - sealRadius,
                                        width: sealRadius * 2, height: sealRadius * 2))
            let innerR = sealRadius - 14
            cg.setStrokeColor(accent.withAlphaComponent(0.45).cgColor)
            cg.setLineWidth(1.6)
            cg.strokeEllipse(in: CGRect(x: sealCentre.x - innerR, y: sealCentre.y - innerR,
                                        width: innerR * 2, height: innerR * 2))
            cg.restoreGState()

        case "cathedral":
            // Portrait architectural keepsake: engraved botanicals blooming from all four corners,
            // framing the upper arch spandrels and flanking the lower signature footer.
            ToileArt.drawCutting(.cornerTL, in: CGRect(x: 10, y: 12, width: 410, height: 410),
                                 colour: engraving, alpha: 0.78, in: cg)
            ToileArt.drawCutting(.cornerTL, in: CGRect(x: canvas.width - 420, y: 12, width: 410, height: 410),
                                 colour: engraving, alpha: 0.78, flipX: true, in: cg)
            ToileArt.drawCutting(.cornerBR, in: CGRect(x: 16, y: canvas.height - 410, width: 390, height: 390),
                                 colour: engraving, alpha: 0.84, flipX: true, in: cg)
            ToileArt.drawCutting(.cornerBR, in: CGRect(x: canvas.width - 406, y: canvas.height - 410, width: 390, height: 390),
                                 colour: engraving, alpha: 0.84, in: cg)

        case "album":
            // Subtle botanical corner whispers in the top-left and bottom-right of the album spread,
            // plus a fine vertical stationery divider separating the 2×2 snapshots from the caption column.
            ToileArt.drawCutting(.cornerTL, in: CGRect(x: 24, y: 24, width: 290, height: 290),
                                 colour: engraving, alpha: 0.55, in: cg)
            ToileArt.drawCutting(.cornerBR, in: CGRect(x: canvas.width - 360, y: canvas.height - 340, width: 330, height: 330),
                                 colour: engraving, alpha: 0.82, in: cg)
            cg.saveGState()
            cg.setStrokeColor(accent.withAlphaComponent(0.35).cgColor)
            cg.setLineWidth(2)
            cg.move(to: CGPoint(x: 1330, y: 104))
            cg.addLine(to: CGPoint(x: 1330, y: canvas.height - 104))
            cg.strokePath()
            cg.restoreGState()

        case "window", "windowFull":
            // Two identical 2×6 halves: draw the exact same botanical spandrel sprigs & subtle footer
            // florals on each 600-wide half, keeping the x = 600 cut line completely clear.
            let full = design?.variant == "windowFull"
            let sprigInset: CGFloat = full ? 28 : 36
            let sprigY: CGFloat = full ? 26 : 38
            let sprigW: CGFloat = full ? 146 : 150
            let sprigH: CGFloat = full ? 218 : 225
            for half in 0..<2 {
                let ox = CGFloat(half) * 600
                // Delicate sprigs tucked into the arch spandrels above Pane 0.
                ToileArt.drawCutting(.sprig, in: CGRect(x: ox + sprigInset, y: sprigY, width: sprigW, height: sprigH),
                                     colour: engraving, alpha: 0.86, rotation: 0.52, in: cg)
                ToileArt.drawCutting(.sprig, in: CGRect(x: ox + 600 - sprigInset - sprigW, y: sprigY, width: sprigW, height: sprigH),
                                     colour: engraving, alpha: 0.86, rotation: -0.52, flipX: true, in: cg)
                // Soft botanical corners tucked cleanly at the foot below the date.
                ToileArt.drawCutting(.cornerBR, in: CGRect(x: ox + 430, y: 1626, width: 146, height: 146),
                                     colour: engraving, alpha: 0.48, in: cg)
                ToileArt.drawCutting(.cornerBR, in: CGRect(x: ox + 24, y: 1626, width: 146, height: 146),
                                     colour: engraving, alpha: 0.48, flipX: true, in: cg)
            }

        default:
            // Fallback when another template is recoloured into Toile: clean corner clusters.
            ToileArt.drawCutting(.cornerTL, in: CGRect(x: 20, y: 20, width: 340, height: 340),
                                 colour: engraving, alpha: 0.65, in: cg)
            ToileArt.drawCutting(.cornerBR, in: CGRect(x: canvas.width - 360, y: canvas.height - 360, width: 340, height: 340),
                                 colour: engraving, alpha: 0.65, in: cg)
        }
    }

    /// Draws Toile's panel border: concave-notched stationery hairline for cards/invitations, or
    /// one unified arched conservatory frame around the 3 panes of each 2×6 strip half.
    static func drawToileFrame(style: PrintStyle, rect: CGRect, design: PrintDesign?, in cg: CGContext) {
        let accent = style.accent
        cg.saveGState()
        defer { cg.restoreGState() }

        if design?.variant == "window" || design?.variant == "windowFull" {
            // One continuous arched conservatory frame enclosing all three window panes.
            let full = design?.variant == "windowFull"
            let window = full ? rect : CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 1274)
            cg.addPath(ToileArt.archedRect(window, rise: full ? 152 : 146, bottomCorner: 4))
            cg.setStrokeColor(accent.cgColor)
            cg.setLineWidth(3)
            cg.strokePath()
            return
        }

        let notchRadius: CGFloat = design?.variant == "invitation" ? 24 : 20
        cg.addPath(ToileArt.notchedRect(rect, radius: notchRadius))
        cg.setStrokeColor(accent.withAlphaComponent(0.82).cgColor)
        cg.setLineWidth(3)
        cg.strokePath()

        let inner = rect.insetBy(dx: 11, dy: 11)
        cg.addPath(ToileArt.notchedRect(inner, radius: max(notchRadius - 6, 8)))
        cg.setStrokeColor(style.secondary.withAlphaComponent(0.55).cgColor)
        cg.setLineWidth(1.5)
        cg.strokePath()
    }

    /// Draws Toile's photo trims: offset hairlines tracking each slot's exact mask silhouette (arch,
    /// notched, or rect), or vintage archival periwinkle photo-corner mounts for the Album spread.
    static func drawToilePhotoTrim(style: PrintStyle, frame: CGRect, slotStyle: SlotStyle,
                                   design: PrintDesign?, in cg: CGContext) {
        cg.saveGState()
        defer { cg.restoreGState() }

        if slotStyle.tilt != 0 {
            let deg = min(max(slotStyle.tilt, -SlotStyle.maxTilt), SlotStyle.maxTilt)
            cg.translateBy(x: frame.midX, y: frame.midY)
            cg.rotate(by: CGFloat(deg * .pi / 180))
            cg.translateBy(x: -frame.midX, y: -frame.midY)
        }

        if design?.variant == "album" {
            // Archival periwinkle triangular photo-corner mounts gripping each tilted keepsake!
            let corners = ToileArt.photoCorners(around: frame, leg: 44, outset: 4)
            cg.addPath(corners)
            cg.setFillColor(style.accent.withAlphaComponent(0.88).cgColor)
            cg.fillPath()
            // Subtle inner crease line across each corner mount for letterpress crispness.
            cg.addPath(ToileArt.slotPath(in: frame, mask: slotStyle.mask, cornerRadius: CGFloat(slotStyle.cornerRadius)))
            cg.setStrokeColor(style.accent.withAlphaComponent(0.28).cgColor)
            cg.setLineWidth(1.5)
            cg.strokePath()
            return
        }

        if design?.variant == "window" || design?.variant == "windowFull" {
            // Fine inner sash line right around each conservatory pane.
            let panePath = ToileArt.slotPath(in: frame, mask: slotStyle.mask, cornerRadius: CGFloat(slotStyle.cornerRadius))
            cg.addPath(panePath)
            cg.setStrokeColor(style.accent.withAlphaComponent(0.7).cgColor)
            cg.setLineWidth(2.5)
            cg.strokePath()
            return
        }

        // Default stationery plate trim: fine periwinkle hairline offset 10 px outside the mask.
        let outsetRect = frame.insetBy(dx: -10, dy: -10)
        let trimMask: SlotMask? = switch slotStyle.mask {
        case .arch(let rise): .arch(rise: rise + 6)
        case .notched(let radius): .notched(radius: radius + 4)
        default: slotStyle.mask
        }
        cg.addPath(ToileArt.slotPath(in: outsetRect, mask: trimMask, cornerRadius: CGFloat(slotStyle.cornerRadius)))
        cg.setStrokeColor(style.accent.withAlphaComponent(0.75).cgColor)
        cg.setLineWidth(2.5)
        cg.strokePath()
    }

    /// Intentional frame-breaking stationery elements drawn AFTER photos and frames:
    /// - Album: a slender pressed botanical sprig bridging the 2×2 centre intersection.
    /// - Cathedral: a raised ivory circular seal medallion anchoring the T-junction between shots.
    /// - Invitation: two tiny botanical leaf kisses softly overlapping the inner keyline corners.
    static func drawToileOverPhotos(style: PrintStyle, canvas: CGRect, slots: [CGRect],
                                    panels: [LayoutGeometry.PanelRects], design: PrintDesign?, in cg: CGContext) {
        let engraving = style.secondary
        let accent = style.accent
        let paperMat = style.palette.extras.dropFirst(2).first.map { LayoutColor.ui($0) } ?? style.ground

        switch design?.variant {
        case "album":
            // Pressed hellebore & eucalyptus sprig laid diagonally across the 4-photo cross centre.
            guard slots.count >= 4 else { return }
            let cx = (slots[0].maxX + slots[1].minX) / 2
            let cy = (slots[0].maxY + slots[2].minY) / 2 + 8
            let sprigRect = CGRect(x: cx - 122, y: cy - 183, width: 244, height: 366)
            // Tiny pale paper halo underneath the sprig so its fine etching reads over dark corners.
            ToileArt.drawCutting(.sprig, in: sprigRect.offsetBy(dx: 2, dy: 2), colour: paperMat, alpha: 0.65,
                                 rotation: -0.62, in: cg)
            ToileArt.drawCutting(.sprig, in: sprigRect, colour: accent, alpha: 0.94,
                                 rotation: -0.62, in: cg)

        case "cathedral":
            // Raised ivory circular seal medallion straddling the T-junction between hero & lower pair.
            guard slots.count >= 3 else { return }
            let cx = canvas.midX
            let cy = (slots[0].maxY + slots[1].minY) / 2
            let r: CGFloat = 78
            let disc = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
            cg.saveGState()
            cg.setFillColor(paperMat.cgColor)
            cg.fillEllipse(in: disc)
            cg.setStrokeColor(accent.cgColor)
            cg.setLineWidth(3)
            cg.strokeEllipse(in: disc.insetBy(dx: 5, dy: 5))
            cg.setStrokeColor(engraving.withAlphaComponent(0.6).cgColor)
            cg.setLineWidth(1.5)
            cg.strokeEllipse(in: disc.insetBy(dx: 13, dy: 13))
            // Delicate eye/bud motif centred inside the medallion.
            ToileArt.drawEyeDivider(centre: CGPoint(x: cx, y: cy), width: r * 1.15, height: 22,
                                    colour: accent, lineWidth: 2.2, in: cg)
            cg.restoreGState()

        default:
            break
        }
    }

    // MARK: Staggered calligraphy signature lockup

    /// Renders Toile's bespoke calligraphy signature + eye divider + tracked serif uppercase date,
    /// sized to fit cleanly inside `rect` with zero overflow.
    static func drawToileLockup(style: PrintStyle, caption: FooterCaption, in rect: CGRect,
                                alignment: LockupAlignment, maxNameSize: CGFloat, in cg: CGContext) {
        let parsed = ToileArt.parseSignature(caption.title)
        let inkColor = style.accent
        let dateColor = style.ink

        func scriptAttrs(_ size: CGFloat, textAlign: NSTextAlignment = .center) -> [NSAttributedString.Key: Any] {
            let p = NSMutableParagraphStyle()
            p.alignment = textAlign
            p.lineHeightMultiple = 0.88
            p.lineBreakMode = .byWordWrapping
            return [
                .font: style.signatureFont(size: size),
                .foregroundColor: inkColor,
                .paragraphStyle: p,
            ]
        }

        func liningDateFont(_ size: CGFloat) -> UIFont {
            let base = style.bodyFont(size: size)
            // Cormorant Garamond defaults to oldstyle numerals; switch to lining numerals so dates
            // ("06.20.2026" / "JUNE 20, 2026") align crisply on the baseline.
            let lining = base.fontDescriptor.addingAttributes([
                .featureSettings: [[
                    UIFontDescriptor.FeatureKey.type: kNumberCaseType,
                    UIFontDescriptor.FeatureKey.selector: kUpperCaseNumbersSelector,
                ]],
            ])
            return UIFont(descriptor: lining, size: size)
        }

        func dateAttr(_ text: String, size: CGFloat) -> NSAttributedString {
            NSAttributedString(string: text.uppercased(), attributes: [
                .font: liningDateFont(size),
                .foregroundColor: dateColor,
                .kern: size * 0.24,
            ])
        }

        struct Plan {
            var size: CGFloat
            var line1: NSAttributedString
            var line2: NSAttributedString?
            var line1Box: CGSize
            var line2Box: CGSize
            var coupleStagger: CGFloat
            var plusSize: CGFloat
            var nameBlockHeight: CGFloat
            var dividerHeight: CGFloat
            var gap: CGFloat
            var date: NSAttributedString
            var totalHeight: CGFloat
        }

        func makePlan(_ size: CGFloat) -> Plan {
            let textAlign: NSTextAlignment = alignment == .leading ? .left : .center
            var line1: NSAttributedString
            var line2: NSAttributedString? = nil
            var line1Box: CGSize = .zero
            var line2Box: CGSize = .zero
            var stagger: CGFloat = 0
            var plusSize: CGFloat = 0
            var nameHeight: CGFloat = 0

            switch parsed {
            case .couple(let first, let second):
                line1 = NSAttributedString(string: first, attributes: scriptAttrs(size, textAlign: .left))
                line2 = NSAttributedString(string: second, attributes: scriptAttrs(size, textAlign: .left))
                line1Box = line1.size()
                line2Box = line2!.size()
                plusSize = size * 0.34
                stagger = min(size * 0.24, max(0, (rect.width - max(line1Box.width, line2Box.width + plusSize * 1.4)) / 2))
                // Tight romantic vertical overlap.
                nameHeight = line1Box.height * 0.78 + line2Box.height
            case .theFamily(let article, let family):
                line1 = NSAttributedString(string: article, attributes: scriptAttrs(size * 0.68, textAlign: .left))
                line2 = NSAttributedString(string: family, attributes: scriptAttrs(size, textAlign: .left))
                line1Box = line1.size()
                line2Box = line2!.size()
                stagger = size * 0.18
                nameHeight = line1Box.height * 0.74 + line2Box.height
            case .single(let title):
                line1 = NSAttributedString(string: title, attributes: scriptAttrs(size, textAlign: textAlign))
                let measured = line1.boundingRect(with: CGSize(width: rect.width, height: .greatestFiniteMagnitude),
                                                  options: .usesLineFragmentOrigin, context: nil).size
                line1Box = CGSize(width: measured.width.rounded(.up), height: measured.height.rounded(.up))
                nameHeight = line1Box.height
            }

            var dateSize = min(max(size * 0.26, 22), 38)
            var dateStr = dateAttr(caption.date, size: dateSize)
            if dateStr.size().width > rect.width {
                dateStr = dateAttr(caption.shortDate, size: dateSize)
            }
            if dateStr.size().width > rect.width {
                dateSize = max(dateSize * rect.width / max(dateStr.size().width, 1), 14)
                dateStr = dateAttr(caption.shortDate, size: dateSize)
            }

            let dividerH = max(size * 0.16, 16)
            let gap = max(size * 0.12, 10)
            let total = nameHeight + gap + dividerH + gap + dateStr.size().height
            return Plan(size: size, line1: line1, line2: line2, line1Box: line1Box, line2Box: line2Box,
                        coupleStagger: stagger, plusSize: plusSize, nameBlockHeight: nameHeight,
                        dividerHeight: dividerH, gap: gap, date: dateStr, totalHeight: total)
        }

        func fits(_ plan: Plan) -> Bool {
            guard plan.totalHeight <= rect.height else { return false }
            switch parsed {
            case .couple:
                let w1 = plan.line1Box.width
                let w2 = plan.line2Box.width + plan.plusSize * 1.45
                return w1 <= rect.width * 0.96 && w2 <= rect.width * 0.96
            case .theFamily:
                return plan.line1Box.width <= rect.width * 0.96 && plan.line2Box.width <= rect.width * 0.96
            case .single(let title):
                return title.split(separator: " ").allSatisfy {
                    NSAttributedString(string: String($0), attributes: scriptAttrs(plan.size)).size().width <= rect.width
                }
            }
        }

        // Script faces have a smaller x-height than serifs, so start generously and shrink to fit.
        var size = maxNameSize * 1.28
        var chosen = makePlan(size)
        while !fits(chosen), size > 26 {
            size -= 3
            chosen = makePlan(size)
        }

        var y = rect.midY - chosen.totalHeight / 2
        switch parsed {
        case .couple:
            let x1 = alignment == .leading ? rect.minX : rect.midX - chosen.line1Box.width / 2 - chosen.coupleStagger
            chosen.line1.draw(at: CGPoint(x: max(rect.minX, x1), y: y))
            let y2 = y + chosen.line1Box.height * 0.78
            let row2W = chosen.plusSize * 1.4 + chosen.line2Box.width
            let row2X = alignment == .leading ? rect.minX : rect.midX - row2W / 2 + chosen.coupleStagger
            let clampedRow2X = min(max(rect.minX, row2X), rect.maxX - row2W)
            // Hand-drawn `+` nestled beside the second name.
            let plusCentre = CGPoint(x: clampedRow2X + chosen.plusSize * 0.5, y: y2 + chosen.line2Box.height * 0.42)
            cg.saveGState()
            cg.addPath(ToileArt.drawnPlus(centre: plusCentre, size: chosen.plusSize))
            cg.setStrokeColor(inkColor.cgColor)
            cg.setLineWidth(max(chosen.size * 0.04, 2.5))
            cg.setLineCap(.round)
            cg.strokePath()
            cg.restoreGState()
            chosen.line2?.draw(at: CGPoint(x: clampedRow2X + chosen.plusSize * 1.35, y: y2))

        case .theFamily:
            let x1 = alignment == .leading ? rect.minX + chosen.coupleStagger : rect.midX - chosen.line1Box.width / 2 + chosen.coupleStagger
            chosen.line1.draw(at: CGPoint(x: max(rect.minX, x1), y: y))
            let y2 = y + chosen.line1Box.height * 0.74
            let x2 = alignment == .leading ? rect.minX : rect.midX - chosen.line2Box.width / 2
            chosen.line2?.draw(at: CGPoint(x: max(rect.minX, x2), y: y2))

        case .single:
            let nameRect = CGRect(x: rect.minX, y: y, width: rect.width, height: chosen.nameBlockHeight)
            chosen.line1.draw(with: nameRect, options: .usesLineFragmentOrigin, context: nil)
        }

        y += chosen.nameBlockHeight + chosen.gap
        let dividerWidth = min(rect.width * 0.82, max(chosen.size * 3.0, 180))
        let dividerCentreX = alignment == .leading ? rect.minX + dividerWidth / 2 : rect.midX
        ToileArt.drawEyeDivider(centre: CGPoint(x: dividerCentreX, y: y + chosen.dividerHeight / 2),
                                width: dividerWidth, height: chosen.dividerHeight,
                                colour: style.accent, lineWidth: 2.2, in: cg)

        y += chosen.dividerHeight + chosen.gap
        let dateSize = chosen.date.size()
        let dateX = alignment == .leading ? rect.minX : rect.midX - dateSize.width / 2
        chosen.date.draw(at: CGPoint(x: dateX, y: y))
    }
}
