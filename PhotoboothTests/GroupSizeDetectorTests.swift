import CoreGraphics
import Foundation
import Testing
@testable import PhotoboothPOC

/// A counter that reads its answers from a list, the last one repeating.
private final class ScriptedCounter: HumanCounter, @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [Int]
    private(set) var calls = 0
    init(_ counts: [Int]) { self.counts = counts }
    func count(in image: CGImage) async -> Int {
        lock.withLock {
            calls += 1
            return counts.count > 1 ? counts.removeFirst() : (counts.first ?? 0)
        }
    }
}

@MainActor
private final class Clock0 {
    var time = 0.0
    func tick() -> TimeInterval { time += 0.3; return time }
}

private func blankImage(width: Int = 64, height: Int = 48) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.5, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

@MainActor
struct GroupSizeDetectorTests {
    /// Waits (in real time, a few ms at a time) until `condition` holds.
    private func until(_ condition: () -> Bool) async {
        for _ in 0..<400 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func visionCountsNobodyInABlankImage() async {
        let people = await VisionHumanCounter().count(in: blankImage())
        #expect(people == 0)
    }

    @Test func aSteadyCountBecomesTheBucket() async {
        let clock = Clock0()
        let detector = GroupSizeDetector(frame: { blankImage() }, counter: ScriptedCounter([3]), interval: 0.001,
                                         now: { clock.tick() })
        #expect(detector.bucket == nil)
        detector.startSensing()
        await until { detector.samples >= 8 }
        #expect(detector.bucket == .small)
        detector.stopSensing()
    }

    @Test func theCountIsTheLargerOfFacesAndBodies() async {
        let image = blankImage()
        // Overlapping guests: three faces, one body found.
        #expect(await VisionHumanCounter(detect: { _ in PeopleDetections(faces: 3, bodies: 1) }).count(in: image) == 3)
        // Someone turned away: one face, two bodies.
        #expect(await VisionHumanCounter(detect: { _ in PeopleDetections(faces: 1, bodies: 2) }).count(in: image) == 2)
        #expect(await VisionHumanCounter(detect: { _ in PeopleDetections(faces: 0, bodies: 0) }).count(in: image) == 0)
        #expect(PeopleDetections(faces: 4, bodies: 4).count == 4)
    }

    @Test func visionFindsNoFacesOrBodiesInABlankImage() {
        #expect(VisionHumanCounter.detect(blankImage()) == PeopleDetections(faces: 0, bodies: 0))
    }

    @Test func aBriefMissingGuestDoesNotDropTheGroup() async {
        let clock = Clock0()
        // 3 guests, one reading of 1 (someone hidden behind a neighbour), then 3 again. A single 1
        // can never hold for 1.5 s here, however the clock is read.
        let script = Array(repeating: 3, count: 3) + [1] + Array(repeating: 3, count: 20)
        let counter = ScriptedCounter(script)
        let detector = GroupSizeDetector(frame: { blankImage() }, counter: counter, interval: 0.001,
                                         now: { clock.tick() })
        detector.startSensing()
        await until { detector.samples >= 10 }
        #expect(detector.bucket == .small)
        detector.stopSensing()
    }

    @Test func stoppingForgetsTheBucketAndStopsSampling() async {
        let clock = Clock0()
        let counter = ScriptedCounter([1])
        let detector = GroupSizeDetector(frame: { blankImage() }, counter: counter, interval: 0.001, now: { clock.tick() })
        detector.startSensing()
        await until { detector.samples >= 5 }
        detector.stopSensing()
        #expect(!detector.isSensing)
        #expect(detector.bucket == nil)
        let calls = counter.calls
        try? await Task.sleep(for: .milliseconds(60))
        #expect(counter.calls <= calls + 1)
    }

    @Test func noFramesOrNoPermissionLeavesItUnknown() async {
        let clock = Clock0()
        let counter = ScriptedCounter([4])
        let detector = GroupSizeDetector(frame: { nil }, counter: counter, interval: 0.001, now: { clock.tick() })
        detector.startSensing()
        try? await Task.sleep(for: .milliseconds(80))
        #expect(detector.bucket == nil)
        #expect(counter.calls == 0)
        detector.stopSensing()
    }

    @Test func itStaysOffTheSamplerWhenToldTo() async {
        let clock = Clock0()
        let counter = ScriptedCounter([2])
        let detector = GroupSizeDetector(frame: { blankImage() }, counter: counter, canSample: { false },
                                         interval: 0.001, now: { clock.tick() })
        detector.startSensing()
        try? await Task.sleep(for: .milliseconds(80))
        #expect(counter.calls == 0)
        #expect(detector.bucket == nil)
        detector.stopSensing()
    }

    @Test func startingTwiceKeepsOneLoop() async {
        let counter = ScriptedCounter([2])
        let detector = GroupSizeDetector(frame: { blankImage() }, counter: counter, interval: 0.02)
        detector.startSensing()
        detector.startSensing()
        try? await Task.sleep(for: .milliseconds(100))
        detector.stopSensing()
        // One loop at a 20 ms interval takes at most about five readings in 100 ms; two loops would take ten.
        #expect(counter.calls <= 7)
    }
}
