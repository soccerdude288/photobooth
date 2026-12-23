import SwiftUI

/// Vintage Harvest Tea's edge decoration: a bunch of wildflowers tucked into the top-left corner, two
/// taper candles in gold holders at the left edge above the Attract Screen's "Or try" row, and a lace
/// doily in the bottom-right corner with a glowing votive and a few blossoms on it; a few petals
/// drift down the left and right sides. The top-right corner stays clear for the Status Light and
/// the centre for faces.
///
/// `animated` lets the flames flicker and the petals fall, slowly (Attract only, never under Reduce
/// Motion or a pinned preview); otherwise they hang still where they are at time zero. The countdown
/// never draws a motif.
struct TeaMotif: View {
    let look: BoothLook
    var animated = false
    @State private var start = Date()

    static let coral = Color(red: 0.788, green: 0.325, blue: 0.247)
    static let blush = Color(red: 0.89, green: 0.718, blue: 0.643)
    static let amber = Color(red: 0.839, green: 0.639, blue: 0.361)
    static let gold = Color(red: 0.722, green: 0.608, blue: 0.416)
    static let sage = Color(red: 0.478, green: 0.518, blue: 0.388)
    static let moss = Color(red: 0.247, green: 0.29, blue: 0.172)
    static let ivory = Color(red: 0.949, green: 0.922, blue: 0.867)
    static let wine = Color(red: 0.306, green: 0.122, blue: 0.165)
    static let petals = [blush, coral, amber, ivory]

    var body: some View {
        ZStack {
            Canvas { context, size in
                Self.doily(in: &context, size: size, look: look)
                Self.bouquet(in: &context, look: look)
                Self.candles(in: &context, size: size, look: look)
            }
            if animated {
                // No blur or shadow per frame: the live preview runs underneath.
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                    Canvas { context, size in
                        Self.moving(in: &context, size: size, time: timeline.date.timeIntervalSince(start), look: look)
                    }
                }
            } else {
                Canvas { context, size in Self.moving(in: &context, size: size, time: 0, look: look) }
            }
        }
    }

    // MARK: Falling petals

    /// One petal's fall: its lane (a unit x), speed, sway and where in its fall it starts.
    struct FallingPetal: Sendable {
        let colour: Int
        let size: CGFloat
        let lane: CGFloat
        /// Points (design) per second, downwards.
        let speed: CGFloat
        let sway: CGFloat
        let swayPeriod: Double
        /// 0...1: how far through its fall the petal is at time zero.
        let phase: Double
        let tilt: Double
    }

    /// Few and slow: three down the left, three down the right, each taking 25–40 s to cross.
    static let fallingPetals: [FallingPetal] = [
        FallingPetal(colour: 0, size: 30, lane: 0.07, speed: 26, sway: 26, swayPeriod: 6.5, phase: 0.18, tilt: 20),
        FallingPetal(colour: 1, size: 26, lane: 0.19, speed: 21, sway: 34, swayPeriod: 7.8, phase: 0.62, tilt: -30),
        FallingPetal(colour: 2, size: 28, lane: 0.13, speed: 30, sway: 22, swayPeriod: 5.6, phase: 0.92, tilt: 60),
        FallingPetal(colour: 3, size: 30, lane: 0.80, speed: 24, sway: 28, swayPeriod: 7.1, phase: 0.45, tilt: -50),
        FallingPetal(colour: 0, size: 26, lane: 0.86, speed: 28, sway: 20, swayPeriod: 6.2, phase: 0.78, tilt: 10),
        FallingPetal(colour: 1, size: 28, lane: 0.74, speed: 22, sway: 30, swayPeriod: 8.4, phase: 0.08, tilt: 140),
    ]

    /// The Status Light's corner, which no petal enters while it shows.
    static func statusLightZone(in size: CGSize) -> CGRect { CGRect(x: size.width - 220, y: 0, width: 220, height: 220) }

    struct PetalPlacement: Equatable {
        let centre: CGPoint
        let angle: Angle
        let opacity: Double
    }

    /// Where `petal` is `time` seconds into the fall, in a motif of `size`. Petals start above the top
    /// edge and fade in, fade out before the bottom edge (the motif is inset on a phone), and loop.
    /// Right-hand petals stay invisible until they are below the Status Light's corner.
    static func placement(of petal: FallingPetal, at time: Double, in size: CGSize) -> PetalPlacement {
        let margin = petal.size
        let travel = size.height + margin * 2
        let along = (petal.phase * travel + Double(petal.speed) * time).truncatingRemainder(dividingBy: travel)
        let y = -margin + along
        let swing = sin((time / petal.swayPeriod + petal.phase) * 2 * .pi)
        let x = size.width * petal.lane + petal.sway * swing
        let right = petal.lane > 0.5
        let top = right ? statusLightZone(in: size).maxY + petal.size / 2 : -margin / 2
        let fadeIn = min(max((y - top) / (right ? 90 : 110), 0), 1)
        let fadeOut = min(max((size.height - 40 - y) / 120, 0), 1)
        return PetalPlacement(centre: CGPoint(x: x, y: y), angle: .degrees(petal.tilt + 40 * swing), opacity: Double(min(fadeIn, fadeOut)))
    }

    /// The candle flames and the falling petals: everything that moves, at `time` seconds in.
    static func moving(in context: inout GraphicsContext, size: CGSize, time: Double, look: BoothLook) {
        for candle in candleSpecs(in: size) { flame(in: &context, candle: candle, time: time) }
        flame(in: &context, candle: votiveSpec(in: size), time: time)
        for petal in fallingPetals {
            let place = placement(of: petal, at: time, in: size)
            guard place.opacity > 0.01 else { continue }
            var c = context
            c.opacity = place.opacity * 0.9
            c.translateBy(x: place.centre.x, y: place.centre.y)
            c.rotate(by: place.angle)
            let shape = TeaArt.petal(length: petal.size)
            c.fill(Path(shape), with: .color(petals[petal.colour % petals.count]))
            c.stroke(Path(shape), with: .color(look.ground.opacity(0.25)), style: StrokeStyle(lineWidth: 1))
        }
    }

    // MARK: Pieces (also drawn by the Look picker's poster)

    static func drawBlossom(in context: inout GraphicsContext, at centre: CGPoint, size: CGFloat, angle: Angle = .zero,
                            colour: Color, middle: Color, look: BoothLook) {
        let flower = TeaArt.blossom(size: size)
        var c = context
        c.translateBy(x: centre.x, y: centre.y)
        c.rotate(by: angle)
        c.fill(Path(flower.petals), with: .color(colour))
        c.stroke(Path(flower.veins), with: .color(look.ground.opacity(0.3)), style: StrokeStyle(lineWidth: max(size / 60, 0.8), lineCap: .round))
        c.fill(Path(flower.centre), with: .color(middle))
    }

    /// A flowering stem growing from `base` along `angle` (0 is up, clockwise), a bigger flower at its
    /// tip and a smaller one a little way down.
    static func drawSprig(in context: inout GraphicsContext, from base: CGPoint, length: CGFloat, angle: Angle, flower: Color,
                          middle: Color, second: Color, look: BoothLook) {
        let sprig = TeaArt.sprig(length: length)
        var c = context
        c.translateBy(x: base.x, y: base.y)
        c.rotate(by: angle)
        c.stroke(Path(sprig.stem), with: .color(sage), style: StrokeStyle(lineWidth: max(length / 40, 2), lineCap: .round))
        c.fill(Path(sprig.leaves), with: .color(sage))
        drawBlossom(in: &c, at: sprig.side, size: length * 0.16, angle: -angle + .degrees(18), colour: second, middle: amber, look: look)
        drawBlossom(in: &c, at: sprig.tip, size: length * 0.22, angle: -angle, colour: flower, middle: middle, look: look)
    }

    /// Three sprigs fanning out from the top-left corner.
    static func bouquet(in context: inout GraphicsContext, look: BoothLook) {
        let corner = CGPoint(x: -6, y: -6)
        drawSprig(in: &context, from: corner, length: 270, angle: .degrees(104), flower: coral, middle: amber, second: blush, look: look)
        drawSprig(in: &context, from: corner, length: 230, angle: .degrees(135), flower: blush, middle: coral, second: amber, look: look)
        drawSprig(in: &context, from: corner, length: 250, angle: .degrees(166), flower: amber, middle: wine, second: coral, look: look)
    }

    /// Where the left-edge candles stand and how tall they are: just above the Attract Screen's
    /// "Or try" row, which runs along the foot from the left.
    static func candleSpecs(in size: CGSize) -> [CandleSpec] {
        let shelf = size.height - 206
        return [CandleSpec(base: CGPoint(x: 64, y: shelf), height: 128, phase: 0),
                CandleSpec(base: CGPoint(x: 122, y: shelf), height: 96, phase: 1.9)]
    }

    struct CandleSpec: Equatable {
        let base: CGPoint
        let height: CGFloat
        /// Offsets the flicker so the flames don't move in step.
        let phase: Double
    }

    /// The votive on the doily: a glass jar whose flame is drawn with the rest of the moving things.
    static func votiveSpec(in size: CGSize) -> CandleSpec {
        CandleSpec(base: CGPoint(x: size.width - 142, y: size.height - 96), height: 70, phase: 0.9)
    }

    static func candles(in context: inout GraphicsContext, size: CGSize, look: BoothLook) {
        let specs = candleSpecs(in: size)
        for spec in specs {
            let candle = TeaArt.candle(height: spec.height)
            var c = context
            c.translateBy(x: spec.base.x, y: spec.base.y)
            c.fill(Path(candle.wax), with: .linearGradient(Gradient(colors: [ivory, Color(red: 0.84, green: 0.79, blue: 0.7)]),
                                                           startPoint: CGPoint(x: -spec.height * 0.04, y: 0), endPoint: CGPoint(x: spec.height * 0.04, y: 0)))
            c.fill(Path(candle.holder), with: .linearGradient(Gradient(colors: [amber, Color(red: 0.55, green: 0.42, blue: 0.22)]),
                                                              startPoint: CGPoint(x: 0, y: -spec.height * 0.27), endPoint: CGPoint(x: 0, y: 0)))
        }
        // A small spray of wildflowers between the candles.
        drawSprig(in: &context, from: CGPoint(x: 93, y: size.height - 206), length: 72, angle: .degrees(-6), flower: blush, middle: coral,
                  second: amber, look: look)
    }

    /// A flame's glow and teardrop, flickering a little (still at time zero).
    private static func flame(in context: inout GraphicsContext, candle spec: CandleSpec, time: Double) {
        let candle = TeaArt.candle(height: spec.height)
        let wobble = sin(time * 6.2 + spec.phase * 3) * 0.5 + sin(time * 9.7 + spec.phase) * 0.5
        var c = context
        c.translateBy(x: spec.base.x, y: spec.base.y)
        let glow = spec.height * (1.05 + 0.06 * wobble)
        c.fill(Path(ellipseIn: CGRect(x: candle.flameCentre.x - glow, y: candle.flameCentre.y - glow, width: glow * 2, height: glow * 2)),
               with: .radialGradient(Gradient(colors: [amber.opacity(0.5), amber.opacity(0.12), .clear]),
                                     center: candle.flameCentre, startRadius: 0, endRadius: glow))
        c.translateBy(x: candle.flameCentre.x, y: candle.flameCentre.y)
        c.scaleBy(x: 1 + 0.05 * wobble, y: 1 + 0.08 * wobble)
        c.rotate(by: .degrees(2.5 * wobble))
        c.translateBy(x: -candle.flameCentre.x, y: -candle.flameCentre.y)
        c.fill(Path(candle.flame), with: .linearGradient(Gradient(colors: [Color(red: 1, green: 0.96, blue: 0.82), amber]),
                                                         startPoint: CGPoint(x: 0, y: candle.flameCentre.y - spec.height * 0.09),
                                                         endPoint: CGPoint(x: 0, y: candle.flameCentre.y + spec.height * 0.06)))
    }

    /// A lace doily in the bottom-right corner, a glass votive and blossoms on it.
    static func doily(in context: inout GraphicsContext, size: CGSize, look: BoothLook) {
        let radius: CGFloat = 235
        let centre = CGPoint(x: size.width - 18, y: size.height - 8)
        let lace = TeaArt.doily(radius: radius)
        var c = context
        c.translateBy(x: centre.x, y: centre.y)
        c.rotate(by: .degrees(-8))
        // Lace is a tone on the ground, not a white cloth: the layer is drawn whole, then laid on at low strength,
        // so the scallops and the eyelets punched out of them never double up.
        c.opacity = 0.3
        c.drawLayer { layer in
            layer.fill(Path(lace.body), with: .color(ivory))
            layer.blendMode = .destinationOut
            layer.fill(Path(lace.eyelets), with: .color(.black))
            layer.stroke(Path(lace.rings), with: .color(.black), style: StrokeStyle(lineWidth: 2.5))
        }
        // The votive's jar, with a little glow in it.
        let votive = votiveSpec(in: size)
        let jar = CGRect(x: votive.base.x - 38, y: votive.base.y - 56, width: 76, height: 60)
        context.fill(Path(roundedRect: jar, cornerRadius: 26), with: .linearGradient(
            Gradient(colors: [amber.opacity(0.95), Color(red: 0.62, green: 0.4, blue: 0.2).opacity(0.95)]),
            startPoint: CGPoint(x: jar.midX, y: jar.minY), endPoint: CGPoint(x: jar.midX, y: jar.maxY)))
        context.stroke(Path(roundedRect: jar.insetBy(dx: 7, dy: 8), cornerRadius: 20), with: .color(ivory.opacity(0.35)), style: StrokeStyle(lineWidth: 2))
        drawBlossom(in: &context, at: CGPoint(x: size.width - 78, y: size.height - 196), size: 58, angle: .degrees(12), colour: coral, middle: amber, look: look)
        drawBlossom(in: &context, at: CGPoint(x: size.width - 210, y: size.height - 52), size: 48, angle: .degrees(-20), colour: blush, middle: coral, look: look)
        drawSprig(in: &context, from: CGPoint(x: size.width - 36, y: size.height - 24), length: 120, angle: .degrees(-38), flower: amber, middle: wine,
                  second: blush, look: look)
    }
}
