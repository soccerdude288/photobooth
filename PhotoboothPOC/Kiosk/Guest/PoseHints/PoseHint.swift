import CoreGraphics
import Foundation

/// One stick figure's joints, in a unit square (x right, y down).
struct StickPose: Equatable, Sendable {
    var head: CGPoint
    var neck: CGPoint
    var hip: CGPoint
    var leftHand: CGPoint, leftElbow: CGPoint
    var rightHand: CGPoint, rightElbow: CGPoint
    var leftFoot: CGPoint, leftKnee: CGPoint
    var rightFoot: CGPoint, rightKnee: CGPoint

    /// What a hand does, drawn as a few thick strokes at the hand, along the forearm. Plain draws nothing.
    enum Hand: String, Sendable {
        case plain
        /// Fingers spread (jazz hands, waggling at the ears).
        case open
        /// Two fingers in a V.
        case peace
        /// A fist with the thumb straight up.
        case thumbUp
        /// One finger along the forearm.
        case point
        /// A pointing finger with the thumb up (finger guns).
        case gun
        /// A flat hand across the forearm (raise the roof, the robot).
        case palm
    }
    var leftHandShape: Hand = .plain
    var rightHandShape: Hand = .plain
    /// An open "O" mouth (surprised).
    var mouthOpen = false

    /// Standing, arms at the sides. Poses start from this and change what moves.
    static let standing = StickPose(
        head: CGPoint(x: 0.5, y: 0.12), neck: CGPoint(x: 0.5, y: 0.22), hip: CGPoint(x: 0.5, y: 0.55),
        leftHand: CGPoint(x: 0.34, y: 0.58), leftElbow: CGPoint(x: 0.38, y: 0.40),
        rightHand: CGPoint(x: 0.66, y: 0.58), rightElbow: CGPoint(x: 0.62, y: 0.40),
        leftFoot: CGPoint(x: 0.42, y: 0.95), leftKnee: CGPoint(x: 0.44, y: 0.75),
        rightFoot: CGPoint(x: 0.58, y: 0.95), rightKnee: CGPoint(x: 0.56, y: 0.75))

    /// Each joint a fraction `t` of the way to `other`. Hand shapes and the mouth don't blend: they
    /// are the nearer keyframe's.
    func blended(to other: StickPose, _ t: Double) -> StickPose {
        func mix(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        let near = t < 0.5 ? self : other
        return StickPose(head: mix(head, other.head), neck: mix(neck, other.neck), hip: mix(hip, other.hip),
                         leftHand: mix(leftHand, other.leftHand), leftElbow: mix(leftElbow, other.leftElbow),
                         rightHand: mix(rightHand, other.rightHand), rightElbow: mix(rightElbow, other.rightElbow),
                         leftFoot: mix(leftFoot, other.leftFoot), leftKnee: mix(leftKnee, other.leftKnee),
                         rightFoot: mix(rightFoot, other.rightFoot), rightKnee: mix(rightKnee, other.rightKnee),
                         leftHandShape: near.leftHandShape, rightHandShape: near.rightHandShape,
                         mouthOpen: near.mouthOpen)
    }

    /// Every joint, to check a pose stays inside its square.
    var joints: [CGPoint] {
        [head, neck, hip, leftHand, leftElbow, rightHand, rightElbow, leftFoot, leftKnee, rightFoot, rightKnee]
    }
}

/// A short looping stick-figure animation shown during a countdown: a pose to strike (photos) or a
/// move to dance (Boomerang and Stop-motion). Drawn in code, so the set is bundled data.
struct PoseHint: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case pose, dance }
    /// Who it suits. `anyone` hints are a move that works for any number of guests ("everyone do
    /// this") and show while the group size is unknown; `single` ones only for a lone guest; `group`
    /// ones for two or more.
    enum Audience: String, Sendable { case anyone, single, group }

    let id: String
    let kind: Kind
    let audience: Audience
    /// What the caption says, e.g. "Hands up!".
    let title: String
    /// Seconds for one loop. A hint shows for at most the countdown minus its last second, so a
    /// loop reads in about 2 s.
    let loop: TimeInterval
    /// The keyframes, evenly spaced around the loop; each holds one pose per figure (side by side).
    let keyframes: [[StickPose]]
    /// The keyframe that reads best on its own (Reduce Motion, previews).
    let keyIndex: Int

    var figureCount: Int { keyframes.first?.count ?? 1 }

    /// How far apart figures stand, in figure widths: close enough that reaching arms meet the
    /// neighbour's shoulders.
    static let figureSpacing: CGFloat = 0.62

    /// An anyone hint draws its one figure in front of a smaller, fainter figure on each side doing
    /// the same move, so it reads "everyone do this" while the lead figure stays big.
    var hasChorus: Bool { audience == .anyone && figureCount == 1 }

    /// The chorus figures' size against the lead's, and how far each stands from the lead's centre
    /// (in figure heights).
    static let chorusScale: CGFloat = 0.72
    static let chorusOffset: CGFloat = 0.5

    /// The drawing's width in figure heights (a lone figure is 1).
    var span: CGFloat {
        if hasChorus { return 2 * PoseHint.chorusOffset + PoseHint.chorusScale }
        return 1 + PoseHint.figureSpacing * CGFloat(figureCount - 1)
    }

    /// The figures' poses `time` seconds into the loop, easing between keyframes and wrapping from
    /// the last back to the first.
    func poses(at time: TimeInterval) -> [StickPose] {
        guard keyframes.count > 1, loop > 0 else { return keyframes.first ?? [] }
        let phase = (time.truncatingRemainder(dividingBy: loop) + loop).truncatingRemainder(dividingBy: loop) / loop
        let position = phase * Double(keyframes.count)
        let from = min(Int(position), keyframes.count - 1)
        let to = (from + 1) % keyframes.count
        let raw = position - Double(from)
        let eased = raw * raw * (3 - 2 * raw)
        return zip(keyframes[from], keyframes[to]).map { $0.blended(to: $1, eased) }
    }

    /// The still image: the best keyframe.
    var keyPoses: [StickPose] { keyframes[min(max(keyIndex, 0), keyframes.count - 1)] }
}

/// When a hint shows. `remaining` is the countdown's seconds left and never reaches 0 (the Shot
/// fires then), so the last second is `remaining == 1`: nothing moves in it, so eyes stay on the camera.
enum PoseHintRules {
    static func isVisible(enabled: Bool, remaining: Int) -> Bool { enabled && remaining >= 2 }
}
