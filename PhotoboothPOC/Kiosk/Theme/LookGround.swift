import SwiftUI

/// The Look's ground: its colour plus a treatment drawn in code. Fill screens that don't show the
/// live preview with this (Review, Making your print, Playback…).
struct LookGround: View {
    @Environment(\.boothLook) private var look
    @Environment(\.guestMetrics) private var metrics
    var body: some View {
        LookGroundView(look: look).boothDesignScaled(metrics)
            .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// `LookGround` for a specific Look (the Look picker draws all four side by side).
struct LookGroundView: View {
    let look: BoothLook

    var body: some View {
        ZStack {
            look.ground
            switch look.groundTreatment {
            case .studioObsidian: studioObsidian
            case .paper: FilmGrain(opacity: 0.025)
            case .candlelitGrain: candlelit
            case .neonMesh: neon
            case .decoSunburst: deco
            case .confettiField: confetti
            case .moonlitNight: moonlit
            case .harvestGlow: harvest
            case .teaTable: teaTable
            case .cottonPaper: cottonPaper
            }
        }
        .drawingGroup()
    }

    /// Clean Studio Obsidian (#141418) ground with whisper-subtle studio falloff (≤ 8% opacity)
    /// so 70–80% of every frame stays calm neutral obsidian and guest photos remain the hero.
    private var studioObsidian: some View {
        ZStack {
            RadialGradient(colors: [look.glow.opacity(0.08), .clear], center: .init(x: 0.88, y: 0.92),
                           startRadius: 0, endRadius: 640)
            RadialGradient(colors: [look.accent.opacity(0.05), .clear], center: .init(x: 0.12, y: 0.08),
                           startRadius: 0, endRadius: 520)
        }
    }

    /// A night sky over low fog: violet at the top, moonlight from the top-left corner (the motif
    /// draws the moon itself), sparse stars and a violet haze rising at the bottom right.
    private var moonlit: some View {
        ZStack {
            LinearGradient(stops: [.init(color: Color(red: 0.17, green: 0.09, blue: 0.27), location: 0),
                                   .init(color: look.ground, location: 0.62)], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [HalloweenMotif.moonColor.opacity(0.16), .clear], center: .init(x: 0.1, y: 0.14),
                           startRadius: 0, endRadius: 420)
            RadialGradient(colors: [look.glow.opacity(0.28), .clear], center: .init(x: 0.85, y: 1), startRadius: 0, endRadius: 560)
            Canvas { context, size in
                var generator = SeededGenerator(seed: 31)
                for _ in 0..<46 {
                    let x = CGFloat.random(in: 0...size.width, using: &generator)
                    let y = CGFloat.random(in: 0...size.height * 0.6, using: &generator)
                    let r = CGFloat.random(in: 0.8...2.2, using: &generator)
                    context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                                 with: .color(look.ink.opacity(.random(in: 0.15...0.5, using: &generator))))
                }
                HalloweenMotif.fog(in: &context, size: size, look: look)
            }
            FilmGrain(opacity: 0.05)
        }
    }

    /// An autumn afternoon: warm rust light from the top, a low mustard sun in the top-right
    /// corner, a deep green of forest floor rising from the bottom left, and a kraft-paper grain.
    /// The leaves are the motif's; nothing on the ground moves.
    private var harvest: some View {
        ZStack {
            LinearGradient(stops: [.init(color: Color(red: 0.36, green: 0.15, blue: 0.06), location: 0),
                                   .init(color: look.ground, location: 0.58)], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [look.accent.opacity(0.22), .clear], center: .init(x: 0.8, y: 0), startRadius: 0, endRadius: 540)
            RadialGradient(colors: [FallMotif.deepGreen.opacity(0.42), .clear], center: .init(x: 0.06, y: 1), startRadius: 0, endRadius: 620)
            RadialGradient(colors: [look.glow.opacity(0.2), .clear], center: .init(x: 0.96, y: 0.96), startRadius: 0, endRadius: 460)
            FilmGrain(opacity: 0.07)
        }
    }

    /// A tea table by candlelight: wine burgundy lit warm from the top-left by amber candles, olive moss
    /// rising from the bottom-right where the doily lies, a coral blush at the foot and a fine grain.
    /// The flames and petals are the motif's; nothing on the ground moves.
    private var teaTable: some View {
        ZStack {
            LinearGradient(stops: [.init(color: Color(red: 0.33, green: 0.12, blue: 0.17), location: 0),
                                   .init(color: look.ground, location: 0.6)], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [look.accent.opacity(0.2), .clear], center: .init(x: 0.12, y: 0.02), startRadius: 0, endRadius: 560)
            RadialGradient(colors: [TeaMotif.moss.opacity(0.5), .clear], center: .init(x: 0.98, y: 1), startRadius: 0, endRadius: 640)
            RadialGradient(colors: [look.glow.opacity(0.16), .clear], center: .init(x: 0.04, y: 0.96), startRadius: 0, endRadius: 460)
            FilmGrain(opacity: 0.06)
        }
    }

    /// Warm cotton stationery paper: soft ivory lit gently from the top-left, a whisper of
    /// periwinkle-lavender haze at the bottom-right, and sparse seeded archival paper flecks
    /// echoing the swash calligraphy specimen paper.
    private var cottonPaper: some View {
        ZStack {
            RadialGradient(colors: [Color.white.opacity(0.45), .clear], center: .init(x: 0.14, y: 0.08),
                           startRadius: 0, endRadius: 560)
            RadialGradient(colors: [Color(red: 0.863, green: 0.847, blue: 0.925).opacity(0.32), .clear],
                           center: .init(x: 0.92, y: 0.94), startRadius: 0, endRadius: 580)
            Canvas { context, size in
                var generator = SeededGenerator(seed: 1219)
                for _ in 0..<190 {
                    let x = CGFloat.random(in: 0...size.width, using: &generator)
                    let y = CGFloat.random(in: 0...size.height, using: &generator)
                    let r = CGFloat.random(in: 0.55...1.35, using: &generator)
                    let alpha = Double.random(in: 0.06...0.14, using: &generator)
                    let rect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 1.65)
                    context.fill(Path(ellipseIn: rect), with: .color(look.ink.opacity(alpha)))
                }
            }
        }
    }

    private var candlelit: some View {
        ZStack {
            RadialGradient(colors: [look.glow.opacity(0.55), .clear], center: .init(x: 0.18, y: 0.12), startRadius: 0, endRadius: 520)
            RadialGradient(colors: [look.accent.opacity(0.22), .clear], center: .init(x: 0.86, y: 0.92), startRadius: 0, endRadius: 480)
            Canvas { context, size in
                // Soft bokeh discs, like fairy lights out of focus.
                var generator = SeededGenerator(seed: 11)
                for _ in 0..<16 {
                    let r = CGFloat.random(in: 22...64, using: &generator)
                    let x = CGFloat.random(in: 0...size.width, using: &generator)
                    let y = CGFloat.random(in: 0...size.height * 0.55, using: &generator)
                    context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                                 with: .color(look.accent.opacity(.random(in: 0.04...0.10, using: &generator))))
                }
            }
            FilmGrain(opacity: 0.09)
        }
    }

    private var neon: some View {
        ZStack {
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.55, 0.45], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ], colors: [
                look.ground, Color(red: 0.30, green: 0.05, blue: 0.45), look.ground,
                Color(red: 0.08, green: 0.14, blue: 0.40), look.accent.opacity(0.55), Color(red: 0.05, green: 0.35, blue: 0.50),
                look.ground, Color(red: 0.35, green: 0.04, blue: 0.40), look.ground,
            ])
            Canvas { context, size in
                // Laser lines sweeping up from the floor.
                for i in 0..<9 {
                    var p = Path()
                    p.move(to: CGPoint(x: size.width * 0.5, y: size.height * 1.05))
                    p.addLine(to: CGPoint(x: size.width * (CGFloat(i) / 8 * 1.4 - 0.2), y: -10))
                    context.stroke(p, with: .color((i % 2 == 0 ? look.glow : look.accent).opacity(0.13)), lineWidth: 3)
                }
            }
        }
    }

    private var deco: some View {
        ZStack {
            Canvas { context, size in
                // Sunburst fanning from the bottom centre.
                let origin = CGPoint(x: size.width / 2, y: size.height * 1.02)
                let reach = hypot(size.width, size.height)
                let rays = 36
                for i in 0..<rays {
                    let a = Double.pi * (1.06 + 0.88 * Double(i) / Double(rays - 1))
                    var p = Path()
                    p.move(to: origin)
                    p.addLine(to: CGPoint(x: origin.x + cos(a) * reach, y: origin.y + sin(a) * reach))
                    context.stroke(p, with: .color(look.accent.opacity(i % 2 == 0 ? 0.20 : 0.08)), lineWidth: i % 2 == 0 ? 2 : 1)
                }
                for ring in [0.16, 0.26, 0.38] {
                    let r = size.height * ring
                    var arc = Path()
                    arc.addArc(center: origin, radius: r, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
                    context.stroke(arc, with: .color(look.accent.opacity(0.4)), lineWidth: 2)
                }
            }
            RadialGradient(colors: [.clear, .black.opacity(0.55)], center: .center, startRadius: 280, endRadius: 760)
            FilmGrain(opacity: 0.05)
        }
    }

    private var confetti: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.19, green: 0.09, blue: 0.48), look.ground], startPoint: .topLeading, endPoint: .bottomTrailing)
            Canvas { context, size in
                var generator = SeededGenerator(seed: 42)
                let palette = [look.accent, look.glow, look.spark, Color(red: 0.62, green: 0.50, blue: 1), .white]
                for i in 0..<46 {
                    let x = CGFloat.random(in: 0...size.width, using: &generator)
                    let y = CGFloat.random(in: 0...size.height, using: &generator)
                    let s = CGFloat.random(in: 16...46, using: &generator)
                    let color = palette[i % palette.count].opacity(0.55)
                    var c = context
                    c.translateBy(x: x, y: y)
                    c.rotate(by: .degrees(.random(in: 0...360, using: &generator)))
                    switch i % 4 {
                    case 0: c.fill(Path(ellipseIn: CGRect(x: -s / 2, y: -s / 2, width: s, height: s)), with: .color(color))
                    case 1: c.fill(Path(roundedRect: CGRect(x: -s / 2, y: -s / 5, width: s, height: s * 0.4), cornerRadius: s * 0.2), with: .color(color))
                    case 2:
                        var t = Path()
                        t.move(to: CGPoint(x: 0, y: -s / 2)); t.addLine(to: CGPoint(x: s / 2, y: s / 2)); t.addLine(to: CGPoint(x: -s / 2, y: s / 2)); t.closeSubpath()
                        c.fill(t, with: .color(color))
                    default:
                        var z = Path()
                        z.move(to: CGPoint(x: -s / 2, y: 0))
                        for k in 0..<4 { z.addLine(to: CGPoint(x: -s / 2 + s * CGFloat(k + 1) / 4, y: k % 2 == 0 ? -s / 5 : s / 5)) }
                        c.stroke(z, with: .color(color), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                    }
                }
            }
        }
    }
}

/// Deterministic generator so grain, bokeh and confetti land in the same places on every redraw.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
}

/// A tiled noise image, built once.
struct FilmGrain: View {
    var opacity: Double
    private static let tile: UIImage = {
        let side = 256
        var generator = SeededGenerator(seed: 7)
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for i in 0..<(side * side) {
            let v = UInt8.random(in: 0...255, using: &generator)
            pixels[i * 4] = v; pixels[i * 4 + 1] = v; pixels[i * 4 + 2] = v
            pixels[i * 4 + 3] = 255
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return UIImage(cgImage: image)
    }()

    var body: some View {
        Image(uiImage: Self.tile).resizable(resizingMode: .tile)
            .blendMode(.overlay).opacity(opacity)
            .allowsHitTesting(false)
    }
}

// MARK: Motif

/// The Look's decoration around the edge of a hero screen. Keeps the top-right corner (Status Light) quiet.
struct LookMotif: View {
    @Environment(\.boothLook) private var look
    @Environment(\.guestMetrics) private var metrics
    /// Lets a Look whose motif has motion (Halloween's bats, Fall's leaves) move. The caller turns it off under Reduce
    /// Motion and on pinned previews.
    var animated = false
    var body: some View {
        LookMotifView(look: look, animated: animated)
            .boothDesignScaled(metrics)
            // On a phone the frame steps in past the Dynamic Island and the rounded corners.
            .padding(.horizontal, metrics.isCompact ? max(metrics.safeArea.leading, metrics.safeArea.trailing) * 0.6 : 0)
            .padding(.vertical, metrics.isCompact ? 4 : 0)
            .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct LookMotifView: View {
    let look: BoothLook
    var animated = false

    var body: some View {
        switch look.motif {
        case .viewfinderFrame: viewfinderFrame
        case .quietRule:
            VStack {
                Spacer()
                Rectangle().fill(look.ink.opacity(0.22)).frame(height: 1)
            }
            .padding(.horizontal, 64).padding(.bottom, 26)
        case .botanical: botanical
        case .neonOutline: neonOutline
        case .decoFrame: decoFrame
        case .confetti: confetti
        case .hauntedNight: HalloweenMotif(look: look, animated: animated)
        case .fallingLeaves: FallMotif(look: look, animated: animated)
        case .wildflowerLace: TeaMotif(look: look, animated: animated)
        case .engravedGarden: ToileMotif(look: look, animated: animated)
        }
    }

    /// Minimal dual-tone viewfinder corner brackets echoing the SnapSpot S monogram: Flash Coral
    /// at the upper-left with a crisp 4-point flash spark, Electric Violet along the lower corners,
    /// leaving the top-right corner completely quiet for the Status Light.
    private var viewfinderFrame: some View {
        SnapSpotViewfinderMotif(look: look, animated: animated)
    }

    private var botanical: some View {
        Canvas { context, size in
            let inset: CGFloat = 26
            let frame = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
            context.stroke(Path(roundedRect: frame, cornerRadius: 6), with: .color(look.accent.opacity(0.55)), lineWidth: 1.5)
            context.stroke(Path(roundedRect: frame.insetBy(dx: 9, dy: 9), cornerRadius: 3), with: .color(look.accent.opacity(0.28)), lineWidth: 1)
            for (corner, angle) in [(CGPoint(x: frame.minX, y: frame.maxY), 0.0), (CGPoint(x: frame.maxX, y: frame.minY + 4), 180.0)] {
                var c = context
                c.translateBy(x: corner.x, y: corner.y)
                c.rotate(by: .degrees(angle))
                Self.sprig(in: &c, color: look.spark.opacity(0.85), accent: look.accent.opacity(0.9))
            }
        }
    }

    /// A curved stem with paired leaves, growing up and to the right from the origin.
    private static func sprig(in c: inout GraphicsContext, color: Color, accent: Color) {
        var stem = Path()
        stem.move(to: CGPoint(x: 0, y: 0))
        stem.addCurve(to: CGPoint(x: 230, y: -200), control1: CGPoint(x: 40, y: -140), control2: CGPoint(x: 150, y: -210))
        c.stroke(stem, with: .color(color), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        for i in 1...7 {
            let t = CGFloat(i) / 8
            let x = 230 * t, y = -200 * pow(t, 0.8)
            for side in [-1.0, 1.0] {
                var leaf = c
                leaf.translateBy(x: x, y: y)
                leaf.rotate(by: .degrees(-40 + side * 55))
                let l: CGFloat = 38 - CGFloat(i) * 2
                leaf.fill(Path(ellipseIn: CGRect(x: 0, y: -l / 5, width: l, height: l / 2.6)), with: .color(color.opacity(0.9)))
            }
        }
        c.fill(Path(ellipseIn: CGRect(x: 222, y: -210, width: 16, height: 16)), with: .color(accent))
    }

    private var neonOutline: some View {
        ZStack {
            neonFrame(look.accent, inset: 26)
            neonFrame(look.glow, inset: 40)
            Canvas { context, size in
                // A glowing zigzag in the bottom-left and a ring in the top-left.
                var zig = Path()
                zig.move(to: CGPoint(x: 60, y: size.height - 80))
                for k in 1...5 { zig.addLine(to: CGPoint(x: 60 + CGFloat(k) * 34, y: size.height - (k % 2 == 0 ? 80 : 120))) }
                context.stroke(zig, with: .color(look.glow), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                context.stroke(Path(ellipseIn: CGRect(x: 70, y: 70, width: 70, height: 70)), with: .color(look.accent), lineWidth: 6)
            }
            .shadow(color: look.glow.opacity(0.9), radius: 10)
        }
    }

    private func neonFrame(_ color: Color, inset: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 40, style: .continuous)
            .strokeBorder(color, lineWidth: 5)
            .padding(inset)
            .shadow(color: color, radius: 12)
            .shadow(color: color.opacity(0.6), radius: 28)
    }

    private var decoFrame: some View {
        Canvas { context, size in
            let outer = CGRect(origin: .zero, size: size).insetBy(dx: 26, dy: 26)
            let cut: CGFloat = 54
            func stepped(_ r: CGRect, _ c: CGFloat) -> Path { ChamferedRectangle(cut: c).path(in: r) }
            context.stroke(stepped(outer, cut), with: .color(look.accent.opacity(0.85)), lineWidth: 2.5)
            context.stroke(stepped(outer.insetBy(dx: 12, dy: 12), cut - 8), with: .color(look.accent.opacity(0.4)), lineWidth: 1)
            // Fan ornaments in the bottom corners.
            for (origin, flip) in [(CGPoint(x: outer.minX, y: outer.maxY), 1.0), (CGPoint(x: outer.maxX, y: outer.maxY), -1.0)] {
                for r in stride(from: 28.0, through: 112.0, by: 28.0) {
                    var arc = Path()
                    let start: Double = flip > 0 ? 270 : 180, end: Double = flip > 0 ? 360 : 270
                    arc.addArc(center: origin, radius: r, startAngle: .degrees(start), endAngle: .degrees(end), clockwise: false)
                    context.stroke(arc, with: .color(look.accent.opacity(0.75)), lineWidth: 2)
                }
            }
        }
    }

    private var confetti: some View {
        Canvas { context, size in
            var generator = SeededGenerator(seed: 5)
            let palette = [look.accent, look.glow, look.spark, .white]
            // Pieces cluster along the left, bottom and right edges; the centre stays clear for faces.
            for i in 0..<34 {
                let edge = i % 3
                let x = edge == 0 ? CGFloat.random(in: 12...110, using: &generator) : edge == 1 ? CGFloat.random(in: 0...size.width, using: &generator) : size.width - CGFloat.random(in: 12...110, using: &generator)
                let y = edge == 1 ? size.height - CGFloat.random(in: 8...90, using: &generator) : CGFloat.random(in: 90...size.height, using: &generator)
                let s = CGFloat.random(in: 22...54, using: &generator)
                var c = context
                c.translateBy(x: x, y: y)
                c.rotate(by: .degrees(.random(in: 0...360, using: &generator)))
                let color = palette[i % palette.count]
                switch i % 4 {
                case 0: c.fill(Path(ellipseIn: CGRect(x: -s / 2, y: -s / 2, width: s, height: s)), with: .color(color))
                case 1: c.fill(Path(roundedRect: CGRect(x: -s / 2, y: -s / 5, width: s, height: s * 0.42), cornerRadius: s * 0.2), with: .color(color))
                case 2: c.stroke(Path(ellipseIn: CGRect(x: -s / 2, y: -s / 2, width: s, height: s)), with: .color(color), lineWidth: 7)
                default:
                    var t = Path()
                    t.move(to: CGPoint(x: 0, y: -s / 2)); t.addLine(to: CGPoint(x: s / 2, y: s / 2)); t.addLine(to: CGPoint(x: -s / 2, y: s / 2)); t.closeSubpath()
                    c.fill(t, with: .color(color))
                }
            }
        }
    }
}
