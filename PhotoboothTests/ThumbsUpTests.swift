import CoreGraphics
import Foundation
import Testing
import Vision
@testable import PhotoboothPOC

/// Nonstop's check-in thumbs-up: the hand shape on joints laid out by hand
/// (Vision's hand-pose model doesn't run in the simulator), and the detector's two-in-a-row rule.
@MainActor
struct ThumbsUpTests {
    typealias Joint = VNHumanHandPoseObservation.JointName

    /// A fist with the thumb straight up, about a tenth of the frame tall (y up, as Vision gives it).
    private var thumbsUp: [Joint: CGPoint] {
        [
            .wrist: CGPoint(x: 0.50, y: 0.30),
            .thumbCMC: CGPoint(x: 0.46, y: 0.33), .thumbMP: CGPoint(x: 0.45, y: 0.38),
            .thumbIP: CGPoint(x: 0.45, y: 0.43), .thumbTip: CGPoint(x: 0.45, y: 0.48),
            .indexMCP: CGPoint(x: 0.47, y: 0.41), .indexTip: CGPoint(x: 0.49, y: 0.38),
            .middleMCP: CGPoint(x: 0.50, y: 0.40), .middleTip: CGPoint(x: 0.51, y: 0.36),
            .ringMCP: CGPoint(x: 0.53, y: 0.39), .ringTip: CGPoint(x: 0.52, y: 0.355),
            .littleMCP: CGPoint(x: 0.55, y: 0.37), .littleTip: CGPoint(x: 0.53, y: 0.34),
        ]
    }

    @Test func aFistWithTheThumbUpCounts() {
        #expect(ThumbsUpShape.matches(thumbsUp))
    }

    @Test func aThumbDownOrSidewaysDoesNot() {
        // Upside down about the wrist: the thumb points at the floor.
        let down = thumbsUp.mapValues { CGPoint(x: $0.x, y: 0.60 - $0.y) }
        #expect(!ThumbsUpShape.matches(down))
        var sideways = thumbsUp
        sideways[.thumbIP] = CGPoint(x: 0.40, y: 0.38)
        sideways[.thumbTip] = CGPoint(x: 0.35, y: 0.38)
        #expect(!ThumbsUpShape.matches(sideways))
    }

    @Test func anOpenHandOrFingerGunsDoNot() {
        var open = thumbsUp
        open[.indexTip] = CGPoint(x: 0.46, y: 0.58)
        open[.middleTip] = CGPoint(x: 0.50, y: 0.60)
        open[.ringTip] = CGPoint(x: 0.54, y: 0.58)
        open[.littleTip] = CGPoint(x: 0.58, y: 0.54)
        #expect(!ThumbsUpShape.matches(open))
        var guns = thumbsUp
        guns[.indexTip] = CGPoint(x: 0.30, y: 0.42)
        #expect(!ThumbsUpShape.matches(guns))
    }

    @Test func aHandItCantSeeWellDoesNotCount() {
        var noThumb = thumbsUp
        noThumb[.thumbTip] = nil
        #expect(!ThumbsUpShape.matches(noThumb))
        var oneFinger = thumbsUp
        for joint in [Joint.middleTip, .ringTip, .littleTip] { oneFinger[joint] = nil }
        #expect(!ThumbsUpShape.matches(oneFinger), "two of the other three fingers must be seen curled")
    }

    /// A 1×1 frame: the detector's `find` is swapped out, so the pixels don't matter.
    private func frame() -> CGImage? {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        return context?.makeImage()
    }

    @Test func twoFramesInARowAreNeeded() async {
        let answers = Answers([true, false, true, true, false])
        let image = frame()
        let detector = ThumbsUpDetector(frame: { image }, find: { _ in answers.next() }, interval: .milliseconds(1))
        await detector.waitForThumbsUp()
        #expect(detector.samples == 4)
    }

    @Test func cancellingStopsTheWatch() async {
        let image = frame()
        let detector = ThumbsUpDetector(frame: { image }, find: { _ in false }, interval: .milliseconds(5))
        let watch = Task { await detector.waitForThumbsUp() }
        try? await Task.sleep(for: .milliseconds(50))
        watch.cancel()
        await watch.value
        #expect(detector.samples > 0)
    }
}

/// Fixed answers for the detector's `find`, in order, then false.
private final class Answers: @unchecked Sendable {
    private var values: [Bool]
    private let lock = NSLock()
    init(_ values: [Bool]) { self.values = values }
    func next() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return values.isEmpty ? false : values.removeFirst()
    }
}
