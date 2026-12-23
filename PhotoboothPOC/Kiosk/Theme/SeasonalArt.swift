import CoreGraphics
import Foundation

// Seasonal artwork drawn in code, shared by the guest screens (SwiftUI `Canvas`, through
// `Path(_:)`) and the print templates (CoreGraphics). Shapes are plain `CGPath`s centred on the
// origin, so either side colours, shadows and places them its own way.

// MARK: Scatter

/// Seeded placement of small decorations (Halloween's bats and stars; Fall's leaves on the prints) where they stay clear of
/// faces, text and the Status Light: random spots in `bounds` kept away from every rect in `avoid`
/// and from each other. The same seed gives the same layout on every redraw.
enum SeasonalScatter {
    struct Item: Equatable {
        let centre: CGPoint
        let size: CGFloat
        /// Radians.
        let rotation: CGFloat
        /// 0..<`variants`, for picking a shape or colour.
        let variant: Int
        /// 0...1, for any other per-item variation (a wing's lift, a leaf's curl).
        let jitter: CGFloat
    }

    static func place(count: Int, in bounds: CGRect, avoid: [CGRect] = [], sizes: ClosedRange<CGFloat>,
                      rotation: ClosedRange<CGFloat> = 0...0, variants: Int = 1, spacing: CGFloat = 1.1,
                      seed: UInt64, attempts: Int = 800) -> [Item] {
        guard count > 0, bounds.width > 0, bounds.height > 0 else { return [] }
        var generator = SeededGenerator(seed: seed)
        var items: [Item] = []
        var tries = 0
        while items.count < count, tries < attempts {
            tries += 1
            let size = CGFloat.random(in: sizes, using: &generator)
            let centre = CGPoint(x: CGFloat.random(in: bounds.minX...bounds.maxX, using: &generator),
                                 y: CGFloat.random(in: bounds.minY...bounds.maxY, using: &generator))
            let angle = CGFloat.random(in: rotation, using: &generator)
            let variant = Int.random(in: 0..<max(variants, 1), using: &generator)
            let jitter = CGFloat.random(in: 0...1, using: &generator)
            let box = CGRect(x: centre.x - size / 2, y: centre.y - size / 2, width: size, height: size)
            guard !avoid.contains(where: { $0.intersects(box) }) else { continue }
            guard !items.contains(where: { hypot($0.centre.x - centre.x, $0.centre.y - centre.y) < ($0.size + size) / 2 * spacing })
            else { continue }
            items.append(Item(centre: centre, size: size, rotation: angle, variant: variant, jitter: jitter))
        }
        return items
    }

    /// The biggest circle (radius in `radii`, tried largest first) that fits inside `bounds` clear of
    /// `avoid`, preferring spots earlier in `preferred` (unit points of `bounds`). Nil when none fits.
    static func clearCircle(in bounds: CGRect, avoid: [CGRect], radii: ClosedRange<CGFloat>,
                            preferred: [CGPoint]) -> (centre: CGPoint, radius: CGFloat)? {
        var radius = radii.upperBound
        while radius >= radii.lowerBound {
            for unit in preferred {
                let inner = bounds.insetBy(dx: radius, dy: radius)
                guard inner.width >= 0, inner.height >= 0 else { continue }
                let centre = CGPoint(x: inner.minX + inner.width * unit.x, y: inner.minY + inner.height * unit.y)
                let box = CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)
                if !avoid.contains(where: { $0.intersects(box) }) { return (centre, radius) }
            }
            radius -= max((radii.upperBound - radii.lowerBound) / 12, 2)
        }
        return nil
    }
}

// MARK: Halloween

enum NightArt {
    /// A bat in flight, wingspan `span`, centred on the origin. `lift` (-1...1) raises or lowers the
    /// wing tips so a flock doesn't look stamped out.
    static func bat(span: CGFloat, lift: CGFloat = 0) -> CGPath {
        let s = span / 2
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
        let tip = -0.30 - lift * 0.14
        // The left half from between the ears, round the wing to the tail; the right half mirrors it.
        let left: [(to: CGPoint, control: CGPoint?)] = [
            (p(-0.07, -0.25), nil), (p(-0.11, -0.10), nil), (p(-0.17, -0.08), nil),
            (p(-1.0, tip), p(-0.55, tip - 0.06)),
            (p(-0.80, 0.0), p(-0.86, tip + 0.14)),
            (p(-0.57, 0.03), p(-0.69, -0.11)),
            (p(-0.35, 0.17), p(-0.45, -0.05)),
            (p(-0.12, 0.10), p(-0.24, 0.02)),
            (p(0, 0.27), p(-0.08, 0.25)),
        ]
        let path = CGMutablePath()
        path.move(to: p(0, -0.11))
        for segment in left {
            if let control = segment.control { path.addQuadCurve(to: segment.to, control: control) } else { path.addLine(to: segment.to) }
        }
        // Back up the right side: each segment of the left half, mirrored and reversed.
        let points = [p(0, -0.11)] + left.map(\.to)
        for index in stride(from: left.count - 1, through: 0, by: -1) {
            let to = CGPoint(x: -points[index].x, y: points[index].y)
            if let control = left[index].control {
                path.addQuadCurve(to: to, control: CGPoint(x: -control.x, y: control.y))
            } else {
                path.addLine(to: to)
            }
        }
        path.closeSubpath()
        return path
    }

    /// A corner cobweb: threads fanning from `corner` between two angles (radians, y down) and
    /// sagging rings between them. Stroke it.
    static func cobweb(corner: CGPoint, radius: CGFloat, from start: CGFloat, to end: CGFloat,
                       threads: Int = 7, rings: Int = 5) -> CGPath {
        let path = CGMutablePath()
        let angles = (0..<threads).map { start + (end - start) * CGFloat($0) / CGFloat(max(threads - 1, 1)) }
        // Threads run a little long or short, as real ones do.
        let reach = angles.indices.map { radius * (0.88 + 0.12 * CGFloat(($0 * 7 + 3) % 5) / 4) }
        func point(_ angle: CGFloat, _ r: CGFloat) -> CGPoint { CGPoint(x: corner.x + cos(angle) * r, y: corner.y + sin(angle) * r) }
        for (angle, r) in zip(angles, reach) {
            path.move(to: corner)
            path.addLine(to: point(angle, r))
        }
        for ring in 1...max(rings, 1) {
            let r = radius * (0.16 + 0.8 * CGFloat(ring) / CGFloat(rings))
            path.move(to: point(angles[0], min(r, reach[0])))
            for i in 1..<angles.count {
                let mid = (angles[i - 1] + angles[i]) / 2
                path.addQuadCurve(to: point(angles[i], min(r, reach[i])), control: point(mid, r * 0.8))
            }
        }
        return path
    }

    /// The moon's craters, as circles in a disc of `radius` centred on the origin. Fill them faintly.
    static func craters(radius r: CGFloat) -> CGPath {
        let path = CGMutablePath()
        for (x, y, size) in [(-0.32, -0.22, 0.24), (0.22, 0.12, 0.30), (-0.12, 0.40, 0.16), (0.36, -0.38, 0.12), (-0.5, 0.18, 0.1)] {
            let d = r * size
            path.addEllipse(in: CGRect(x: r * x - d / 2, y: r * y - d / 2, width: d, height: d))
        }
        return path
    }

    /// A jack-o'-lantern standing on the origin (its base centre), `width` wide.
    struct Pumpkin {
        /// The body: five overlapping lobes. Fill with the pumpkin colour.
        let lobes: [CGPath]
        /// Grooves between the lobes. Stroke darker.
        let ribs: CGPath
        let stem: CGPath
        /// Eyes, nose and a toothy grin. Fill with a candle glow.
        let face: CGPath
        let height: CGFloat
    }

    static func pumpkin(width w: CGFloat, grin: Bool = true) -> Pumpkin {
        let h = w * 0.78
        let lobes = [(0.0, 0.44), (-0.17, 0.40), (0.17, 0.40), (-0.30, 0.34), (0.30, 0.34)].reversed().map { (x, half) -> CGPath in
            let lobeWidth = w * CGFloat(half) * 1.15
            return CGPath(ellipseIn: CGRect(x: w * CGFloat(x) - lobeWidth / 2, y: -h, width: lobeWidth, height: h), transform: nil)
        }
        let ribs = CGMutablePath()
        for x in [-0.12, 0.12, -0.26, 0.26] {
            let bow = CGFloat(x) * w * 0.35
            ribs.move(to: CGPoint(x: w * CGFloat(x) * 0.8, y: -h * 0.96))
            ribs.addQuadCurve(to: CGPoint(x: w * CGFloat(x) * 0.8, y: -h * 0.05), control: CGPoint(x: w * CGFloat(x) + bow, y: -h * 0.5))
        }
        let stem = CGMutablePath()
        stem.move(to: CGPoint(x: -w * 0.05, y: -h * 0.94))
        stem.addQuadCurve(to: CGPoint(x: w * 0.02, y: -h * 1.2), control: CGPoint(x: -w * 0.06, y: -h * 1.1))
        stem.addLine(to: CGPoint(x: w * 0.09, y: -h * 1.16))
        stem.addQuadCurve(to: CGPoint(x: w * 0.05, y: -h * 0.94), control: CGPoint(x: w * 0.04, y: -h * 1.06))
        stem.closeSubpath()
        let face = CGMutablePath()
        for side in [-1.0, 1.0] {
            let x = CGFloat(side) * w * 0.15
            face.move(to: CGPoint(x: x - w * 0.08, y: -h * 0.52))
            face.addLine(to: CGPoint(x: x + w * 0.08, y: -h * 0.52))
            face.addLine(to: CGPoint(x: x + CGFloat(side) * w * 0.02, y: -h * 0.70))
            face.closeSubpath()
        }
        face.move(to: CGPoint(x: -w * 0.035, y: -h * 0.40))
        face.addLine(to: CGPoint(x: w * 0.035, y: -h * 0.40))
        face.addLine(to: CGPoint(x: 0, y: -h * 0.47))
        face.closeSubpath()
        if grin {
            // A grin curving up at the corners: one tooth hangs from the top, two stand on the bottom.
            let corners: [(CGFloat, CGFloat)] = [
                (-0.26, -0.35), (-0.06, -0.28), (-0.06, -0.23), (0.02, -0.23), (0.02, -0.28), (0.26, -0.35),
                (0.13, -0.17), (0.13, -0.215), (0.07, -0.215), (0.07, -0.15), (-0.08, -0.15), (-0.08, -0.215),
                (-0.14, -0.215), (-0.14, -0.17),
            ]
            let mouth = corners.map { CGPoint(x: w * $0.0, y: h * $0.1) }
            face.addLines(between: mouth)
            face.closeSubpath()
        }
        return Pumpkin(lobes: Array(lobes), ribs: ribs, stem: stem, face: face, height: h)
    }
}

// MARK: Fall

enum LeafArt {
    enum Kind: CaseIterable, Sendable { case maple, oak, aspen }

    /// One leaf `size` long, centred on the origin, tip up and stem down.
    struct Leaf {
        /// Fill with the leaf's colour.
        let outline: CGPath
        /// Midrib and side veins. Stroke them finely, darker or in the ground colour.
        let veins: CGPath
        /// The stalk below the blade, ending at (0, `size` × 0.49). Stroke it in the leaf's colour.
        let stem: CGPath
    }

    static func leaf(_ kind: Kind, size: CGFloat) -> Leaf {
        let s = size / 2
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
        let outline = CGMutablePath()
        let veins = CGMutablePath()
        let base: CGPoint
        switch kind {
        case .maple:
            // Five pointed lobes. The right half from the tip down to the stem; the left mirrors it.
            let half: [(CGFloat, CGFloat)] = [
                (0.10, -0.60), (0.22, -0.66), (0.17, -0.38), (0.62, -0.64), (0.52, -0.38), (0.92, -0.30),
                (0.62, -0.10), (0.72, 0.08), (0.38, 0.12), (0.54, 0.44), (0.18, 0.30), (0.05, 0.44),
            ]
            outline.move(to: p(0, -1))
            for (x, y) in half { outline.addLine(to: p(x, y)) }
            for (x, y) in half.reversed() { outline.addLine(to: p(-x, y)) }
            outline.closeSubpath()
            base = p(0, 0.44)
            for (x, y) in [(0.0, -0.9), (0.56, -0.58), (0.84, -0.28), (0.48, 0.38), (-0.56, -0.58), (-0.84, -0.28), (-0.48, 0.38)] {
                veins.move(to: base)
                veins.addLine(to: p(CGFloat(x), CGFloat(y)))
            }
        case .oak:
            // Round lobes: each curve bulges out through a lobe and comes back in to a sinus.
            let half: [(control: (CGFloat, CGFloat), to: (CGFloat, CGFloat))] = [
                ((0.36, -0.94), (0.18, -0.60)), ((0.64, -0.54), (0.24, -0.26)),
                ((0.72, -0.06), (0.26, 0.14)), ((0.58, 0.42), (0.06, 0.52)),
            ]
            outline.move(to: p(0, -1))
            for segment in half { outline.addQuadCurve(to: p(segment.to.0, segment.to.1), control: p(segment.control.0, segment.control.1)) }
            // Back up the left side: each curve of the right half, mirrored and reversed.
            let points: [(CGFloat, CGFloat)] = [(0, -1)] + half.map(\.to)
            for index in stride(from: half.count - 1, through: 0, by: -1) {
                outline.addQuadCurve(to: p(-points[index].0, points[index].1), control: p(-half[index].control.0, half[index].control.1))
            }
            outline.closeSubpath()
            base = p(0, 0.52)
            veins.move(to: base)
            veins.addLine(to: p(0, -0.86))
            for (y, reach) in [(-0.52, 0.42), (-0.12, 0.5), (0.24, 0.38)] {
                for side in [-1.0, 1.0] {
                    veins.move(to: p(0, CGFloat(y) + 0.12))
                    veins.addLine(to: p(CGFloat(side * reach), CGFloat(y)))
                }
            }
        case .aspen:
            // A plain pointed oval, like a birch or aspen leaf.
            outline.move(to: p(0, -1))
            outline.addQuadCurve(to: p(0, 0.62), control: p(0.8, -0.24))
            outline.addQuadCurve(to: p(0, -1), control: p(-0.8, -0.24))
            outline.closeSubpath()
            base = p(0, 0.62)
            veins.move(to: base)
            veins.addLine(to: p(0, -0.84))
            for y in [-0.44, -0.08, 0.26] {
                for side in [-1.0, 1.0] {
                    veins.move(to: p(0, CGFloat(y) + 0.14))
                    veins.addLine(to: p(CGFloat(side * 0.32), CGFloat(y)))
                }
            }
        }
        let stem = CGMutablePath()
        stem.move(to: base)
        stem.addQuadCurve(to: p(0.08, 0.98), control: p(0, 0.8))
        return Leaf(outline: outline, veins: veins, stem: stem)
    }

    /// An acorn standing on the origin (its point), `height` tall.
    struct Acorn {
        let nut: CGPath
        /// The cap over the nut's top. Fill it darker than the nut.
        let cap: CGPath
        /// The little stalk on the cap. Stroke it.
        let stalk: CGPath
    }

    static func acorn(height h: CGFloat) -> Acorn {
        let w = h * 0.7
        let nut = CGMutablePath()
        nut.move(to: .zero)
        nut.addQuadCurve(to: CGPoint(x: w / 2, y: -h * 0.62), control: CGPoint(x: w * 0.56, y: -h * 0.12))
        nut.addLine(to: CGPoint(x: -w / 2, y: -h * 0.62))
        nut.addQuadCurve(to: .zero, control: CGPoint(x: -w * 0.56, y: -h * 0.12))
        nut.closeSubpath()
        let rim = -h * 0.56
        let cap = CGMutablePath()
        cap.move(to: CGPoint(x: -w * 0.58, y: rim))
        cap.addQuadCurve(to: CGPoint(x: w * 0.58, y: rim), control: CGPoint(x: 0, y: -h * 1.06))
        cap.addQuadCurve(to: CGPoint(x: -w * 0.58, y: rim), control: CGPoint(x: 0, y: -h * 0.48))
        cap.closeSubpath()
        let stalk = CGMutablePath()
        stalk.move(to: CGPoint(x: 0, y: -h * 0.8))
        stalk.addQuadCurve(to: CGPoint(x: w * 0.16, y: -h * 1.0), control: CGPoint(x: 0, y: -h * 0.96))
        return Acorn(nut: nut, cap: cap, stalk: stalk)
    }
}
