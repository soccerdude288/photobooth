import SwiftUI

/// A Pose Hint drawn as thick rounded stick figures in the Look's accent, over a soft dark outline
/// so it reads against any preview. `still` draws the hint's key pose (Reduce Motion, previews).
struct StickFigureView: View {
    @Environment(\.boothTheme) private var theme
    let hint: PoseHint
    var still = false

    var body: some View {
        if still {
            canvas(hint.keyPoses)
        } else {
            TimelineView(.animation) { context in
                canvas(hint.poses(at: context.date.timeIntervalSinceReferenceDate))
            }
        }
    }

    private func canvas(_ poses: [StickPose]) -> some View {
        Canvas { context, size in
            let side = size.height
            if hint.hasChorus, let pose = poses.first {
                // Two smaller, fainter figures behind the lead, standing a little further back.
                let small = side * PoseHint.chorusScale
                let lead = (hint.span - 1) / 2 * side
                for center in [lead + side * (0.5 - PoseHint.chorusOffset), lead + side * (0.5 + PoseHint.chorusOffset)] {
                    draw(pose, in: &context, origin: CGPoint(x: center - small / 2, y: side * 0.92 - small),
                         side: small, faint: true)
                }
                draw(pose, in: &context, origin: CGPoint(x: lead, y: 0), side: side)
                return
            }
            for (index, pose) in poses.enumerated() {
                draw(pose, in: &context, origin: CGPoint(x: side * PoseHint.figureSpacing * CGFloat(index), y: 0), side: side)
            }
        }
        .aspectRatio(hint.span, contentMode: .fit)
    }

    /// One figure in a `side`-point square at `origin`.
    private func draw(_ pose: StickPose, in context: inout GraphicsContext, origin: CGPoint, side: CGFloat, faint: Bool = false) {
        let line = side * 0.075
        func at(_ p: CGPoint) -> CGPoint { CGPoint(x: origin.x + p.x * side, y: origin.y + p.y * side) }
        var body = Path()
        body.move(to: at(pose.neck)); body.addLine(to: at(pose.hip))
        body.move(to: at(pose.neck)); body.addLine(to: at(pose.leftElbow)); body.addLine(to: at(pose.leftHand))
        body.move(to: at(pose.neck)); body.addLine(to: at(pose.rightElbow)); body.addLine(to: at(pose.rightHand))
        body.move(to: at(pose.hip)); body.addLine(to: at(pose.leftKnee)); body.addLine(to: at(pose.leftFoot))
        body.move(to: at(pose.hip)); body.addLine(to: at(pose.rightKnee)); body.addLine(to: at(pose.rightFoot))
        let headRadius = side * 0.085
        let headCenter = at(pose.head)
        let head = Path(ellipseIn: CGRect(x: headCenter.x - headRadius, y: headCenter.y - headRadius,
                                          width: headRadius * 2, height: headRadius * 2))
        let round = StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round)
        let outline = StrokeStyle(lineWidth: line * 1.6, lineCap: .round, lineJoin: .round)
        let shadow = Color.black.opacity(faint ? 0.3 : 0.45)
        let ink = faint ? theme.accent.opacity(0.55) : theme.accent
        // Fingers are a little thinner than limbs but still thick enough to read across a room.
        var fingers = Path(), fists = Path()
        StickFigureView.addHand(pose.leftHandShape, at: at(pose.leftHand), from: at(pose.leftElbow), side: side,
                                fingers: &fingers, fists: &fists)
        StickFigureView.addHand(pose.rightHandShape, at: at(pose.rightHand), from: at(pose.rightElbow), side: side,
                                fingers: &fingers, fists: &fists)
        let fingerStyle = StrokeStyle(lineWidth: line * 0.7, lineCap: .round, lineJoin: .round)
        let fingerOutline = StrokeStyle(lineWidth: line * 1.3, lineCap: .round, lineJoin: .round)
        context.stroke(body, with: .color(shadow), style: outline)
        context.stroke(head, with: .color(shadow), style: outline)
        context.stroke(fingers, with: .color(shadow), style: fingerOutline)
        context.stroke(fists, with: .color(shadow), style: fingerOutline)
        context.stroke(body, with: .color(ink), style: round)
        context.stroke(head, with: .color(ink), style: round)
        context.stroke(fingers, with: .color(ink), style: fingerStyle)
        context.fill(fists, with: .color(ink))
        if pose.mouthOpen {
            let r = side * 0.03
            let mouth = Path(ellipseIn: CGRect(x: headCenter.x - r * 0.8, y: headCenter.y + side * 0.012 - r,
                                               width: r * 1.6, height: r * 2))
            context.fill(mouth, with: .color(ink))
        }
    }

    /// The strokes for one hand shape at `hand`, pointing on from `elbow`.
    private static func addHand(_ shape: StickPose.Hand, at hand: CGPoint, from elbow: CGPoint, side: CGFloat,
                                fingers: inout Path, fists: inout Path) {
        let dx = hand.x - elbow.x, dy = hand.y - elbow.y
        let length = max(hypot(dx, dy), 0.0001)
        let along = CGVector(dx: dx / length, dy: dy / length)
        func ray(_ degrees: CGFloat, _ size: CGFloat, from start: CGPoint? = nil) {
            let a = degrees * .pi / 180
            let dir = CGVector(dx: along.dx * cos(a) - along.dy * sin(a), dy: along.dx * sin(a) + along.dy * cos(a))
            let origin = start ?? hand
            fingers.move(to: origin)
            fingers.addLine(to: CGPoint(x: origin.x + dir.dx * size * side, y: origin.y + dir.dy * size * side))
        }
        func upward(_ size: CGFloat, from start: CGPoint) {
            fingers.move(to: start)
            fingers.addLine(to: CGPoint(x: start.x, y: start.y - size * side))
        }
        func fist() {
            let r = side * 0.036
            fists.addEllipse(in: CGRect(x: hand.x - r, y: hand.y - r, width: r * 2, height: r * 2))
        }
        switch shape {
        case .plain:
            break
        case .open:
            for degrees in [-70, -35, 0, 35, 70] as [CGFloat] { ray(degrees, 0.06) }
        case .peace:
            ray(-17, 0.10); ray(17, 0.10)
        case .thumbUp:
            fist()
            upward(0.085, from: hand)
        case .point:
            ray(0, 0.09)
        case .gun:
            ray(0, 0.09)
            upward(0.06, from: hand)
        case .palm:
            fingers.move(to: CGPoint(x: hand.x - along.dy * 0.05 * side, y: hand.y + along.dx * 0.05 * side))
            fingers.addLine(to: CGPoint(x: hand.x + along.dy * 0.05 * side, y: hand.y - along.dx * 0.05 * side))
        }
    }
}

/// Where the hint sits: the upper part of the side with Start over (mid-height, so the hint ends
/// above it), away from the camera cue and the Shot stack. The Status Light's corner is also
/// clear, since the cue or the ring's capsules keep it company on the other side.
struct PoseHintPlacement: ViewModifier {
    @Environment(\.guestMetrics) private var m
    let camera: CameraPlacement
    /// Extra room at the top for a capsule that spans the screen (the GIF explainer, camera below).
    var extraTop: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: camera == .right ? .topLeading : .topTrailing)
            .padding(.top, m.pick(96 + extraTop, compact: m.insets.top + 22))
            .padding(.horizontal, m.pick(40, compact: m.insets.leading))
            .allowsHitTesting(false)
    }
}

extension View {
    func poseHintPlacement(_ camera: CameraPlacement, extraTop: CGFloat = 0) -> some View {
        modifier(PoseHintPlacement(camera: camera, extraTop: extraTop))
    }
}

/// The hint with its caption, sized for the booth or a phone.
struct PoseHintCard: View {
    @Environment(\.boothTheme) private var theme
    @Environment(\.guestMetrics) private var m
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let hint: PoseHint
    /// Previews show one fixed frame.
    var pinned = false
    /// The tallest the figure goes on the booth (smaller where the card has less room above Start over).
    var maxFigureHeight: CGFloat = 160

    var body: some View {
        VStack(spacing: m.pick(10, compact: 4)) {
            StickFigureView(hint: hint, still: reduceMotion || pinned)
                .frame(height: m.pick(min(maxFigureHeight, 230 / hint.span), compact: min(62, 110 / hint.span)))
            Text(hint.title)
                .font(theme.body(27, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(m.isPortrait ? 2 : 1)
                .minimumScaleFactor(m.isPortrait ? 0.6 : 0.7)
                // Never wider than the room beside the ring.
                .frame(maxWidth: m.pick(206, compact: m.isPortrait ? 110 : 126))
                .padding(.horizontal, m.pick(22, compact: m.isPortrait ? 8 : 12))
                .frame(height: m.pick(46, compact: m.isPortrait ? 34 : 26))
                .background(.ultraThinMaterial, in: .capsule)
        }
        .padding(m.pick(8, compact: 4))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Try this: \(hint.title)")
        .accessibilityIdentifier("poseHint")
    }
}
