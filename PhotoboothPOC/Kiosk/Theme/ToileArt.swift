import CoreGraphics
import SwiftUI
import UIKit

// Toile's architectural geometry, stationery ornaments, signature parsing, and bundled engraving
// loader. Shared by the guest screens (SwiftUI) and the 300-dpi print templates (CoreGraphics).

enum ToileArt {
    // MARK: Bundled engraved botanical assets

    /// Template-tinted engraved botanical plates in Assets.xcassets (pure alpha linework).
    enum Cutting: String, CaseIterable, Sendable {
        case cornerTL = "ToileCornerTL"
        case cornerBR = "ToileCornerBR"
        case wreathArc = "ToileWreathArc"
        case sprig = "ToileSprig"
        case borderPortrait = "ToileBorderPortrait"
    }

    static func cuttingImage(_ cutting: Cutting) -> UIImage? {
        UIImage(named: cutting.rawValue)
    }

    /// Draws an alpha-mask botanical engraving tinted in `colour`, aspect-fit inside `rect` (or
    /// aspect-filled when `fill` is true), optionally rotated/mirrored about its centre.
    static func drawCutting(
        _ cutting: Cutting, in rect: CGRect, colour: UIColor, alpha: CGFloat = 1,
        rotation: CGFloat = 0, flipX: Bool = false, flipY: Bool = false, fill: Bool = false,
        in cg: CGContext
    ) {
        guard let image = cuttingImage(cutting),
              image.size.width > 0, image.size.height > 0, rect.width > 0, rect.height > 0 else { return }
        let tinted = image.withTintColor(colour, renderingMode: .alwaysOriginal)
        let scale = fill
            ? max(rect.width / image.size.width, rect.height / image.size.height)
            : min(rect.width / image.size.width, rect.height / image.size.height)
        let drawn = CGRect(x: -image.size.width * scale / 2, y: -image.size.height * scale / 2,
                           width: image.size.width * scale, height: image.size.height * scale)

        cg.saveGState()
        defer { cg.restoreGState() }
        if fill { cg.clip(to: rect) }
        cg.translateBy(x: rect.midX, y: rect.midY)
        if rotation != 0 { cg.rotate(by: rotation) }
        if flipX || flipY { cg.scaleBy(x: flipX ? -1 : 1, y: flipY ? -1 : 1) }
        tinted.draw(in: drawn, blendMode: .normal, alpha: alpha)
    }

    // MARK: Architectural frames & slot masks

    /// A rectangle whose four corners are carved inward as concave quarter-circles of `radius`,
    /// echoing engraved French wedding place cards and invitation plates.
    static func notchedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let r = min(max(radius, 0), rect.width / 3, rect.height / 3)
        let path = CGMutablePath()
        guard r > 0.5 else {
            path.addRect(rect)
            return path
        }
        path.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addArc(center: CGPoint(x: rect.maxX, y: rect.minY), radius: r, startAngle: .pi, endAngle: .pi / 2, clockwise: true)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addArc(center: CGPoint(x: rect.maxX, y: rect.maxY), radius: r, startAngle: -.pi / 2, endAngle: .pi, clockwise: true)
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addArc(center: CGPoint(x: rect.minX, y: rect.maxY), radius: r, startAngle: 0, endAngle: -.pi / 2, clockwise: true)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addArc(center: CGPoint(x: rect.minX, y: rect.minY), radius: r, startAngle: .pi / 2, endAngle: 0, clockwise: true)
        path.closeSubpath()
        return path
    }

    /// A window whose top is a smooth segmental or full-semicircle arch rising `rise` pixels from
    /// the shoulder line to the crown, over straight vertical sides and a flat sill.
    /// When `rise >= rect.width / 2`, it becomes a true Roman/cathedral semicircle arch.
    static func archedRect(_ rect: CGRect, rise: CGFloat, bottomCorner: CGFloat = 0) -> CGPath {
        let w = rect.width, h = rect.height
        let clampedRise = min(max(rise, 0), w / 2, h * 0.7)
        let b = min(max(bottomCorner, 0), w / 4, max(h - clampedRise, 0) / 2)
        let path = CGMutablePath()
        guard clampedRise > 1 else {
            path.addRoundedRect(in: rect, cornerWidth: b, cornerHeight: b)
            return path
        }
        let shoulderY = rect.minY + clampedRise
        let halfW = w / 2
        // Circle passing through (minX, shoulderY), (midX, minY), (maxX, shoulderY).
        let circleRadius = (halfW * halfW + clampedRise * clampedRise) / (2 * clampedRise)
        let centerY = rect.minY + circleRadius
        let startAngle = atan2(shoulderY - centerY, rect.minX - rect.midX)
        let endAngle = atan2(shoulderY - centerY, rect.maxX - rect.midX)

        path.move(to: CGPoint(x: rect.minX, y: shoulderY))
        path.addArc(center: CGPoint(x: rect.midX, y: centerY), radius: circleRadius,
                    startAngle: startAngle, endAngle: endAngle, clockwise: false)
        if b > 0.5 {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - b))
            path.addQuadCurve(to: CGPoint(x: rect.maxX - b, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + b, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - b), control: CGPoint(x: rect.minX, y: rect.maxY))
        } else {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        }
        path.closeSubpath()
        return path
    }

    /// The path for a slot's mask (with an optional inset/outset so trims track the silhouette).
    static func slotPath(in rect: CGRect, mask: SlotMask?, cornerRadius: CGFloat = 0) -> CGPath {
        switch mask ?? .rect {
        case .rect:
            let r = min(max(cornerRadius, 0), rect.width / 2, rect.height / 2)
            return r > 0.5 ? UIBezierPath(roundedRect: rect, cornerRadius: r).cgPath : CGPath(rect: rect, transform: nil)
        case .arch(let rise):
            return archedRect(rect, rise: CGFloat(rise), bottomCorner: cornerRadius)
        case .notched(let radius):
            return notchedRect(rect, radius: CGFloat(radius))
        }
    }

    /// Four vintage triangular photo-corner mounts gripping the corners of `rect`.
    static func photoCorners(around rect: CGRect, leg: CGFloat, outset: CGFloat = 6) -> CGPath {
        let outer = rect.insetBy(dx: -outset, dy: -outset)
        let path = CGMutablePath()
        let corners: [(CGPoint, CGPoint, CGPoint)] = [
            (CGPoint(x: outer.minX, y: outer.minY), CGPoint(x: outer.minX + leg, y: outer.minY), CGPoint(x: outer.minX, y: outer.minY + leg)),
            (CGPoint(x: outer.maxX, y: outer.minY), CGPoint(x: outer.maxX - leg, y: outer.minY), CGPoint(x: outer.maxX, y: outer.minY + leg)),
            (CGPoint(x: outer.maxX, y: outer.maxY), CGPoint(x: outer.maxX - leg, y: outer.maxY), CGPoint(x: outer.maxX, y: outer.maxY - leg)),
            (CGPoint(x: outer.minX, y: outer.maxY), CGPoint(x: outer.minX + leg, y: outer.maxY), CGPoint(x: outer.minX, y: outer.maxY - leg)),
        ]
        for (a, b, c) in corners {
            path.move(to: a)
            path.addLine(to: b)
            path.addLine(to: c)
            path.closeSubpath()
        }
        return path
    }

    // MARK: Stationery ornaments

    /// The invitation's symmetrical "eye / bud" filigree divider centred on `centre`:
    /// fine rule — open petal — centre dot — open petal — fine rule.
    struct EyeDivider {
        let lines: CGPath
        let petals: CGPath
        let centreDot: CGPath
    }

    static func eyeDivider(centre: CGPoint, width: CGFloat, height: CGFloat) -> EyeDivider {
        let halfW = width / 2
        let ornamentW = min(max(height * 3.1, 34), width * 0.36)
        let halfOrn = ornamentW / 2
        let budH = height * 0.42

        let lines = CGMutablePath()
        if halfW > halfOrn + 8 {
            lines.move(to: CGPoint(x: centre.x - halfW, y: centre.y))
            lines.addLine(to: CGPoint(x: centre.x - halfOrn - 6, y: centre.y))
            lines.move(to: CGPoint(x: centre.x + halfOrn + 6, y: centre.y))
            lines.addLine(to: CGPoint(x: centre.x + halfW, y: centre.y))
        }

        let petals = CGMutablePath()
        // Central almond / eye
        let eyeW = ornamentW * 0.36
        petals.move(to: CGPoint(x: centre.x - eyeW / 2, y: centre.y))
        petals.addQuadCurve(to: CGPoint(x: centre.x + eyeW / 2, y: centre.y), control: CGPoint(x: centre.x, y: centre.y - budH * 1.45))
        petals.addQuadCurve(to: CGPoint(x: centre.x - eyeW / 2, y: centre.y), control: CGPoint(x: centre.x, y: centre.y + budH * 1.45))
        // Two flanking tiny calyx leaves
        for side in [-1.0, 1.0] as [CGFloat] {
            let startX = centre.x + side * (eyeW * 0.52)
            let tipX = centre.x + side * halfOrn
            let midX = (startX + tipX) / 2
            petals.move(to: CGPoint(x: startX, y: centre.y))
            petals.addQuadCurve(to: CGPoint(x: tipX, y: centre.y), control: CGPoint(x: midX, y: centre.y - budH * 0.9))
            petals.addQuadCurve(to: CGPoint(x: startX, y: centre.y), control: CGPoint(x: midX, y: centre.y + budH * 0.9))
        }

        let dotR = max(height * 0.14, 1.8)
        let centreDot = CGMutablePath()
        centreDot.addEllipse(in: CGRect(x: centre.x - dotR, y: centre.y - dotR, width: dotR * 2, height: dotR * 2))
        return EyeDivider(lines: lines, petals: petals, centreDot: centreDot)
    }

    /// Hand-drawn slightly tilted `+` mark matching the couple's circular sticker.
    static func drawnPlus(centre: CGPoint, size: CGFloat) -> CGPath {
        let r = size / 2
        let path = CGMutablePath()
        // Slightly organic handwritten tilt
        path.move(to: CGPoint(x: centre.x - r * 0.95, y: centre.y + r * 0.08))
        path.addQuadCurve(to: CGPoint(x: centre.x + r * 0.95, y: centre.y - r * 0.08),
                          control: CGPoint(x: centre.x, y: centre.y - r * 0.06))
        path.move(to: CGPoint(x: centre.x + r * 0.12, y: centre.y - r * 0.95))
        path.addQuadCurve(to: CGPoint(x: centre.x - r * 0.12, y: centre.y + r * 0.95),
                          control: CGPoint(x: centre.x + r * 0.04, y: centre.y))
        return path
    }

    /// Draws the invitation's eye divider in a CoreGraphics context.
    static func drawEyeDivider(centre: CGPoint, width: CGFloat, height: CGFloat, colour: UIColor,
                               lineWidth: CGFloat = 2.5, in cg: CGContext) {
        let div = eyeDivider(centre: centre, width: width, height: height)
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.setStrokeColor(colour.cgColor)
        cg.setFillColor(colour.cgColor)
        cg.setLineWidth(lineWidth)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.addPath(div.lines)
        cg.strokePath()
        cg.addPath(div.petals)
        cg.strokePath()
        cg.addPath(div.centreDot)
        cg.fillPath()
    }

    // MARK: Signature name parsing (reusable for any wedding/event name)

    /// How a signature Event name breaks into handwritten calligraphy lines.
    enum SignatureLayout: Equatable, Sendable {
        /// "Caroline + Jordan" / "Alex & Morgan" → two staggered lowercase script lines + hand-drawn `+`.
        case couple(first: String, second: String)
        /// "The Spencers" → smaller raised "The" over the family name.
        case theFamily(article: String, family: String)
        /// Any other Event name → clean single/wrapped script line.
        case single(String)
    }

    static func parseSignature(_ raw: String) -> SignatureLayout {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .single("") }
        // Split on " + ", " & ", or " and " (case-insensitive) when both sides are concise names.
        let separators = [" + ", " & ", " and ", " AND ", " And ", "+", "&"]
        for sep in separators {
            if let range = trimmed.range(of: sep) {
                let left = trimmed[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                let right = trimmed[range.upperBound...].trimmingCharacters(in: .whitespaces)
                if !left.isEmpty, !right.isEmpty, left.count <= 18, right.count <= 18 {
                    return .couple(first: left.lowercased(), second: right.lowercased())
                }
            }
        }
        // "The Spencers" → raised "The" + family name.
        let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.count == 2, words[0].lowercased() == "the", words[1].count <= 18 {
            return .theFamily(article: "The", family: words[1])
        }
        return .single(trimmed)
    }
}

// MARK: SwiftUI Shapes & Stationery Views

/// Concave-notched stationery card silhouette for Toile's place-card buttons and frames.
struct NotchedPlate: Shape {
    var radius: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(ToileArt.notchedRect(rect, radius: radius))
    }
}

/// Segmental or full-cathedral arch silhouette for Toile's matted viewfinder.
struct ArchedFrame: Shape {
    var rise: CGFloat
    var bottomCorner: CGFloat = 0
    func path(in rect: CGRect) -> Path {
        Path(ToileArt.archedRect(rect, rise: rise, bottomCorner: bottomCorner))
    }
}

/// Four archival photo-corner mounts for Toile's viewfinder.
struct PhotoCornerMounts: Shape {
    var leg: CGFloat
    var outset: CGFloat = 0
    func path(in rect: CGRect) -> Path {
        Path(ToileArt.photoCorners(around: rect, leg: leg, outset: outset))
    }
}

/// The invitation's symmetrical eye/filigree divider as a SwiftUI view.
struct ToileEyeDividerView: View {
    var color: Color
    var width: CGFloat = 240
    var height: CGFloat = 14
    var lineWidth: CGFloat = 1.25

    var body: some View {
        Canvas { context, size in
            let div = ToileArt.eyeDivider(centre: CGPoint(x: size.width / 2, y: size.height / 2),
                                          width: size.width, height: size.height)
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            context.stroke(Path(div.lines), with: .color(color.opacity(0.75)), style: style)
            context.stroke(Path(div.petals), with: .color(color), style: style)
            context.fill(Path(div.centreDot), with: .color(color))
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }
}

/// Event name set in Toile's airy calligraphy signature style, matching the couple's stickers.
struct ToileSignatureView: View {
    let eventName: String
    let look: BoothLook
    var baseSize: CGFloat = 78
    var compactSingleLine: Bool = false

    private var scriptFont: LookFace { look.signatureFace ?? look.displayFace }

    var body: some View {
        let parsed = ToileArt.parseSignature(eventName)
        Group {
            switch parsed {
            case .couple(let first, let second) where !compactSingleLine:
                // Staggered two-line signature with hand-drawn `+`, like the circular seal.
                VStack(spacing: -baseSize * 0.28) {
                    Text(first)
                        .font(scriptFont.font(baseSize, weight: .regular))
                        .foregroundStyle(look.ink)
                        .offset(x: -baseSize * 0.24)
                    HStack(alignment: .center, spacing: baseSize * 0.14) {
                        Canvas { ctx, sz in
                            let p = ToileArt.drawnPlus(centre: CGPoint(x: sz.width / 2, y: sz.height / 2), size: min(sz.width, sz.height) * 0.85)
                            ctx.stroke(Path(p), with: .color(look.accent), style: StrokeStyle(lineWidth: max(baseSize * 0.045, 2), lineCap: .round))
                        }
                        .frame(width: baseSize * 0.34, height: baseSize * 0.34)
                        .offset(y: -baseSize * 0.06)
                        Text(second)
                            .font(scriptFont.font(baseSize, weight: .regular))
                            .foregroundStyle(look.ink)
                    }
                    .offset(x: baseSize * 0.16)
                }
            case .couple(let first, let second):
                HStack(spacing: baseSize * 0.18) {
                    Text(first)
                        .font(scriptFont.font(baseSize, weight: .regular))
                        .foregroundStyle(look.ink)
                    Canvas { ctx, sz in
                        let p = ToileArt.drawnPlus(centre: CGPoint(x: sz.width / 2, y: sz.height / 2), size: min(sz.width, sz.height) * 0.85)
                        ctx.stroke(Path(p), with: .color(look.accent), style: StrokeStyle(lineWidth: max(baseSize * 0.045, 2), lineCap: .round))
                    }
                    .frame(width: baseSize * 0.3, height: baseSize * 0.3)
                    Text(second)
                        .font(scriptFont.font(baseSize, weight: .regular))
                        .foregroundStyle(look.ink)
                }
            case .theFamily(let article, let family) where !compactSingleLine:
                VStack(spacing: -baseSize * 0.34) {
                    Text(article)
                        .font(scriptFont.font(baseSize * 0.68, weight: .regular))
                        .foregroundStyle(look.accent)
                        .offset(x: baseSize * 0.22)
                    Text(family)
                        .font(scriptFont.font(baseSize, weight: .regular))
                        .foregroundStyle(look.ink)
                }
            case .theFamily(let article, let family):
                Text("\(article) \(family)")
                    .font(scriptFont.font(baseSize, weight: .regular))
                    .foregroundStyle(look.ink)
            case .single(let title):
                Text(title)
                    .font(scriptFont.font(baseSize, weight: .regular))
                    .foregroundStyle(look.ink)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.45)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(eventName)
        .accessibilityAddTraits(.isHeader)
    }
}
