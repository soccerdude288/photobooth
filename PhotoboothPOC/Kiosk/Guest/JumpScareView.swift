import SwiftUI

/// The jump scare (`Event.jumpScare`): a gaunt grey face with black sockets, pinprick red eyes and a
/// screaming mouth of jagged teeth fills the screen, lunging in with a jolt, while the sting plays.
/// Startling, not gory: no blood or wounds. Drawn in code (no assets), sized from the screen, so it
/// reads full-screen on an iPad or an iPhone in either orientation. One jolt, no strobing; with
/// Reduce Motion it simply appears. The Countdown shows it from `scareLead` before the last Shot
/// until the flash.
struct JumpScareView: View {
    /// A `-screen` preview: drawn settled and silent.
    let pinned: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = false
    @State private var wash: Double = 0

    var body: some View {
        let still = pinned || reduceMotion
        ZStack {
            Color.black
            RadialGradient(colors: [Color(red: 0.45, green: 0.02, blue: 0.02), .black],
                           center: .center, startRadius: 0, endRadius: 700)
            ScareFace()
                .scaleEffect(still || landed ? 1 : 1.45)
                .keyframeAnimator(initialValue: CGFloat.zero, trigger: landed) { content, x in
                    content.offset(x: x, y: -x / 2)
                } keyframes: { _ in
                    // Runs once, when it lands (never pinned or with Reduce Motion).
                    KeyframeTrack {
                        LinearKeyframe(22, duration: 0.04)
                        LinearKeyframe(-18, duration: 0.05)
                        LinearKeyframe(12, duration: 0.05)
                        LinearKeyframe(-6, duration: 0.05)
                        LinearKeyframe(0, duration: 0.05)
                    }
                }
            RadialGradient(colors: [.clear, .black.opacity(0.85)], center: .center, startRadius: 200, endRadius: 900)
            FilmGrain(opacity: 0.35)
            Color(red: 0.8, green: 0, blue: 0).opacity(wash).blendMode(.multiply)
        }
        .ignoresSafeArea()
        .allowsHitTesting(true)
        .accessibilityElement()
        .accessibilityLabel("Boo!")
        .accessibilityIdentifier("jumpScare")
        .onAppear {
            guard !pinned else { return }
            PhotoSounds.scare()
            guard !reduceMotion else { return }
            wash = 0.6
            withAnimation(.spring(duration: 0.16, bounce: 0.2)) { landed = true }
            withAnimation(.easeOut(duration: 0.3)) { wash = 0 }
        }
    }
}

/// The face itself, in a Canvas. Coordinates are in face units: x and y run -1...1 across the
/// face's width and height, centred a little below the screen's middle.
private struct ScareFace: View {
    var body: some View {
        Canvas { context, size in
            // A close-up: the face fills a landscape screen's height and most of a portrait one's width.
            let height = min(size.height * 0.97, size.width * 1.25)
            let width = height * 0.74
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            func p(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: centre.x + x * width / 2, y: centre.y + y * height / 2)
            }
            func r(_ value: Double) -> CGFloat { value * width / 2 }

            drawHead(&context, p: p, r: r, centre: centre, height: height)
            for side in [-1.0, 1.0] { drawEye(&context, side: side, p: p, r: r) }
            drawNose(&context, p: p, r: r)
            drawMouth(&context, p: p, r: r)
            drawCracks(&context, p: p, r: r)
        }
    }

    private typealias Point = (Double, Double) -> CGPoint
    private typealias Radius = (Double) -> CGFloat

    private func drawHead(_ context: inout GraphicsContext, p: Point, r: Radius, centre: CGPoint, height: CGFloat) {
        var head = Path()
        head.move(to: p(0, -1))
        head.addCurve(to: p(0.96, -0.32), control1: p(0.55, -1), control2: p(0.95, -0.72))
        head.addCurve(to: p(0.62, 0.78), control1: p(0.98, 0.12), control2: p(0.86, 0.5))
        head.addCurve(to: p(0, 1.02), control1: p(0.42, 0.98), control2: p(0.18, 1.02))
        head.addCurve(to: p(-0.62, 0.78), control1: p(-0.18, 1.02), control2: p(-0.42, 0.98))
        head.addCurve(to: p(-0.96, -0.32), control1: p(-0.86, 0.5), control2: p(-0.98, 0.12))
        head.addCurve(to: p(0, -1), control1: p(-0.95, -0.72), control2: p(-0.55, -1))
        head.closeSubpath()

        var glow = context
        glow.addFilter(.shadow(color: Color(red: 0.9, green: 0.1, blue: 0.05).opacity(0.55), radius: r(0.25)))
        glow.fill(head, with: .color(Color(white: 0.55)))
        context.fill(head, with: .radialGradient(
            Gradient(colors: [Color(red: 0.88, green: 0.87, blue: 0.80), Color(red: 0.70, green: 0.70, blue: 0.62),
                              Color(red: 0.38, green: 0.38, blue: 0.33), Color(red: 0.10, green: 0.10, blue: 0.09)]),
            center: p(0, -0.25), startRadius: 0, endRadius: height * 0.62))

        // Hollow temples and cheeks.
        for side in [-1.0, 1.0] {
            for (x, y, rx, ry, depth) in [(0.72, -0.55, 0.28, 0.32, 0.55), (0.55, 0.32, 0.30, 0.34, 0.7)] {
                let rect = CGRect(x: p(side * x, y).x - r(rx), y: p(side * x, y).y - r(ry), width: r(rx) * 2, height: r(ry) * 2)
                context.fill(Path(ellipseIn: rect), with: .radialGradient(
                    Gradient(colors: [.black.opacity(depth), .clear]),
                    center: p(side * x, y), startRadius: 0, endRadius: r(max(rx, ry))))
            }
        }
    }

    private func drawEye(_ context: inout GraphicsContext, side s: Double, p: Point, r: Radius) {
        // A furrowed brow slanting down to the nose.
        var brow = Path()
        brow.move(to: p(s * 0.06, -0.24))
        brow.addQuadCurve(to: p(s * 0.66, -0.50), control: p(s * 0.34, -0.48))
        var browContext = context
        browContext.addFilter(.blur(radius: r(0.03)))
        browContext.stroke(brow, with: .color(.black.opacity(0.75)), style: StrokeStyle(lineWidth: r(0.07), lineCap: .round))

        // A deep, angry socket.
        var socket = Path()
        socket.move(to: p(s * 0.08, -0.14))
        socket.addCurve(to: p(s * 0.66, -0.34), control1: p(s * 0.18, -0.40), control2: p(s * 0.48, -0.46))
        socket.addCurve(to: p(s * 0.08, -0.14), control1: p(s * 0.70, -0.02), control2: p(s * 0.30, 0.10))
        socket.closeSubpath()
        var rim = context
        rim.addFilter(.blur(radius: r(0.05)))
        rim.stroke(socket, with: .color(.black.opacity(0.8)), lineWidth: r(0.09))
        context.fill(socket, with: .radialGradient(Gradient(colors: [.black, .black, Color(white: 0.12)]),
                                                   center: p(s * 0.36, -0.2), startRadius: 0, endRadius: r(0.34)))

        // A pinprick of red light staring straight out.
        let eye = p(s * 0.34, -0.2)
        var glow = context
        glow.addFilter(.blur(radius: r(0.035)))
        for (radius, opacity) in [(0.13, 0.3), (0.075, 0.55), (0.045, 0.9)] {
            glow.fill(Path(ellipseIn: CGRect(x: eye.x - r(radius), y: eye.y - r(radius), width: r(radius) * 2, height: r(radius) * 2)),
                      with: .color(Color(red: 1, green: 0.08, blue: 0.02).opacity(opacity)))
        }
        let core = r(0.022)
        context.fill(Path(ellipseIn: CGRect(x: eye.x - core, y: eye.y - core, width: core * 2, height: core * 2)),
                     with: .color(Color(red: 1, green: 0.9, blue: 0.8)))
    }

    private func drawNose(_ context: inout GraphicsContext, p: Point, r: Radius) {
        for side in [-1.0, 1.0] {
            var slit = Path()
            slit.move(to: p(side * 0.03, 0.06))
            slit.addQuadCurve(to: p(side * 0.10, 0.22), control: p(side * 0.13, 0.10))
            slit.addQuadCurve(to: p(side * 0.03, 0.06), control: p(side * 0.02, 0.18))
            context.fill(slit, with: .color(.black.opacity(0.9)))
        }
    }

    private func drawMouth(_ context: inout GraphicsContext, p: Point, r: Radius) {
        // A scream stretched far down the face.
        let centre = (0.0, 0.62)
        let (rx, ry) = (0.32, 0.29)
        /// A point on the lips; the corners are pulled down into a grimace.
        func edge(_ angle: Double) -> CGPoint {
            p(centre.0 + cos(angle) * rx, centre.1 + sin(angle) * ry + 0.06 * pow(cos(angle), 2))
        }
        var mouth = Path()
        mouth.move(to: edge(0))
        for step in 1...72 { mouth.addLine(to: edge(Double(step) / 72 * 2 * .pi)) }
        mouth.closeSubpath()
        var lips = context
        lips.addFilter(.blur(radius: r(0.04)))
        lips.stroke(mouth, with: .color(.black.opacity(0.85)), lineWidth: r(0.1))
        context.fill(mouth, with: .radialGradient(
            Gradient(colors: [.black, .black, Color(red: 0.32, green: 0.03, blue: 0.03)]),
            center: p(centre.0, centre.1 + 0.05), startRadius: 0, endRadius: r(0.34)))

        // Jagged teeth hanging from the top lip and rising from the bottom one.
        let teeth = Color(red: 0.86, green: 0.82, blue: 0.68)
        let count = 9
        for row in [-1.0, 1.0] {
            for index in 0..<count {
                let from = Double(index) / Double(count), to = Double(index + 1) / Double(count)
                // Upper arc runs from angle π (left) to 2π (right), the lower from π back to 0.
                func angle(_ t: Double) -> Double { row < 0 ? .pi + t * .pi : .pi - t * .pi }
                let left = edge(angle(from)), right = edge(angle(to))
                let mid = edge(angle((from + to) / 2))
                // Longest in the middle; uneven, so they look broken.
                let length = (0.11 + 0.07 * sin(Double(index) * 2.3 + row)) * (0.55 + 0.45 * sin(.pi * (from + to) / 2))
                let tip = CGPoint(x: mid.x + (p(centre.0, centre.1).x - mid.x) * 0.15,
                                  y: mid.y - row * r(length) * 1.6)
                var tooth = Path()
                tooth.move(to: left)
                tooth.addLine(to: tip)
                tooth.addLine(to: right)
                tooth.closeSubpath()
                context.fill(tooth, with: .linearGradient(Gradient(colors: [teeth, teeth.opacity(0.75), Color(red: 0.45, green: 0.40, blue: 0.30)]),
                                                          startPoint: mid, endPoint: tip))
                context.stroke(tooth, with: .color(.black.opacity(0.6)), lineWidth: max(1, r(0.006)))
            }
        }
    }

    private func drawCracks(_ context: inout GraphicsContext, p: Point, r: Radius) {
        let cracks: [[(Double, Double)]] = [
            [(-0.10, -0.98), (-0.05, -0.78), (-0.16, -0.62), (-0.08, -0.44)],
            [(0.52, -0.86), (0.44, -0.70), (0.56, -0.58)],
            [(-0.78, 0.10), (-0.66, 0.22), (-0.72, 0.38), (-0.62, 0.50)],
            [(0.82, 0.02), (0.70, 0.14), (0.76, 0.24)],
        ]
        for crack in cracks {
            var path = Path()
            path.move(to: p(crack[0].0, crack[0].1))
            for point in crack.dropFirst() { path.addLine(to: p(point.0, point.1)) }
            context.stroke(path, with: .color(.black.opacity(0.55)), style: StrokeStyle(lineWidth: r(0.012), lineCap: .round, lineJoin: .round))
        }
    }
}

#Preview {
    JumpScareView(pinned: true)
}
