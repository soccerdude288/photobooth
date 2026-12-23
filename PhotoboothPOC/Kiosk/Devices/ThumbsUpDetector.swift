import CoreGraphics
import Foundation
import Vision

/// Watches the preview for a guest's thumbs-up, only while asked (Nonstop's "Still going?" check-in). Thumbs up is also a Pose hint, so nothing watches during Shots.
@MainActor
protocol ThumbsUpSource: AnyObject {
    /// Returns once a thumbs-up is seen; returns early (seen or not) when the calling task is cancelled.
    func waitForThumbsUp() async
}

/// The shape of a thumbs-up in one hand's joints (Vision's normalised coordinates, y up): the thumb
/// straight up and clear of the fist, the index finger and at least two of the others curled. A thumb
/// pointing down or sideways, an open hand and finger guns (index out) don't count.
enum ThumbsUpShape {
    typealias Joint = VNHumanHandPoseObservation.JointName

    static func matches(_ joints: [Joint: CGPoint]) -> Bool {
        guard let wrist = joints[.wrist], let tip = joints[.thumbTip], let ip = joints[.thumbIP],
              let mp = joints[.thumbMP], let middleMCP = joints[.middleMCP] else { return false }
        let hand = distance(wrist, middleMCP)
        guard hand > 0 else { return false }
        // The thumb points up: tip above IP above MP, within 35° of straight up, and long enough to be out.
        guard tip.y > ip.y, ip.y > mp.y else { return false }
        let dx = tip.x - mp.x, dy = tip.y - mp.y
        guard dy > 0, abs(atan2(dx, dy)) < 35 * .pi / 180, hypot(dx, dy) > 0.45 * hand else { return false }
        // Curled fingers: the tip comes back to about the knuckle's distance from the wrist (an extended
        // finger's tip is about twice as far), and stays below the thumb's tip.
        func curled(_ tipName: Joint, _ mcpName: Joint) -> Bool? {
            guard let fingerTip = joints[tipName], let mcp = joints[mcpName] else { return nil }
            return distance(fingerTip, wrist) < 1.35 * distance(mcp, wrist) && fingerTip.y < tip.y - 0.25 * hand
        }
        guard curled(.indexTip, .indexMCP) == true else { return false }
        let others = [curled(.middleTip, .middleMCP), curled(.ringTip, .ringMCP), curled(.littleTip, .littleMCP)]
        return others.filter { $0 == true }.count >= 2
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    /// Any hand in `image` making the shape. Joints Vision is unsure of (confidence under 0.3) are left
    /// out. A failed request (the simulator has no hand-pose model) finds nothing.
    nonisolated static func find(in image: CGImage) -> Bool {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 6
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil, let hands = request.results else { return false }
        return hands.contains { hand in
            guard let points = try? hand.recognizedPoints(.all) else { return false }
            let joints = points.filter { $0.value.confidence >= 0.3 }.mapValues(\.location)
            return matches(joints)
        }
    }
}

/// The real `ThumbsUpSource`: a frame from the live preview about twice a second, checked off the main
/// actor; two frames in a row with a thumbs-up count (one is often a hand passing by).
@MainActor
final class ThumbsUpDetector: ThumbsUpSource {
    private let frame: @MainActor () async -> CGImage?
    private let find: @Sendable (CGImage) -> Bool
    private let interval: Duration
    private let clock: any Clock<Duration>
    /// Frames checked, for tests and the log.
    private(set) var samples = 0

    /// - Parameters:
    ///   - frame: One upright, unmirrored frame from whichever preview is live; nil if none. Larger than
    ///     the group-size detector's: a hand across the room is small.
    ///   - find: The check on one frame; tests swap in fixed answers.
    init(frame: @escaping @MainActor () async -> CGImage?,
         find: @escaping @Sendable (CGImage) -> Bool = { ThumbsUpShape.find(in: $0) },
         interval: Duration = .milliseconds(500),
         clock: any Clock<Duration> = ContinuousClock()) {
        self.frame = frame
        self.find = find
        self.interval = interval
        self.clock = clock
    }

    func waitForThumbsUp() async {
        var inARow = 0
        while !Task.isCancelled {
            if let image = await frame() {
                samples += 1
                let find = self.find
                let seen = await Task.detached(priority: .utility) { find(image) }.value
                inARow = seen ? inARow + 1 : 0
                if inARow >= 2 { return }
            }
            do { try await clock.sleep(for: interval) } catch { return }
        }
    }
}
