import UIKit

/// Draws the designed part of a print template: ground texture, borders, photo trims, the
/// name and date lockup, and the host logo. `scale` is the render scale, needed because CoreGraphics
/// shadows are measured in device pixels, not canvas units.
enum PrintArtwork {
    // MARK: Ground

    /// Texture over the flat ground colour. Photos, lockups and logos draw over it, so
    /// `avoid` keeps confetti and sparkles out from under them.
    static func drawGround(style: PrintStyle, canvas: CGRect, avoid: [CGRect],
                           design: PrintDesign? = nil, slots: [CGRect] = [], in cg: CGContext) {
        switch style.motif {
        case .neonFrame:
            glow(style.accent, alpha: 0.30, at: CGPoint(x: canvas.minX + canvas.width * 0.12, y: canvas.minY + canvas.height * 0.05),
                 radius: canvas.width * 0.55, in: cg)
            glow(style.secondary, alpha: 0.24, at: CGPoint(x: canvas.maxX - canvas.width * 0.08, y: canvas.maxY - canvas.height * 0.05),
                 radius: canvas.width * 0.5, in: cg)
        case .artDeco:
            glow(UIColor(red: 0.42, green: 0.36, blue: 0.27, alpha: 1), alpha: 0.55, at: CGPoint(x: canvas.midX, y: canvas.midY),
                 radius: canvas.width * 0.7, in: cg)
        case .hairline:
            glow(UIColor.white, alpha: 0.55, at: CGPoint(x: canvas.midX, y: canvas.midY), radius: canvas.width * 0.6, in: cg)
        case .confetti:
            confetti(style: style, canvas: canvas, avoid: avoid, in: cg)
        case .paperRule, .cropMarks, .oliveSprig, .snapSpot:
            // Flat paper: a glow or grain would read as a stain on dye-sub.
            break
        case .hauntedNight:
            hauntedNight(style: style, canvas: canvas, avoid: avoid, in: cg)
        case .fallenLeaves:
            fallenLeaves(style: style, canvas: canvas, avoid: avoid, in: cg)
        case .wildflowerLace:
            wildflowerLace(style: style, canvas: canvas, avoid: avoid, in: cg)
        case .toile:
            drawToileGround(style: style, canvas: canvas, design: design, slots: slots, in: cg)
        }
    }

    // MARK: Vintage Harvest Tea

    /// Wildflowers and sprigs of leaves growing wherever the template leaves room, clear of the photos,
    /// lockup and logo, inside a scalloped gold lace edge. No glow or grain: on light dye-sub paper
    /// either reads as a stain.
    private static func wildflowerLace(style: PrintStyle, canvas: CGRect, avoid: [CGRect], in cg: CGContext) {
        let extras = style.palette.extras.map { LayoutColor.ui($0) }
        let flowers = extras.count >= 4 ? Array(extras.prefix(4)) : [style.accent, style.secondary]
        let sage = extras.count >= 5 ? extras[4] : style.secondary
        let gold = extras.count >= 6 ? extras[5] : style.accent
        let padded = avoid.map { $0.insetBy(dx: -26, dy: -26) }
        // Blossoms may run under the lace edge, as a garland would; only Shots and text keep the 40 px margin.
        let field = canvas.insetBy(dx: 18, dy: 18)
        func box(_ item: SeasonalScatter.Item, _ scale: CGFloat) -> CGRect {
            CGRect(x: item.centre.x - item.size * scale / 2, y: item.centre.y - item.size * scale / 2, width: item.size * scale, height: item.size * scale)
        }
        // Big blossoms first, then sprigs of leaves, then small blossoms filling the gaps between them.
        let big = SeasonalScatter.place(count: 14, in: field, avoid: padded, sizes: 90...132, rotation: -.pi...(.pi),
                                        variants: flowers.count, spacing: 1.0, seed: 0x7EA)
        let leaves = SeasonalScatter.place(count: 22, in: field, avoid: padded + big.map { box($0, 0.9) }, sizes: 70...116,
                                           rotation: -.pi...(.pi), spacing: 0.9, seed: 0xB105)
        let small = SeasonalScatter.place(count: 20, in: field, avoid: padded + big.map { box($0, 0.9) } + leaves.map { box($0, 0.8) },
                                          sizes: 40...66, rotation: -.pi...(.pi), variants: flowers.count, spacing: 1.0, seed: 0x5A6E)
        for item in leaves { drawLeafSprig(at: item.centre, size: item.size, angle: item.rotation, colour: sage, veins: style.ground, in: cg) }
        for item in big + small {
            let index = item.variant % flowers.count
            let middle = flowers[(index + 2) % flowers.count]
            drawBlossom(at: item.centre, size: item.size, angle: item.rotation, colour: flowers[index], middle: middle, outline: style.ink, in: cg)
        }
        // The lace edge, over everything: a fine scalloped gold line round the paper.
        cg.saveGState()
        cg.addPath(TeaArt.scallopedBorder(canvas.insetBy(dx: 24, dy: 24), depth: 8, scallop: 36))
        cg.setStrokeColor(gold.cgColor)
        cg.setLineWidth(3.5)
        cg.setLineJoin(.round)
        cg.strokePath()
        cg.restoreGState()
    }

    private static func drawBlossom(at centre: CGPoint, size: CGFloat, angle: CGFloat, colour: UIColor, middle: UIColor, outline: UIColor,
                                    in cg: CGContext) {
        let flower = TeaArt.blossom(size: size)
        cg.saveGState()
        cg.translateBy(x: centre.x, y: centre.y)
        cg.rotate(by: angle)
        cg.setLineJoin(.round)
        cg.addPath(flower.petals)
        cg.setFillColor(colour.cgColor)
        cg.fillPath()
        // A hairline round each petal keeps pale blush from dissolving into the paper.
        cg.addPath(flower.petals)
        cg.setStrokeColor(outline.withAlphaComponent(0.22).cgColor)
        cg.setLineWidth(max(size / 90, 1))
        cg.strokePath()
        cg.addPath(flower.veins)
        cg.setStrokeColor(outline.withAlphaComponent(0.3).cgColor)
        cg.setLineWidth(max(size / 80, 1))
        cg.setLineCap(.round)
        cg.strokePath()
        cg.addPath(flower.centre)
        cg.setFillColor(middle.cgColor)
        cg.fillPath()
        cg.restoreGState()
    }

    /// Three slim leaves fanned from one point.
    private static func drawLeafSprig(at centre: CGPoint, size: CGFloat, angle: CGFloat, colour: UIColor, veins: UIColor, in cg: CGContext) {
        cg.saveGState()
        cg.translateBy(x: centre.x, y: centre.y)
        cg.rotate(by: angle)
        cg.translateBy(x: 0, y: size * 0.3)
        for turn in [-0.6, 0, 0.6] as [CGFloat] {
            cg.saveGState()
            cg.rotate(by: turn)
            cg.addPath(TeaArt.slimLeaf(length: size * 0.6, width: size * 0.11))
            cg.setFillColor(colour.cgColor)
            cg.fillPath()
            cg.move(to: .zero)
            cg.addLine(to: CGPoint(x: 0, y: -size * 0.5))
            cg.setStrokeColor(veins.withAlphaComponent(0.45).cgColor)
            cg.setLineWidth(max(size / 90, 1))
            cg.strokePath()
            cg.restoreGState()
        }
        cg.restoreGState()
    }

    // MARK: Fall

    /// Turning leaves fallen on kraft paper wherever the template leaves room, clear of the photos,
    /// lockup and logo. No glow or grain: on light dye-sub paper either reads as a stain.
    private static func fallenLeaves(style: PrintStyle, canvas: CGRect, avoid: [CGRect], in cg: CGContext) {
        let colours = style.palette.extras.isEmpty ? [style.accent, style.secondary] : style.palette.extras.map { LayoutColor.ui($0) }
        let padded = avoid.map { $0.insetBy(dx: -26, dy: -26) }
        // Leaves may run off the paper's edge, as real ones would; only Shots and text keep the 40 px margin.
        let field = canvas.insetBy(dx: 16, dy: 16)
        // Big ones first, then smaller ones filling the gaps between them.
        let big = SeasonalScatter.place(count: 16, in: field, avoid: padded, sizes: 96...150, rotation: -.pi...(.pi),
                                        variants: LeafArt.Kind.allCases.count * colours.count, spacing: 0.9, seed: 0xFA11)
        let bigBoxes = big.map { CGRect(x: $0.centre.x - $0.size * 0.42, y: $0.centre.y - $0.size * 0.42, width: $0.size * 0.84, height: $0.size * 0.84) }
        let small = SeasonalScatter.place(count: 26, in: field, avoid: padded + bigBoxes, sizes: 44...84, rotation: -.pi...(.pi),
                                          variants: LeafArt.Kind.allCases.count * colours.count, spacing: 0.95, seed: 0x1EAF)
        for item in big + small {
            let kind = LeafArt.Kind.allCases[item.variant % LeafArt.Kind.allCases.count]
            let colour = colours[(item.variant / LeafArt.Kind.allCases.count) % colours.count]
            drawLeaf(kind, at: item.centre, size: item.size, angle: item.rotation, colour: colour, veins: style.ground, in: cg)
        }
    }

    private static func drawLeaf(_ kind: LeafArt.Kind, at centre: CGPoint, size: CGFloat, angle: CGFloat, colour: UIColor,
                                 veins: UIColor, in cg: CGContext) {
        let leaf = LeafArt.leaf(kind, size: size)
        cg.saveGState()
        cg.translateBy(x: centre.x, y: centre.y)
        cg.rotate(by: angle)
        cg.setLineCap(.round)
        cg.addPath(leaf.stem)
        cg.setStrokeColor(colour.cgColor)
        cg.setLineWidth(max(size / 26, 1.5))
        cg.strokePath()
        cg.addPath(leaf.outline)
        cg.setFillColor(colour.cgColor)
        cg.fillPath()
        cg.addPath(leaf.veins)
        cg.setStrokeColor(veins.withAlphaComponent(0.5).cgColor)
        cg.setLineWidth(max(size / 50, 1.2))
        cg.strokePath()
        cg.restoreGState()
    }

    // MARK: Halloween

    /// A violet sky fading into the plum ground, stars, and (where the template leaves room) a harvest
    /// moon with bats leaving it. Everything keeps out of `avoid`; the photos and lockup sit on top.
    private static func hauntedNight(style: PrintStyle, canvas: CGRect, avoid: [CGRect], in cg: CGContext) {
        let sky = UIColor(red: 0.27, green: 0.17, blue: 0.38, alpha: 1)
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                     colors: [sky.cgColor, sky.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1]) {
            cg.drawLinearGradient(gradient, start: CGPoint(x: canvas.midX, y: canvas.minY),
                                  end: CGPoint(x: canvas.midX, y: canvas.minY + canvas.height * 0.62), options: [])
        }
        glow(UIColor(red: 0.48, green: 0.29, blue: 0.82, alpha: 1), alpha: 0.30,
             at: CGPoint(x: canvas.maxX - canvas.width * 0.1, y: canvas.maxY), radius: canvas.width * 0.5, in: cg)

        let padded = avoid.map { $0.insetBy(dx: -30, dy: -30) }
        let field = canvas.insetBy(dx: 80, dy: 80)
        // Stars: tiny and sparse, so dye-sub doesn't turn them into noise.
        for star in SeasonalScatter.place(count: 70, in: field, avoid: padded, sizes: 4...9, spacing: 4, seed: 0xB47) {
            style.ink.withAlphaComponent(0.35 + star.jitter * 0.4).setFill()
            let r = star.size / 2
            UIBezierPath(ovalIn: CGRect(x: star.centre.x - r, y: star.centre.y - r, width: r * 2, height: r * 2)).fill()
        }

        let moonColor = style.palette.extras.first.map { LayoutColor.ui($0) } ?? style.ink
        let bats = UIColor(red: 0.08, green: 0.05, blue: 0.11, alpha: 1)
        if let moon = SeasonalScatter.clearCircle(in: field, avoid: padded, radii: 70...135,
                                                  preferred: [CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1), CGPoint(x: 0, y: 0)]) {
            let c = moon.centre, r = moon.radius
            glow(moonColor, alpha: 0.38, at: c, radius: r * 2.4, in: cg)
            // Lit from the top left, darker to the rim, so it reads as a sphere rather than a disc.
            cg.saveGState()
            cg.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            cg.clip()
            let lit = UIColor(red: 1, green: 0.96, blue: 0.84, alpha: 1), rim = UIColor(red: 0.88, green: 0.72, blue: 0.45, alpha: 1)
            if let shading = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [lit.cgColor, moonColor.cgColor, rim.cgColor] as CFArray,
                                        locations: [0, 0.5, 1]) {
                let light = CGPoint(x: c.x - r * 0.3, y: c.y - r * 0.3)
                cg.drawRadialGradient(shading, startCenter: light, startRadius: 0, endCenter: light, endRadius: r * 1.6, options: [.drawsAfterEndLocation])
            }
            cg.restoreGState()
            cg.saveGState()
            cg.translateBy(x: c.x, y: c.y)
            cg.addPath(NightArt.craters(radius: r))
            cg.setFillColor(UIColor(red: 0.62, green: 0.48, blue: 0.30, alpha: 0.22).cgColor)
            cg.fillPath()
            cg.restoreGState()
            // One bat crosses the moon as a silhouette; the rest scatter round it, clear of the photos.
            drawBat(at: CGPoint(x: c.x - r * 0.15, y: c.y + r * 0.1), span: r * 0.95, lift: 0.4, angle: -0.12, color: bats, in: cg)
            let near = CGRect(x: c.x - r * 2.8, y: c.y - r * 2.2, width: r * 5.6, height: r * 4.4).intersection(field)
            let disc = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2).insetBy(dx: -12, dy: -12)
            for bat in SeasonalScatter.place(count: 5, in: near, avoid: padded + [disc], sizes: 34...76, rotation: -0.3...0.2,
                                             spacing: 1.6, seed: 0xBA75) {
                drawBat(at: bat.centre, span: bat.size, lift: bat.jitter * 2 - 1, angle: bat.rotation, color: style.ink.withAlphaComponent(0.85), in: cg)
            }
        } else {
            for bat in SeasonalScatter.place(count: 4, in: field, avoid: padded, sizes: 30...56, rotation: -0.3...0.2,
                                             spacing: 2, seed: 0xBA75) {
                drawBat(at: bat.centre, span: bat.size, lift: bat.jitter * 2 - 1, angle: bat.rotation, color: style.ink.withAlphaComponent(0.8), in: cg)
            }
        }
    }

    private static func drawBat(at centre: CGPoint, span: CGFloat, lift: CGFloat, angle: CGFloat, color: UIColor, in cg: CGContext) {
        cg.saveGState()
        cg.translateBy(x: centre.x, y: centre.y)
        cg.rotate(by: angle)
        cg.addPath(NightArt.bat(span: span, lift: lift))
        cg.setFillColor(color.cgColor)
        cg.fillPath()
        cg.restoreGState()
    }

    /// A double rule in pumpkin with cobwebs strung across the frame's top corners, over the
    /// photo's corner where it reaches, as a web would be. The templates keep their logo and
    /// lockup low, so the webs never cross the name.
    private static func hauntedFrame(style: PrintStyle, rect: CGRect, in cg: CGContext) {
        style.accent.setStroke()
        let outer = UIBezierPath(roundedRect: rect, cornerRadius: 18)
        outer.lineWidth = 3
        outer.stroke()
        let inner = UIBezierPath(roundedRect: rect.insetBy(dx: 11, dy: 11), cornerRadius: 10)
        inner.lineWidth = 1.2
        style.accent.withAlphaComponent(0.55).setStroke()
        inner.stroke()
        let radius = min(rect.width, rect.height) * 0.17
        cg.saveGState()
        cg.setStrokeColor(style.ink.withAlphaComponent(0.55).cgColor)
        cg.setLineWidth(2)
        cg.setLineCap(.round)
        cg.addPath(NightArt.cobweb(corner: CGPoint(x: rect.minX + 6, y: rect.minY + 6), radius: radius, from: 0, to: .pi / 2,
                                   threads: 6, rings: 4))
        cg.addPath(NightArt.cobweb(corner: CGPoint(x: rect.maxX - 6, y: rect.minY + 6), radius: radius * 0.62, from: .pi / 2, to: .pi,
                                   threads: 5, rings: 3))
        cg.strokePath()
        cg.restoreGState()
    }

    private static func glow(_ color: UIColor, alpha: CGFloat, at centre: CGPoint, radius: CGFloat, in cg: CGContext) {
        let colors = [color.withAlphaComponent(alpha).cgColor, color.withAlphaComponent(0).cgColor] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
        cg.saveGState()
        cg.drawRadialGradient(gradient, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: radius, options: [])
        cg.restoreGState()
    }

    private static func sparkle(at c: CGPoint, radius r: CGFloat, color: UIColor, in cg: CGContext) {
        let path = UIBezierPath()
        let waist = r * 0.18
        path.move(to: CGPoint(x: c.x, y: c.y - r))
        path.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), controlPoint: CGPoint(x: c.x + waist, y: c.y - waist))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), controlPoint: CGPoint(x: c.x + waist, y: c.y + waist))
        path.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), controlPoint: CGPoint(x: c.x - waist, y: c.y + waist))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), controlPoint: CGPoint(x: c.x - waist, y: c.y - waist))
        cg.saveGState()
        cg.setShadow(offset: .zero, blur: r * 0.9, color: color.withAlphaComponent(0.9).cgColor)
        color.setFill()
        path.fill()
        cg.restoreGState()
    }

    private static func confetti(style: PrintStyle, canvas: CGRect, avoid: [CGRect], in cg: CGContext) {
        let colors = ([style.palette.accent, style.palette.secondary] + style.palette.extras).map { LayoutColor.ui($0) }
        var seed: UInt64 = 0x9E37_79B9 &+ UInt64(canvas.width)
        func next() -> CGFloat {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return CGFloat((seed >> 33) & 0xFFFF) / 65535
        }
        let padded = avoid.map { $0.insetBy(dx: -26, dy: -26) }
        var placed = 0, attempts = 0
        while placed < 70, attempts < 900 {
            attempts += 1
            let size = 16 + next() * 22
            let centre = CGPoint(x: canvas.minX + 90 + next() * (canvas.width - 180), y: canvas.minY + 90 + next() * (canvas.height - 180))
            let box = CGRect(x: centre.x - size, y: centre.y - size, width: size * 2, height: size * 2)
            guard !padded.contains(where: { $0.intersects(box) }) else { continue }
            let color = colors[Int(next() * CGFloat(colors.count)) % colors.count]
            cg.saveGState()
            cg.translateBy(x: centre.x, y: centre.y)
            cg.rotate(by: next() * .pi * 2)
            color.setFill()
            color.setStroke()
            switch Int(next() * 4) % 4 {
            case 0:
                UIBezierPath(ovalIn: CGRect(x: -size / 2, y: -size / 2, width: size, height: size)).fill()
            case 1:
                UIBezierPath(roundedRect: CGRect(x: -size * 0.5, y: -size * 0.2, width: size, height: size * 0.4),
                             cornerRadius: size * 0.2).fill()
            case 2:
                let triangle = UIBezierPath()
                triangle.move(to: CGPoint(x: 0, y: -size * 0.55))
                triangle.addLine(to: CGPoint(x: size * 0.5, y: size * 0.4))
                triangle.addLine(to: CGPoint(x: -size * 0.5, y: size * 0.4))
                triangle.close()
                triangle.lineJoinStyle = .round
                triangle.lineWidth = 4
                triangle.fill()
                triangle.stroke()
            default:
                let squiggle = UIBezierPath()
                squiggle.move(to: CGPoint(x: -size * 0.7, y: 0))
                squiggle.addCurve(to: CGPoint(x: 0, y: 0), controlPoint1: CGPoint(x: -size * 0.5, y: -size * 0.5),
                                  controlPoint2: CGPoint(x: -size * 0.2, y: -size * 0.5))
                squiggle.addCurve(to: CGPoint(x: size * 0.7, y: 0), controlPoint1: CGPoint(x: size * 0.2, y: size * 0.5),
                                  controlPoint2: CGPoint(x: size * 0.5, y: size * 0.5))
                squiggle.lineWidth = 7
                squiggle.lineCapStyle = .round
                squiggle.stroke()
            }
            cg.restoreGState()
            placed += 1
        }
    }

    // MARK: Borders and trims

    static func drawFrame(style: PrintStyle, rect: CGRect, design: PrintDesign? = nil, scale: CGFloat, in cg: CGContext) {
        cg.saveGState()
        defer { cg.restoreGState() }
        switch style.motif {
        case .neonFrame:
            let outer = UIBezierPath(roundedRect: rect, cornerRadius: 40)
            glowStroke(outer, color: style.accent, width: 6, blur: 26, scale: scale, in: cg)
            let inner = UIBezierPath(roundedRect: rect.insetBy(dx: 18, dy: 18), cornerRadius: 26)
            glowStroke(inner, color: style.secondary, width: 2.5, blur: 12, scale: scale, in: cg)
        case .artDeco:
            let gold = style.accent
            gold.setStroke()
            let outer = chamfered(rect, 46)
            outer.lineWidth = 3.5
            outer.stroke()
            let inner = chamfered(rect.insetBy(dx: 14, dy: 14), 32)
            inner.lineWidth = 1.5
            inner.stroke()
            for y in [rect.minY, rect.maxY] {
                diamond(at: CGPoint(x: rect.midX, y: y), radius: 15, fill: style.ground, stroke: gold, in: cg)
            }
        case .hairline:
            let ink = style.accent
            ink.setStroke()
            let outer = UIBezierPath(rect: rect)
            outer.lineWidth = 2.5
            outer.stroke()
            let inner = UIBezierPath(rect: rect.insetBy(dx: 12, dy: 12))
            inner.lineWidth = 1
            ink.withAlphaComponent(0.6).setStroke()
            inner.stroke()
            for y in [rect.minY, rect.maxY] {
                diamond(at: CGPoint(x: rect.midX, y: y), radius: 13, fill: style.ground, stroke: ink, in: cg)
            }
        case .confetti:
            let colors = [style.accent, style.secondary] + style.palette.extras.map { LayoutColor.ui($0) }
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 46)
            path.lineWidth = 14
            path.lineCapStyle = .round
            let dash: CGFloat = 38
            let period = dash * CGFloat(colors.count)
            for (index, color) in colors.enumerated() {
                color.setStroke()
                cg.setLineDash(phase: -dash * CGFloat(index), lengths: [dash, period - dash])
                path.stroke()
            }
        case .paperRule, .cropMarks, .oliveSprig, .snapSpot:
            // No border: the paper's edge is the frame.
            break
        case .hauntedNight:
            hauntedFrame(style: style, rect: rect, in: cg)
        case .fallenLeaves, .wildflowerLace:
            // No border: the leaves (or flowers and lace edge) on the paper are the frame.
            break
        case .toile:
            drawToileFrame(style: style, rect: rect, design: design, in: cg)
        }
    }

    /// Trim around one photo's frame, drawn after the photo.
    static func drawPhotoTrim(style: PrintStyle, frame: CGRect, slotStyle: SlotStyle = SlotStyle(),
                              design: PrintDesign? = nil, scale: CGFloat, in cg: CGContext) {
        cg.saveGState()
        defer { cg.restoreGState() }
        switch style.motif {
        case .neonFrame:
            glowStroke(UIBezierPath(roundedRect: frame, cornerRadius: 22), color: style.secondary, width: 4, blur: 16, scale: scale, in: cg)
        case .artDeco:
            style.accent.setStroke()
            let near = UIBezierPath(rect: frame.insetBy(dx: -9, dy: -9))
            near.lineWidth = 3
            near.stroke()
            let far = UIBezierPath(rect: frame.insetBy(dx: -17, dy: -17))
            far.lineWidth = 1.2
            far.stroke()
        case .hairline:
            style.accent.setStroke()
            let rule = UIBezierPath(rect: frame.insetBy(dx: -14, dy: -14))
            rule.lineWidth = 1.5
            rule.stroke()
        case .cropMarks:
            cropMarks(around: frame, color: style.ink, in: cg)
        case .hauntedNight:
            style.accent.withAlphaComponent(0.85).setStroke()
            let rule = UIBezierPath(roundedRect: frame.insetBy(dx: -11, dy: -11), cornerRadius: 6)
            rule.lineWidth = 2.5
            rule.stroke()
        case .snapSpot:
            // Crisp 1.5 px hairline around each rounded photo frame, zero drop shadow.
            style.ink.withAlphaComponent(0.12).setStroke()
            let rule = UIBezierPath(roundedRect: frame, cornerRadius: slotStyle.cornerRadius)
            rule.lineWidth = 1.5
            rule.stroke()
        case .confetti, .paperRule, .oliveSprig, .fallenLeaves, .wildflowerLace:
            // Fall's and Vintage Harvest Tea's snapshot mats are the templates' own slot borders.
            break
        case .toile:
            drawToilePhotoTrim(style: style, frame: frame, slotStyle: slotStyle, design: design, in: cg)
        }
    }

    /// Optional foreground artwork drawn after all photos and frames (used by Toile for pressed
    /// sprigs, T-junction medallions and frame-kissing botanicals).
    static func drawOverPhotos(style: PrintStyle, canvas: CGRect, slots: [CGRect],
                               panels: [LayoutGeometry.PanelRects], design: PrintDesign?, scale: CGFloat, in cg: CGContext) {
        if style.motif == .toile {
            drawToileOverPhotos(style: style, canvas: canvas, slots: slots, panels: panels, design: design, in: cg)
        }
    }

    /// A printer's crop marks: two short ticks off each corner, kept within 17 px of the photo.
    private static func cropMarks(around frame: CGRect, color: UIColor, in cg: CGContext) {
        let gap: CGFloat = 5, length: CGFloat = 12
        let marks = UIBezierPath()
        for x in [frame.minX, frame.maxX] {
            for y in [frame.minY, frame.maxY] {
                let dx: CGFloat = x == frame.minX ? -1 : 1, dy: CGFloat = y == frame.minY ? -1 : 1
                marks.move(to: CGPoint(x: x + dx * gap, y: y))
                marks.addLine(to: CGPoint(x: x + dx * (gap + length), y: y))
                marks.move(to: CGPoint(x: x, y: y + dy * gap))
                marks.addLine(to: CGPoint(x: x, y: y + dy * (gap + length)))
            }
        }
        marks.lineWidth = 1.5
        color.setStroke()
        marks.stroke()
    }

    private static func glowStroke(_ path: UIBezierPath, color: UIColor, width: CGFloat, blur: CGFloat, scale: CGFloat, in cg: CGContext) {
        cg.saveGState()
        cg.setShadow(offset: .zero, blur: blur * scale, color: color.withAlphaComponent(0.95).cgColor)
        color.setStroke()
        path.lineWidth = width
        path.stroke()
        path.stroke()
        cg.restoreGState()
        // A bright core over the glow.
        UIColor.white.withAlphaComponent(0.55).setStroke()
        path.lineWidth = max(width * 0.3, 1)
        path.stroke()
    }

    private static func chamfered(_ r: CGRect, _ c: CGFloat) -> UIBezierPath {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: r.minX + c, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - c, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY + c))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
        path.addLine(to: CGPoint(x: r.maxX - c, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX + c, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX, y: r.maxY - c))
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
        path.close()
        return path
    }

    private static func diamond(at c: CGPoint, radius r: CGFloat, fill: UIColor, stroke: UIColor, in cg: CGContext) {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: c.x, y: c.y - r))
        path.addLine(to: CGPoint(x: c.x + r, y: c.y))
        path.addLine(to: CGPoint(x: c.x, y: c.y + r))
        path.addLine(to: CGPoint(x: c.x - r, y: c.y))
        path.close()
        fill.setFill()
        path.fill()
        stroke.setStroke()
        path.lineWidth = 2
        path.stroke()
    }

    // MARK: Logo

    static func drawLogo(_ image: UIImage, in rect: CGRect, alignment: LockupAlignment) {
        guard image.size.width > 0, image.size.height > 0, rect.width > 0, rect.height > 0 else { return }
        let fit = min(rect.width / image.size.width, rect.height / image.size.height)
        let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
        let x = alignment == .centre ? rect.midX - size.width / 2 : rect.minX
        image.draw(in: CGRect(x: x, y: rect.midY - size.height / 2, width: size.width, height: size.height))
    }

    // MARK: Lockup

    /// The Event name and date as one designed unit, shrunk (and the name wrapped) to fit `rect`.
    static func drawLockup(style: PrintStyle, caption: FooterCaption, in rect: CGRect, alignment: LockupAlignment,
                           maxNameSize: CGFloat, scale: CGFloat, in cg: CGContext) {
        guard rect.width > 0, rect.height > 0, !caption.title.isEmpty else { return }
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.clip(to: rect)
        if style.motif == .toile {
            drawToileLockup(style: style, caption: caption, in: rect, alignment: alignment, maxNameSize: maxNameSize, in: cg)
        } else if alignment == .spread {
            drawSpread(style: style, caption: caption, in: rect, maxNameSize: maxNameSize, scale: scale, in: cg)
        } else {
            drawStacked(style: style, caption: caption, in: rect, alignment: alignment, maxNameSize: maxNameSize,
                        scale: scale, in: cg)
        }
    }

    private struct Typography {
        let style: PrintStyle

        var upper: Bool { style.motif == .neonFrame || style.motif == .artDeco }
        /// The refined Looks keep the name as typed and set the date in small tracked capitals.
        var dateUpper: Bool { upper || style.motif.isQuiet || style.motif == .hauntedNight || style.motif == .fallenLeaves
            || style.motif == .wildflowerLace || style.motif == .toile }
        var nameTracking: CGFloat {
            switch style.motif {
            case .snapSpot: return -0.02
            case .artDeco: return 0.14
            case .neonFrame: return 0.03
            case .cropMarks: return -0.015
            default: return 0
            }
        }
        var dateTracking: CGFloat { style.motif == .snapSpot ? 0.12 : style.motif == .confetti ? 0.02 : 0.2 }
        var nameColor: UIColor { [.confetti, .hauntedNight, .fallenLeaves, .wildflowerLace].contains(style.motif) ? style.accent : style.ink }
        var dateColor: UIColor {
            switch style.motif {
            case .snapSpot: return style.soft
            case .neonFrame: return style.secondary
            case .artDeco: return style.accent
            case .hairline: return style.soft
            case .confetti: return .white
            case .paperRule, .cropMarks, .oliveSprig: return style.soft
            case .hauntedNight, .fallenLeaves, .wildflowerLace: return style.secondary
            case .toile: return style.ink
            }
        }
        var hasPill: Bool { style.motif == .confetti }

        func name(_ title: String, size: CGFloat, alignment: NSTextAlignment, scale: CGFloat) -> NSAttributedString {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = alignment
            paragraph.lineHeightMultiple = 0.92
            paragraph.lineBreakMode = .byWordWrapping
            var attributes: [NSAttributedString.Key: Any] = [
                .font: style.displayFont(size: size), .foregroundColor: nameColor,
                .kern: size * nameTracking, .paragraphStyle: paragraph,
            ]
            if style.motif == .neonFrame {
                let shadow = NSShadow()
                shadow.shadowColor = style.accent.withAlphaComponent(0.85)
                shadow.shadowBlurRadius = size * 0.22 * scale
                attributes[.shadow] = shadow
            } else if style.motif == .confetti {
                let shadow = NSShadow()
                shadow.shadowColor = style.ink
                shadow.shadowOffset = CGSize(width: size * 0.05 * scale, height: -size * 0.06 * scale)
                shadow.shadowBlurRadius = 0
                attributes[.shadow] = shadow
            } else if style.motif == .hauntedNight {
                // A low candle glow, so the pumpkin name lifts off the dark like a lit lantern.
                let shadow = NSShadow()
                shadow.shadowColor = style.accent.withAlphaComponent(0.6)
                shadow.shadowBlurRadius = size * 0.14 * scale
                attributes[.shadow] = shadow
            } else if style.motif == .artDeco {
                // Poiret One is a hairline face; a thin stroke gives it body on dye-sub paper.
                attributes[.strokeWidth] = -1.8
                attributes[.strokeColor] = nameColor
            }
            return NSAttributedString(string: upper ? title.uppercased() : title, attributes: attributes)
        }

        func date(_ text: String, size: CGFloat) -> NSAttributedString {
            NSAttributedString(string: dateUpper ? text.uppercased() : text, attributes: [
                .font: style.bodyFont(size: size), .foregroundColor: dateColor, .kern: size * dateTracking,
            ])
        }
    }

    private static func drawStacked(style: PrintStyle, caption: FooterCaption, in rect: CGRect, alignment: LockupAlignment,
                                    maxNameSize: CGFloat, scale: CGFloat, in cg: CGContext) {
        let type = Typography(style: style)
        let textAlignment: NSTextAlignment = alignment == .leading ? .left : .center
        let hasOrnament = style.motif != .confetti

        struct Plan {
            var size: CGFloat
            var name: NSAttributedString
            var nameHeight: CGFloat
            var date: NSAttributedString
            var dateSize: CGFloat
            var ornament: CGFloat
            var gap: CGFloat
            var total: CGFloat
        }
        func plan(_ size: CGFloat) -> Plan {
            let name = type.name(caption.title, size: size, alignment: textAlignment, scale: scale)
            let nameHeight = name.boundingRect(with: CGSize(width: rect.width, height: .greatestFiniteMagnitude),
                                               options: .usesLineFragmentOrigin, context: nil).height.rounded(.up)
            var dateSize = min(max(size * 0.36, 24), 46)
            var date = type.date(caption.date, size: dateSize)
            let reserve: CGFloat = type.hasPill ? dateSize * 1.2 : 0
            if date.size().width + reserve > rect.width { date = type.date(caption.shortDate, size: dateSize) }
            if date.size().width + reserve > rect.width {
                dateSize = max(dateSize * (rect.width - reserve) / date.size().width, 14)
                date = type.date(caption.shortDate, size: dateSize)
            }
            let ornament = hasOrnament ? max(size * 0.2, 14) : 0
            let gap = max(size * 0.16, 10)
            let dateHeight = date.size().height + (type.hasPill ? dateSize * 0.5 : 0)
            let total = nameHeight + (hasOrnament ? gap + ornament : 0) + gap + dateHeight
            return Plan(size: size, name: name, nameHeight: nameHeight, date: date, dateSize: dateSize,
                        ornament: ornament, gap: gap, total: total)
        }
        func fits(_ plan: Plan) -> Bool {
            guard plan.total <= rect.height else { return false }
            // A single long word would break mid-word; keep shrinking until each word fits.
            return caption.title.split(separator: " ").allSatisfy {
                type.name(String($0), size: plan.size, alignment: .left, scale: scale).size().width <= rect.width
            }
        }
        var size = maxNameSize
        var chosen = plan(size)
        while !fits(chosen), size > 22 {
            size -= 2
            chosen = plan(size)
        }

        var y = rect.midY - chosen.total / 2
        let nameRect = CGRect(x: rect.minX, y: y, width: rect.width, height: chosen.nameHeight)
        chosen.name.draw(with: nameRect, options: .usesLineFragmentOrigin, context: nil)
        y += chosen.nameHeight + chosen.gap

        let anchorX = alignment == .leading ? rect.minX : rect.midX
        if hasOrnament {
            drawOrnament(style: style, anchorX: anchorX, alignment: alignment, y: y + chosen.ornament / 2,
                         width: min(rect.width * 0.8, max(chosen.size * 3.4, 200)), height: chosen.ornament, scale: scale, in: cg)
            y += chosen.ornament + chosen.gap
        }
        let dateSize = chosen.date.size()
        if type.hasPill {
            let padX = chosen.dateSize * 0.7, padY = chosen.dateSize * 0.25
            let pillWidth = dateSize.width + padX * 2
            let pill = CGRect(x: alignment == .leading ? rect.minX : rect.midX - pillWidth / 2, y: y,
                              width: pillWidth, height: dateSize.height + padY * 2)
            style.secondary.setFill()
            UIBezierPath(roundedRect: pill, cornerRadius: pill.height / 2).fill()
            chosen.date.draw(at: CGPoint(x: pill.minX + padX, y: pill.minY + padY))
        } else {
            let x = alignment == .leading ? rect.minX : rect.midX - dateSize.width / 2
            chosen.date.draw(at: CGPoint(x: x, y: y))
        }
    }

    private static func drawOrnament(style: PrintStyle, anchorX: CGFloat, alignment: LockupAlignment, y: CGFloat,
                                     width: CGFloat, height: CGFloat, scale: CGFloat, in cg: CGContext) {
        let left = alignment == .leading ? anchorX : anchorX - width / 2
        switch style.motif {
        case .neonFrame:
            let x = alignment == .leading ? left : anchorX - width * 0.25
            let bar = UIBezierPath(roundedRect: CGRect(x: x, y: y - 3, width: width * 0.5, height: 6), cornerRadius: 3)
            cg.saveGState()
            cg.setShadow(offset: .zero, blur: 14 * scale, color: style.accent.cgColor)
            style.accent.setFill()
            bar.fill()
            cg.restoreGState()
        case .artDeco, .hairline:
            let colour = style.accent
            let half = height * 0.45
            let centreX = alignment == .leading ? left + width / 2 : anchorX
            colour.setStroke()
            let lines = UIBezierPath()
            lines.move(to: CGPoint(x: left, y: y))
            lines.addLine(to: CGPoint(x: centreX - half * 1.8, y: y))
            lines.move(to: CGPoint(x: centreX + half * 1.8, y: y))
            lines.addLine(to: CGPoint(x: left + width, y: y))
            lines.lineWidth = style.motif == .artDeco ? 3 : 2
            lines.stroke()
            let d = UIBezierPath()
            d.move(to: CGPoint(x: centreX, y: y - half))
            d.addLine(to: CGPoint(x: centreX + half, y: y))
            d.addLine(to: CGPoint(x: centreX, y: y + half))
            d.addLine(to: CGPoint(x: centreX - half, y: y))
            d.close()
            colour.setFill()
            d.fill()
        case .paperRule, .cropMarks, .snapSpot:
            singleRule(style: style, left: left, y: y, width: width, in: cg)
        case .oliveSprig:
            let centreX = alignment == .leading ? left + width / 2 : anchorX
            let half = height * 2.1
            singleRule(style: style, left: left, y: y, width: centreX - half - left, in: cg)
            singleRule(style: style, left: centreX + half, y: y, width: left + width - centreX - half, in: cg)
            sprig(centre: CGPoint(x: centreX, y: y), length: half * 2, color: style.accent, in: cg)
        case .hauntedNight:
            // A bat between two fine rules.
            let centreX = alignment == .leading ? left + width / 2 : anchorX
            let span = max(height * 3, 44)
            singleRule(style: style, left: left, y: y, width: centreX - span * 0.7 - left, in: cg)
            singleRule(style: style, left: centreX + span * 0.7, y: y, width: left + width - centreX - span * 0.7, in: cg)
            drawBat(at: CGPoint(x: centreX, y: y), span: span, lift: 0.3, angle: 0, color: style.accent, in: cg)
        case .fallenLeaves:
            // A maple leaf between two fine rules, in the leaves' burnt orange.
            let centreX = alignment == .leading ? left + width / 2 : anchorX
            let size = max(height * 1.8, 30)
            singleRule(style: style, left: left, y: y, width: centreX - size * 0.75 - left, in: cg)
            singleRule(style: style, left: centreX + size * 0.75, y: y, width: left + width - centreX - size * 0.75, in: cg)
            let colour = style.palette.extras.dropFirst().first.map { LayoutColor.ui($0) } ?? style.accent
            drawLeaf(.maple, at: CGPoint(x: centreX, y: y), size: size, angle: 0, colour: colour, veins: style.ground, in: cg)
        case .wildflowerLace:
            // A coral wildflower between two fine rules.
            let centreX = alignment == .leading ? left + width / 2 : anchorX
            let size = max(height * 1.9, 34)
            singleRule(style: style, left: left, y: y, width: centreX - size * 0.8 - left, in: cg)
            singleRule(style: style, left: centreX + size * 0.8, y: y, width: left + width - centreX - size * 0.8, in: cg)
            let extras = style.palette.extras.map { LayoutColor.ui($0) }
            drawBlossom(at: CGPoint(x: centreX, y: y), size: size, angle: 0, colour: extras.first ?? style.accent,
                        middle: extras.dropFirst(2).first ?? style.secondary, outline: style.ink, in: cg)
        case .confetti:
            break
        case .toile:
            let centreX = alignment == .leading ? left + width / 2 : anchorX
            ToileArt.drawEyeDivider(centre: CGPoint(x: centreX, y: y), width: width, height: max(height, 16),
                                    colour: style.accent, lineWidth: 2.2, in: cg)
        }
    }

    /// A small horizontal olive sprig: a fine stem with three pairs of leaves and one at the tip.
    private static func sprig(centre: CGPoint, length: CGFloat, color: UIColor, in cg: CGContext) {
        let start = centre.x - length / 2
        let stem = UIBezierPath()
        stem.move(to: CGPoint(x: start, y: centre.y))
        stem.addLine(to: CGPoint(x: start + length * 0.86, y: centre.y))
        stem.lineWidth = 1.5
        stem.lineCapStyle = .round
        color.setStroke()
        stem.stroke()
        color.setFill()
        let leafLength = length * 0.3, leafWidth = length * 0.1
        func leaf(at x: CGFloat, angle: CGFloat) {
            cg.saveGState()
            cg.translateBy(x: x, y: centre.y)
            cg.rotate(by: angle)
            UIBezierPath(ovalIn: CGRect(x: 0, y: -leafWidth / 2, width: leafLength, height: leafWidth)).fill()
            cg.restoreGState()
        }
        for (index, x) in [0.12, 0.36, 0.6].enumerated() {
            let lean = CGFloat.pi * (0.2 - CGFloat(index) * 0.02)
            leaf(at: start + length * CGFloat(x), angle: -lean)
            leaf(at: start + length * CGFloat(x) + length * 0.06, angle: lean)
        }
        leaf(at: start + length * 0.7, angle: 0)
    }

    /// The refined Looks' one fine rule between the name and the date.
    private static func singleRule(style: PrintStyle, left: CGFloat, y: CGFloat, width: CGFloat, in cg: CGContext) {
        let rule = UIBezierPath()
        rule.move(to: CGPoint(x: left, y: y))
        rule.addLine(to: CGPoint(x: left + width, y: y))
        rule.lineWidth = 2
        style.accent.setStroke()
        rule.stroke()
    }

    private static func drawSpread(style: PrintStyle, caption: FooterCaption, in rect: CGRect, maxNameSize: CGFloat,
                                   scale: CGFloat, in cg: CGContext) {
        let type = Typography(style: style)
        let gap: CGFloat = 36
        var size = maxNameSize
        var name = type.name(caption.title, size: size, alignment: .left, scale: scale)
        var date = type.date(caption.date, size: max(min(size * 0.36, 44), 22))
        func measure() {
            name = type.name(caption.title, size: size, alignment: .left, scale: scale)
            date = type.date(caption.date, size: max(min(size * 0.36, 44), 22))
        }
        let pillPad: CGFloat = type.hasPill ? 1 : 0
        while size > 22, name.size().width + date.size().width * (1 + pillPad * 0.2) + gap * 2 + 60 > rect.width
                || name.size().height > rect.height {
            size -= 2
            measure()
        }
        let nameSize = name.size(), dateSize = date.size()
        let baseline = rect.midY
        name.draw(at: CGPoint(x: rect.minX, y: baseline - nameSize.height / 2))

        var dateRect = CGRect(x: rect.maxX - dateSize.width, y: baseline - dateSize.height / 2, width: dateSize.width, height: dateSize.height)
        if type.hasPill {
            let padX = dateSize.height * 0.7, padY = dateSize.height * 0.2
            let pill = dateRect.insetBy(dx: -padX, dy: -padY).offsetBy(dx: -padX, dy: 0)
            style.secondary.setFill()
            UIBezierPath(roundedRect: pill, cornerRadius: pill.height / 2).fill()
            dateRect = dateRect.offsetBy(dx: -padX, dy: 0)
        }
        date.draw(at: dateRect.origin)

        // A rule runs between the two, so the row reads as one band.
        let lineStart = rect.minX + nameSize.width + gap
        let lineEnd = dateRect.minX - gap - (type.hasPill ? dateSize.height * 0.9 : 0)
        guard lineEnd - lineStart > 40, style.motif != .confetti else { return }
        let line = UIBezierPath()
        line.move(to: CGPoint(x: lineStart, y: baseline))
        line.addLine(to: CGPoint(x: lineEnd, y: baseline))
        line.lineWidth = style.motif == .neonFrame ? 4 : 2.5
        line.lineCapStyle = .round
        cg.saveGState()
        let colour = style.accent
        if style.motif == .neonFrame { cg.setShadow(offset: .zero, blur: 12 * scale, color: colour.cgColor) }
        colour.setStroke()
        line.stroke()
        cg.restoreGState()
    }
}
