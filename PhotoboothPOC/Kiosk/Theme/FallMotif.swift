import SwiftUI

/// Fall's edge decoration: a bough of turning leaves reaching in from the top-left corner, two
/// acorns at the left edge above the Attract Screen's "Or try" row, a drift of fallen leaves in the
/// bottom-right corner, and a few leaves falling down the left and right sides. The top-right corner
/// stays clear for the Status Light and the centre for faces.
///
/// `animated` lets the leaves fall, slowly (Attract only, never under Reduce Motion or a pinned
/// preview); otherwise they hang still where they are at time zero. The countdown never draws a motif.
struct FallMotif: View {
    let look: BoothLook
    var animated = false
    @State private var start = Date()

    static let rust = Color(red: 0.71, green: 0.28, blue: 0.12)
    static let orange = Color(red: 0.85, green: 0.47, blue: 0.17)
    static let mustard = Color(red: 0.89, green: 0.66, blue: 0.17)
    static let deepGreen = Color(red: 0.25, green: 0.42, blue: 0.23)
    static let chestnut = Color(red: 0.55, green: 0.27, blue: 0.13)
    static let bark = Color(red: 0.54, green: 0.36, blue: 0.24)
    static let palette = [rust, mustard, orange, deepGreen, chestnut]

    var body: some View {
        ZStack {
            Canvas { context, size in
                Self.bough(in: &context, look: look)
                Self.acorns(in: &context, size: size, look: look)
                Self.drift(in: &context, size: size, look: look)
            }
            if animated {
                // No blur or shadow per frame: the live preview runs underneath.
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                    Canvas { context, size in
                        Self.falling(in: &context, size: size, time: timeline.date.timeIntervalSince(start), look: look)
                    }
                }
            } else {
                Canvas { context, size in Self.falling(in: &context, size: size, time: 0, look: look) }
            }
        }
    }

    // MARK: Falling leaves

    /// One leaf's fall: its lane (a unit x), speed, sway and where in its fall it starts.
    struct FallingLeaf: Sendable {
        let kind: LeafArt.Kind
        let colour: Int
        let size: CGFloat
        let lane: CGFloat
        /// Points (design) per second, downwards.
        let speed: CGFloat
        let sway: CGFloat
        let swayPeriod: Double
        /// 0...1: how far through its fall the leaf is at time zero.
        let phase: Double
        let tilt: Double
    }

    /// Few and slow: three down the left, three down the right, each taking 25–40 s to cross.
    static let fallingLeaves: [FallingLeaf] = [
        FallingLeaf(kind: .maple, colour: 0, size: 46, lane: 0.07, speed: 26, sway: 26, swayPeriod: 6.5, phase: 0.18, tilt: 20),
        FallingLeaf(kind: .aspen, colour: 1, size: 34, lane: 0.19, speed: 21, sway: 34, swayPeriod: 7.8, phase: 0.62, tilt: -30),
        FallingLeaf(kind: .oak, colour: 2, size: 40, lane: 0.13, speed: 30, sway: 22, swayPeriod: 5.6, phase: 0.92, tilt: 60),
        FallingLeaf(kind: .oak, colour: 4, size: 42, lane: 0.80, speed: 24, sway: 28, swayPeriod: 7.1, phase: 0.45, tilt: -50),
        FallingLeaf(kind: .maple, colour: 1, size: 38, lane: 0.86, speed: 28, sway: 20, swayPeriod: 6.2, phase: 0.78, tilt: 10),
        FallingLeaf(kind: .aspen, colour: 3, size: 32, lane: 0.74, speed: 22, sway: 30, swayPeriod: 8.4, phase: 0.08, tilt: 140),
    ]

    /// The Status Light's corner, which no leaf enters while it shows.
    static func statusLightZone(in size: CGSize) -> CGRect { CGRect(x: size.width - 220, y: 0, width: 220, height: 220) }

    struct LeafPlacement: Equatable {
        let centre: CGPoint
        let angle: Angle
        let opacity: Double
    }

    /// Where `leaf` is `time` seconds into the fall, in a motif of `size`. Leaves start above the top
    /// edge and fade in, fade out before the bottom edge (the motif is inset on a phone), and loop.
    /// Right-hand leaves stay invisible until they are below the Status Light's corner.
    static func placement(of leaf: FallingLeaf, at time: Double, in size: CGSize) -> LeafPlacement {
        let margin = leaf.size
        let travel = size.height + margin * 2
        let along = (leaf.phase * travel + Double(leaf.speed) * time).truncatingRemainder(dividingBy: travel)
        let y = -margin + along
        let swing = sin((time / leaf.swayPeriod + leaf.phase) * 2 * .pi)
        let x = size.width * leaf.lane + leaf.sway * swing
        let right = leaf.lane > 0.5
        let top = right ? statusLightZone(in: size).maxY + leaf.size / 2 : -margin / 2
        let fadeIn = min(max((y - top) / (right ? 90 : 110), 0), 1)
        let fadeOut = min(max((size.height - 40 - y) / 120, 0), 1)
        return LeafPlacement(centre: CGPoint(x: x, y: y), angle: .degrees(leaf.tilt + 28 * swing), opacity: Double(min(fadeIn, fadeOut)))
    }

    static func falling(in context: inout GraphicsContext, size: CGSize, time: Double, look: BoothLook) {
        for leaf in fallingLeaves {
            let place = placement(of: leaf, at: time, in: size)
            guard place.opacity > 0.01 else { continue }
            var c = context
            c.opacity = place.opacity * 0.92
            drawLeaf(in: &c, kind: leaf.kind, centre: place.centre, size: leaf.size, angle: place.angle,
                     colour: palette[leaf.colour % palette.count], look: look)
        }
    }

    // MARK: Pieces (also drawn by the Look picker's poster)

    static func drawLeaf(in context: inout GraphicsContext, kind: LeafArt.Kind, centre: CGPoint, size: CGFloat, angle: Angle,
                         colour: Color, look: BoothLook) {
        let leaf = LeafArt.leaf(kind, size: size)
        var c = context
        c.translateBy(x: centre.x, y: centre.y)
        c.rotate(by: angle)
        c.stroke(Path(leaf.stem), with: .color(colour), style: StrokeStyle(lineWidth: max(size / 28, 1.2), lineCap: .round))
        c.fill(Path(leaf.outline), with: .color(colour))
        c.stroke(Path(leaf.veins), with: .color(look.ground.opacity(0.32)), style: StrokeStyle(lineWidth: max(size / 46, 0.8), lineCap: .round))
    }

    /// A leaf hanging from `stalk` (where its stem meets the twig), pointing along `angle` (0 is up).
    private static func hang(in context: inout GraphicsContext, kind: LeafArt.Kind, from stalk: CGPoint, size: CGFloat,
                             angle: Angle, colour: Color, look: BoothLook) {
        let r = size * 0.49
        let centre = CGPoint(x: stalk.x + sin(angle.radians) * r, y: stalk.y - cos(angle.radians) * r)
        drawLeaf(in: &context, kind: kind, centre: centre, size: size, angle: angle, colour: colour, look: look)
    }

    /// A twig reaching in from the left edge near the top, with turning leaves along it.
    static func bough(in context: inout GraphicsContext, look: BoothLook) {
        let start = CGPoint(x: -8, y: 46), c1 = CGPoint(x: 90, y: 40), c2 = CGPoint(x: 150, y: 92), end = CGPoint(x: 230, y: 86)
        var twig = Path()
        twig.move(to: start)
        twig.addCurve(to: end, control1: c1, control2: c2)
        // A short offshoot dipping down.
        twig.move(to: CGPoint(x: 118, y: 66))
        twig.addQuadCurve(to: CGPoint(x: 150, y: 150), control: CGPoint(x: 150, y: 100))
        context.stroke(twig, with: .color(bark), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        func point(_ t: CGFloat) -> CGPoint {
            let u = 1 - t
            return CGPoint(x: u * u * u * start.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * end.x,
                           y: u * u * u * start.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * end.y)
        }
        let leaves: [(t: CGFloat, kind: LeafArt.Kind, size: CGFloat, angle: Double, colour: Color)] = [
            (0.16, .oak, 64, 160, rust), (0.28, .maple, 72, 20, orange), (0.42, .aspen, 50, 200, mustard),
            (0.55, .maple, 66, 150, deepGreen), (0.66, .oak, 54, 40, mustard), (0.8, .maple, 60, 120, rust),
            (1.0, .aspen, 46, 80, orange),
        ]
        for leaf in leaves {
            hang(in: &context, kind: leaf.kind, from: point(leaf.t), size: leaf.size, angle: .degrees(leaf.angle), colour: leaf.colour, look: look)
        }
        hang(in: &context, kind: .maple, from: CGPoint(x: 150, y: 150), size: 58, angle: .degrees(186), colour: chestnut, look: look)
    }

    /// Two acorns and a leaf at the left edge. Like Halloween's pumpkins, they sit just above the
    /// Attract Screen's "Or try" row, which runs along the foot from the left.
    static func acorns(in context: inout GraphicsContext, size: CGSize, look: BoothLook) {
        let shelf = size.height - 206
        drawLeaf(in: &context, kind: .oak, centre: CGPoint(x: 92, y: shelf - 14), size: 70, angle: .degrees(-62), colour: deepGreen, look: look)
        for (x, height, tilt) in [(CGFloat(58), CGFloat(52), -14.0), (CGFloat(112), CGFloat(44), 18.0)] {
            let acorn = LeafArt.acorn(height: height)
            var c = context
            c.translateBy(x: x, y: shelf)
            c.rotate(by: .degrees(tilt))
            c.fill(Path(acorn.nut), with: .linearGradient(Gradient(colors: [Color(red: 0.80, green: 0.52, blue: 0.26), chestnut]),
                                                          startPoint: CGPoint(x: -height * 0.3, y: -height * 0.6), endPoint: CGPoint(x: height * 0.3, y: 0)))
            c.fill(Path(acorn.cap), with: .color(Color(red: 0.42, green: 0.27, blue: 0.16)))
            c.stroke(Path(acorn.stalk), with: .color(Color(red: 0.42, green: 0.27, blue: 0.16)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }
    }

    /// Fallen leaves drifted into the bottom-right corner.
    static func drift(in context: inout GraphicsContext, size: CGSize, look: BoothLook) {
        let pile: [(dx: CGFloat, dy: CGFloat, kind: LeafArt.Kind, size: CGFloat, angle: Double, colour: Color)] = [
            (-210, -30, .maple, 54, 104, mustard), (-150, -22, .oak, 66, -72, rust), (-40, -96, .aspen, 50, 150, orange),
            (-96, -66, .oak, 50, -150, deepGreen), (-62, -30, .maple, 78, 22, orange), (-120, -112, .aspen, 40, 60, chestnut),
            (-28, -170, .maple, 46, -24, rust),
        ]
        for leaf in pile {
            drawLeaf(in: &context, kind: leaf.kind, centre: CGPoint(x: size.width + leaf.dx, y: size.height + leaf.dy), size: leaf.size,
                     angle: .degrees(leaf.angle), colour: leaf.colour, look: look)
        }
    }
}
