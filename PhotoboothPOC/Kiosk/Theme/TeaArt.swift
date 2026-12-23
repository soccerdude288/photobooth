import CoreGraphics
import Foundation

// Vintage Harvest Tea's artwork, drawn in code like Halloween's and Fall's: wildflowers, a taper
// candle in a gold holder and lace. Plain `CGPath`s centred on (or standing on) the origin, shared
// by the guest screens (SwiftUI `Canvas`, through `Path(_:)`) and the print templates (CoreGraphics).

enum TeaArt {
    // MARK: Wildflowers

    /// A wildflower seen from the front, `size` across, centred on the origin.
    struct Blossom {
        /// Round petals round the middle. Fill with the flower's colour.
        let petals: CGPath
        /// A fine line down each petal. Stroke it finely, darker than the petals.
        let veins: CGPath
        /// The heart of the flower. Fill it in a contrasting colour.
        let centre: CGPath
    }

    static func blossom(size: CGFloat, petals count: Int = 5) -> Blossom {
        let r = size / 2
        let petals = CGMutablePath()
        let veins = CGMutablePath()
        let width = r * 2 * .pi * 0.5 / CGFloat(max(count, 3)) * 1.04
        for index in 0..<max(count, 3) {
            let turn = CGAffineTransform(rotationAngle: CGFloat(index) / CGFloat(max(count, 3)) * 2 * .pi)
            petals.addEllipse(in: CGRect(x: -width / 2, y: -r, width: width, height: r * 0.88), transform: turn)
            veins.move(to: CGPoint(x: 0, y: -r * 0.3).applying(turn))
            veins.addLine(to: CGPoint(x: 0, y: -r * 0.8).applying(turn))
        }
        let centre = CGMutablePath()
        centre.addEllipse(in: CGRect(x: -r * 0.2, y: -r * 0.2, width: r * 0.4, height: r * 0.4))
        return Blossom(petals: petals, veins: veins, centre: centre)
    }

    /// A slim pointed leaf from the origin to (0, -`length`).
    static func slimLeaf(length: CGFloat, width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let tip = CGPoint(x: 0, y: -length)
        path.move(to: .zero)
        path.addQuadCurve(to: tip, control: CGPoint(x: width, y: -length * 0.45))
        path.addQuadCurve(to: .zero, control: CGPoint(x: -width, y: -length * 0.45))
        path.closeSubpath()
        return path
    }

    /// A single falling petal, `length` long, centred on the origin, tip up.
    static func petal(length: CGFloat) -> CGPath {
        let h = length / 2
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: -h))
        path.addQuadCurve(to: CGPoint(x: 0, y: h), control: CGPoint(x: h * 1.15, y: -h * 0.1))
        path.addQuadCurve(to: CGPoint(x: 0, y: -h), control: CGPoint(x: -h * 1.15, y: -h * 0.1))
        path.closeSubpath()
        return path
    }

    /// A flowering stem rising from the origin, bowed a little, with leaves in turn along it.
    struct Sprig {
        /// Stroke it in the leaf colour.
        let stem: CGPath
        /// Fill with the leaf colour.
        let leaves: CGPath
        /// Where the flower sits, at the stem's top.
        let tip: CGPoint
        /// Where a smaller flower or bud sits, a little down the stem.
        let side: CGPoint
    }

    static func sprig(length: CGFloat) -> Sprig {
        let end = CGPoint(x: length * 0.16, y: -length)
        let control = CGPoint(x: -length * 0.12, y: -length * 0.55)
        func point(_ t: CGFloat) -> CGPoint {
            let u = 1 - t
            return CGPoint(x: 2 * u * t * control.x + t * t * end.x, y: 2 * u * t * control.y + t * t * end.y)
        }
        func heading(_ t: CGFloat) -> CGFloat {
            let dx = 2 * (1 - t) * control.x + 2 * t * (end.x - control.x)
            let dy = 2 * (1 - t) * control.y + 2 * t * (end.y - control.y)
            return atan2(dx, -dy)
        }
        let stem = CGMutablePath()
        stem.move(to: .zero)
        stem.addQuadCurve(to: end, control: control)
        let leaves = CGMutablePath()
        for (index, t) in [CGFloat(0.28), 0.46, 0.64].enumerated() {
            let side: CGFloat = index.isMultiple(of: 2) ? 1 : -1
            let turn = CGAffineTransform(translationX: point(t).x, y: point(t).y).rotated(by: heading(t) + side * 0.95)
            leaves.addPath(slimLeaf(length: length * 0.3, width: length * 0.06), transform: turn)
        }
        return Sprig(stem: stem, leaves: leaves, tip: end, side: point(0.8))
    }

    // MARK: Candle

    /// A taper in a gold holder standing on the origin, `height` tall in all, flame included.
    struct Candle {
        let holder: CGPath
        let wax: CGPath
        /// A teardrop on the wick, which tops out at `height`. Fill it warm.
        let flame: CGPath
        /// Where the flame sits, for its glow.
        let flameCentre: CGPoint
    }

    static func candle(height h: CGFloat) -> Candle {
        let holder = CGMutablePath()
        holder.move(to: CGPoint(x: -0.14 * h, y: 0))
        holder.addLine(to: CGPoint(x: 0.14 * h, y: 0))
        holder.addQuadCurve(to: CGPoint(x: 0.03 * h, y: -0.09 * h), control: CGPoint(x: 0.03 * h, y: -0.02 * h))
        holder.addLine(to: CGPoint(x: 0.03 * h, y: -0.17 * h))
        holder.addQuadCurve(to: CGPoint(x: 0.07 * h, y: -0.27 * h), control: CGPoint(x: 0.03 * h, y: -0.22 * h))
        holder.addLine(to: CGPoint(x: -0.07 * h, y: -0.27 * h))
        holder.addQuadCurve(to: CGPoint(x: -0.03 * h, y: -0.17 * h), control: CGPoint(x: -0.03 * h, y: -0.22 * h))
        holder.addLine(to: CGPoint(x: -0.03 * h, y: -0.09 * h))
        holder.addQuadCurve(to: CGPoint(x: -0.14 * h, y: 0), control: CGPoint(x: -0.03 * h, y: -0.02 * h))
        holder.closeSubpath()
        let waxWidth = 0.075 * h
        let wax = CGPath(rect: CGRect(x: -waxWidth / 2, y: -0.84 * h, width: waxWidth, height: 0.6 * h), transform: nil)
        let base = CGPoint(x: 0, y: -0.845 * h)
        let flame = CGMutablePath()
        flame.move(to: base)
        flame.addQuadCurve(to: CGPoint(x: 0, y: -h), control: CGPoint(x: 0.085 * h, y: base.y - 0.04 * h))
        flame.addQuadCurve(to: base, control: CGPoint(x: -0.085 * h, y: base.y - 0.04 * h))
        flame.closeSubpath()
        return Candle(holder: holder, wax: wax, flame: flame, flameCentre: CGPoint(x: 0, y: -0.91 * h))
    }

    // MARK: Lace

    /// A round lace doily of `radius`, centred on the origin: a disc with scallops all round its rim.
    struct Doily {
        /// Fill with the lace colour.
        let body: CGPath
        /// Little round eyelets between the scallops and the middle. Punch them out of the body.
        let eyelets: CGPath
        /// Fine rings inside the rim. Punch them out as lines.
        let rings: CGPath
    }

    static func doily(radius r: CGFloat, scallops n: Int = 22) -> Doily {
        let count = max(n, 6)
        // The scallops stand out from the disc by a bump each, so the doily's outer edge is `r`.
        let disc = r / (1 + 2 * .pi * 0.56 / CGFloat(count))
        let spacing = 2 * .pi * disc / CGFloat(count)
        let bump = spacing * 0.56
        let body = CGMutablePath()
        body.addEllipse(in: CGRect(x: -disc, y: -disc, width: disc * 2, height: disc * 2))
        let eyelets = CGMutablePath()
        for index in 0..<count {
            let angle = CGFloat(index) / CGFloat(count) * 2 * .pi
            body.addEllipse(in: CGRect(x: cos(angle) * disc - bump, y: sin(angle) * disc - bump, width: bump * 2, height: bump * 2))
            let ring = r * 0.76
            let hole = spacing * 0.16
            eyelets.addEllipse(in: CGRect(x: cos(angle) * ring - hole, y: sin(angle) * ring - hole, width: hole * 2, height: hole * 2))
        }
        let rings = CGMutablePath()
        for fraction in [0.64, 0.46] as [CGFloat] {
            let ring = r * fraction
            rings.addEllipse(in: CGRect(x: -ring, y: -ring, width: ring * 2, height: ring * 2))
        }
        return Doily(body: body, eyelets: eyelets, rings: rings)
    }

    /// A rectangle's outline as a row of little scallops bulging outward by `depth`, the way a lace
    /// edge does. Stroke it.
    static func scallopedBorder(_ rect: CGRect, depth: CGFloat, scallop: CGFloat) -> CGPath {
        let path = CGMutablePath()
        func run(from a: CGPoint, to b: CGPoint, outward: CGPoint) {
            let length = hypot(b.x - a.x, b.y - a.y)
            let count = max(Int((length / scallop).rounded()), 1)
            for index in 0..<count {
                let t0 = CGFloat(index) / CGFloat(count), t1 = CGFloat(index + 1) / CGFloat(count), mid = (t0 + t1) / 2
                let end = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                let control = CGPoint(x: a.x + (b.x - a.x) * mid + outward.x * depth * 2, y: a.y + (b.y - a.y) * mid + outward.y * depth * 2)
                path.addQuadCurve(to: end, control: control)
            }
        }
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        run(from: CGPoint(x: rect.minX, y: rect.minY), to: CGPoint(x: rect.maxX, y: rect.minY), outward: CGPoint(x: 0, y: -1))
        run(from: CGPoint(x: rect.maxX, y: rect.minY), to: CGPoint(x: rect.maxX, y: rect.maxY), outward: CGPoint(x: 1, y: 0))
        run(from: CGPoint(x: rect.maxX, y: rect.maxY), to: CGPoint(x: rect.minX, y: rect.maxY), outward: CGPoint(x: 0, y: 1))
        run(from: CGPoint(x: rect.minX, y: rect.maxY), to: CGPoint(x: rect.minX, y: rect.minY), outward: CGPoint(x: -1, y: 0))
        path.closeSubpath()
        return path
    }
}
