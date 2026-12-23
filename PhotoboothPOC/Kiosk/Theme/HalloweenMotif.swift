import SwiftUI

/// Halloween's edge decoration: a harvest moon with a few bats in the top-left corner, a cobweb
/// with its spider in the bottom-right and two jack-o'-lanterns in the bottom-left. Low fog lies on
/// the ground (`LookGround`) instead, which fills the screen edge to edge. The top-right corner stays quiet for the Status Light and the centre clear for faces.
///
/// `animated` lets the bats bob, slowly (Attract only, never under Reduce
/// Motion or a pinned preview). The countdown never draws a motif, so nothing moves there.
struct HalloweenMotif: View {
    let look: BoothLook
    var animated = false
    @State private var drift = false

    static let moonColor = Color(red: 0.965, green: 0.875, blue: 0.64)
    static let moonCentre = CGPoint(x: 122, y: 122)
    static let moonRadius: CGFloat = 58
    /// The carved face's candlelight.
    static let candle = Color(red: 1, green: 0.84, blue: 0.42)

    var body: some View {
        ZStack {
            Canvas { context, size in
                Self.moon(in: &context, centre: Self.moonCentre, radius: Self.moonRadius, look: look)
                Self.cobweb(in: &context, size: size, look: look)
                Self.pumpkins(in: &context, size: size, look: look)
            }
            Canvas { context, _ in
                Self.bats(in: &context, around: Self.moonCentre, look: look)
            }
            .offset(y: drift ? -7 : 7)
        }
        .onAppear {
            guard animated else { return }
            withAnimation(.easeInOut(duration: 4.5).repeatForever(autoreverses: true)) { drift = true }
        }
    }

    // MARK: Pieces (also drawn by the ground and the Look picker's poster)

    static func moon(in context: inout GraphicsContext, centre: CGPoint, radius r: CGFloat, look: BoothLook) {
        // Kept inside the corner, so the motif's edge (inset on a phone) never cuts it off.
        let halo = min(r * 2.1, centre.x, centre.y)
        context.fill(Path(ellipseIn: CGRect(x: centre.x - halo, y: centre.y - halo, width: halo * 2, height: halo * 2)),
                     with: .radialGradient(Gradient(colors: [moonColor.opacity(0.32), moonColor.opacity(0.08), .clear]),
                                           center: centre, startRadius: r * 0.8, endRadius: halo))
        let disc = Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: r * 2, height: r * 2))
        context.fill(disc, with: .radialGradient(Gradient(colors: [Color(red: 1, green: 0.95, blue: 0.80), moonColor,
                                                                   Color(red: 0.90, green: 0.74, blue: 0.47)]),
                                                 center: CGPoint(x: centre.x - r * 0.3, y: centre.y - r * 0.3),
                                                 startRadius: 0, endRadius: r * 1.5))
        var craters = context
        craters.translateBy(x: centre.x, y: centre.y)
        craters.fill(Path(NightArt.craters(radius: r)), with: .color(Color(red: 0.62, green: 0.48, blue: 0.30).opacity(0.22)))
    }

    /// A small flock leaving the moon to the right, pale like paper cut-outs on the dark; the one
    /// crossing the moon is a dark silhouette against it.
    static func bats(in context: inout GraphicsContext, around moon: CGPoint, look: BoothLook, scale: CGFloat = 1) {
        let flock: [(dx: CGFloat, dy: CGFloat, span: CGFloat, lift: CGFloat, tilt: Double)] = [
            (8, 14, 50, 0.5, -8), (104, -44, 62, -0.3, -12), (168, 14, 42, 0.6, 6), (80, 66, 32, -0.5, -4), (236, -30, 28, 0.2, -16),
        ]
        for (index, bat) in flock.enumerated() {
            var c = context
            c.translateBy(x: moon.x + bat.dx * scale, y: moon.y + bat.dy * scale)
            c.rotate(by: .degrees(bat.tilt))
            let path = Path(NightArt.bat(span: bat.span * scale, lift: bat.lift))
            c.fill(path, with: .color(index == 0 ? look.ground.opacity(0.92) : look.ink.opacity(0.86)))
        }
    }

    /// Low fog: wide soft banks along the bottom edge. Drawn by the ground, which reaches the screen edges.
    static func fog(in context: inout GraphicsContext, size: CGSize, look: BoothLook) {
        var c = context
        c.addFilter(.blur(radius: 34))
        var generator = SeededGenerator(seed: 13)
        for i in 0..<7 {
            let w = size.width * CGFloat.random(in: 0.28...0.46, using: &generator)
            let h = CGFloat.random(in: 70...130, using: &generator)
            let x = size.width * (CGFloat(i) / 6) - w / 2
            let y = size.height - h * CGFloat.random(in: 0.35...0.7, using: &generator)
            c.fill(Path(ellipseIn: CGRect(x: x, y: y, width: w, height: h)),
                   with: .color(look.ink.opacity(.random(in: 0.06...0.11, using: &generator))))
        }
    }

    /// A cobweb in the bottom-right corner, with its spider resting on a thread.
    static func cobweb(in context: inout GraphicsContext, size: CGSize, look: BoothLook) {
        let corner = CGPoint(x: size.width - 14, y: size.height - 14)
        let web = NightArt.cobweb(corner: corner, radius: 240, from: .pi, to: .pi * 1.5)
        context.stroke(Path(web), with: .color(look.ink.opacity(0.34)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        // The spider hangs from the web's third ring on a short line.
        let anchor = CGPoint(x: corner.x - 150, y: corner.y - 118)
        var thread = Path()
        thread.move(to: anchor)
        thread.addLine(to: CGPoint(x: anchor.x, y: anchor.y + 52))
        context.stroke(thread, with: .color(look.ink.opacity(0.5)), lineWidth: 1)
        spider(in: &context, at: CGPoint(x: anchor.x, y: anchor.y + 64), size: 22, color: look.ink.opacity(0.88))
    }

    static func spider(in context: inout GraphicsContext, at centre: CGPoint, size s: CGFloat, color: Color) {
        var c = context
        c.translateBy(x: centre.x, y: centre.y)
        var legs = Path()
        for side in [-1.0, 1.0] {
            for (i, angle) in [-50.0, -18.0, 14.0, 44.0].enumerated() {
                let a = Angle.degrees(angle).radians
                let knee = CGPoint(x: side * s * 0.55 * cos(a) * 1.1, y: s * 0.55 * sin(a) - s * 0.25)
                let foot = CGPoint(x: side * s * (0.95 + Double(i % 2) * 0.1), y: s * 0.55 * sin(a) + s * 0.35)
                legs.move(to: .zero)
                legs.addLine(to: knee)
                legs.addLine(to: foot)
            }
        }
        c.stroke(legs, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        c.fill(Path(ellipseIn: CGRect(x: -s * 0.3, y: -s * 0.15, width: s * 0.6, height: s * 0.7)), with: .color(color))
        c.fill(Path(ellipseIn: CGRect(x: -s * 0.18, y: -s * 0.42, width: s * 0.36, height: s * 0.34)), with: .color(color))
    }

    /// Two jack-o'-lanterns at the left edge, candle-lit from inside. They sit just above the
    /// Attract Screen's "Or try" row, which runs along the foot from the left, and left of the
    /// start button.
    static func pumpkins(in context: inout GraphicsContext, size: CGSize, look: BoothLook) {
        let shelf = size.height - 206
        jackOLantern(in: &context, base: CGPoint(x: 56, y: shelf + 6), width: 70, look: look, grin: false)
        jackOLantern(in: &context, base: CGPoint(x: 128, y: shelf), width: 118, look: look, grin: true)
    }

    static func jackOLantern(in context: inout GraphicsContext, base: CGPoint, width: CGFloat, look: BoothLook, grin: Bool) {
        let pumpkin = NightArt.pumpkin(width: width, grin: grin)
        var c = context
        c.translateBy(x: base.x, y: base.y)
        // Candlelight spilling onto the ground around it.
        // A circle squashed into a pool of light, so the glow fades out before its edge.
        let spill = width * 1.1
        var pool = c
        pool.translateBy(x: 0, y: -width * 0.12)
        pool.scaleBy(x: 1, y: 0.24)
        pool.fill(Path(ellipseIn: CGRect(x: -spill, y: -spill, width: spill * 2, height: spill * 2)),
                  with: .radialGradient(Gradient(colors: [look.accent.opacity(0.34), look.accent.opacity(0.1), .clear]),
                                        center: .zero, startRadius: 0, endRadius: spill))
        let shade = Color(red: 0.70, green: 0.27, blue: 0.04)
        for lobe in pumpkin.lobes {
            c.fill(Path(lobe), with: .linearGradient(Gradient(colors: [look.accent, shade]),
                                                     startPoint: CGPoint(x: -width * 0.2, y: -pumpkin.height),
                                                     endPoint: CGPoint(x: width * 0.2, y: 0)))
        }
        c.stroke(Path(pumpkin.ribs), with: .color(shade.opacity(0.9)), style: StrokeStyle(lineWidth: max(width / 50, 1.5), lineCap: .round))
        c.fill(Path(pumpkin.stem), with: .color(Color(red: 0.36, green: 0.42, blue: 0.20)))
        var face = c
        face.addFilter(.shadow(color: candle.opacity(0.9), radius: width * 0.06))
        face.fill(Path(pumpkin.face), with: .color(candle))
    }
}
