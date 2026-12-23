import CoreImage
import Foundation
import Testing
@testable import PhotoboothPOC

/// A GIF camera that records each pose burst: when it ran, and the Main Camera's focus calls so far.
@MainActor
final class SpyGifCamera: GifCamera {
    var camera: FakeMainCamera?
    var clock: TestClock?
    /// Called at each burst (before `taken`), so a test can log it next to the flow's sounds.
    var onBurst: () -> Void = {}
    private(set) var burstTimes: [Duration] = []
    private(set) var focusCallsAtBurst: [[Bool]] = []
    private(set) var refocusesAtBurst: [Int] = []
    private let image = PartyScene.image(size: CGSize(width: 320, height: 214), variant: 1)?.cgImage

    /// A Boomerang's frames take their duration on the test clock, as a live source's do.
    func frames(duration: Duration, fps: Double) async -> [CGImage] {
        if let clock { try? await clock.sleep(for: duration) }
        return Array(repeating: image, count: max(1, Int(duration.components.seconds * Int64(fps)))).compactMap { $0 }
    }

    func poseFrame(taken: @MainActor () -> Void) async -> CGImage? {
        burstTimes.append(clock?.elapsed ?? .zero)
        focusCallsAtBurst.append(camera?.focusCalls ?? [])
        refocusesAtBurst.append(camera?.refocusCount ?? 0)
        onBurst()
        taken()
        return image
    }
}

@Suite(.serialized)
@MainActor
struct StopMotionFocusTests {
    @Test func stopMotionHoldsOneHalfPressThroughEveryPose() async {
        let spy = SpyGifCamera()
        let h = FlowHarness(gifCamera: spy) { $0.sessionKinds = .all }
        spy.camera = h.camera
        spy.clock = h.clock
        h.flow.offerGifChoice()
        h.flow.chooseGif(.stopMotion)
        #expect(await h.clock.advance(until: { h.flow.screen == .gifReview }, limit: .seconds(30)))
        #expect(spy.burstTimes.count == 5)
        // Pressed once at "2", never re-pressed or refocused between poses, released after the last.
        #expect(spy.focusCallsAtBurst.allSatisfy { $0 == [true] })
        #expect(spy.refocusesAtBurst.allSatisfy { $0 == 0 })
        #expect(h.camera.refocusCount == 0)
        #expect(h.camera.focusCalls == [true, false])
        // The first pose follows the 3 s countdown; the rest come a pose gap apart.
        #expect(spy.burstTimes.first == .seconds(3))
        let gaps = zip(spy.burstTimes.dropFirst(), spy.burstTimes).map { $0 - $1 }
        #expect(gaps == Array(repeating: SessionFlow.gifPoseGap, count: 4))
        #expect(!SessionFlow.refocusesBetweenGifPoses)
    }
}

/// Synthetic frames for the pose pick: grey 24 px blocks from a hash, so a horizontal shift moves
/// the picture the way a guest moving does, and a splice of two shifts is a torn frame.
@MainActor
struct StopMotionPoseTests {
    private static func block(_ bx: Int, _ by: Int) -> UInt8 {
        var h = UInt32(truncatingIfNeeded: bx &* 73_856_093) ^ UInt32(truncatingIfNeeded: by &* 19_349_663)
        h ^= h >> 13
        h = h &* 0x5bd1_e995
        h ^= h >> 15
        return UInt8(truncatingIfNeeded: h)
    }

    /// `width`×`height` blocks; rows from `tearRow` on are shifted by `bottomShift` instead of `shift`.
    /// `edgeRow` adds a strong horizontal edge (everything below it brighter), as a table or horizon.
    static func frame(width: Int = 960, height: Int = 640, shift: Int, bottomShift: Int? = nil, tearRow: Int = 0,
                      edgeRow: Int? = nil, blur: Double) -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let s = (bottomShift != nil && y >= tearRow) ? bottomShift! : shift
            for x in 0..<width {
                var value = Int(block((x + s) / 24, y / 24)) / 2
                if let edgeRow, y >= edgeRow { value += 120 }
                pixels[y * width + x] = UInt8(min(255, value))
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let sharp = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let image = CIImage(cgImage: sharp)
        let blurred = image.clampedToExtent().applyingGaussianBlur(sigma: blur).cropped(to: image.extent)
        return CIContext().createCGImage(blurred, from: image.extent)!
    }

    /// Five motion-blurred frames of a guest moving right, and one a little sharper (the guest paused)
    /// but torn mid-move.
    private func burstWithTornFrame() -> (burst: [CGImage], torn: CGImage) {
        var burst = (0..<5).map { Self.frame(shift: $0 * 6, blur: 2) }
        let torn = Self.frame(shift: 30, bottomShift: 60, tearRow: 330, blur: 1.4)
        burst.insert(torn, at: 3)
        return (burst, torn)
    }

    @Test func tornFrameGuardRejectsWhatTheLaplacianAlonePicks() throws {
        let (burst, torn) = burstWithTornFrame()
        // The Laplacian alone prefers the torn frame (sharper, plus its seam)...
        #expect(try #require(GifFrames.sharpest(burst)) === torn)
        // ...the guard drops it, and only it.
        let measures = burst.map(GifFrames.measure)
        #expect(GifFrames.tornFrames(measures) == [3])
        let pose = try #require(GifFrames.pose(from: burst))
        #expect(pose !== torn)
        #expect(burst.contains { $0 === pose })
    }

    @Test func guardKeepsCleanFramesWithAStrongHorizontalEdge() throws {
        // A table edge in every frame, and one frame much sharper than the rest: nothing is torn.
        var burst = (0..<5).map { Self.frame(shift: $0 * 6, edgeRow: 300, blur: 2) }
        let sharp = Self.frame(shift: 30, edgeRow: 300, blur: 0.6)
        burst.append(sharp)
        #expect(GifFrames.tornFrames(burst.map(GifFrames.measure)).isEmpty)
        #expect(try #require(GifFrames.pose(from: burst)) === sharp)
    }

    @Test func guardNeedsThreeFramesAndNeverEmptiesTheBurst() throws {
        let torn = Self.frame(shift: 30, bottomShift: 60, tearRow: 330, blur: 0.6)
        let clean = Self.frame(shift: 0, blur: 2)
        #expect(GifFrames.tornFrames([clean, torn].map(GifFrames.measure)).isEmpty)
        #expect(try #require(GifFrames.pose(from: [torn])) === torn)
    }

    @Test func guardIsCheapNextToTheSharpnessScore() throws {
        // A full Capture Card burst: nine trimmed 1620×1080 frames.
        let burst = (0..<9).map { Self.frame(width: 1620, height: 1080, shift: $0 * 6, blur: 2) }
        let clock = ContinuousClock()
        var measures: [GifFrames.Measure?] = []
        let measuring = clock.measure { measures = burst.map(GifFrames.measure) }
        var torn: Set<Int> = []
        let guarding = clock.measure { torn = GifFrames.tornFrames(measures) }
        print("Stop-motion pick: measuring 9 frames \(measuring), torn-frame guard \(guarding)")
        #expect(torn.isEmpty)
        // The guard reuses the measuring pass's grey copy; on its own it's a fraction of it (about 11 %
        // in a Debug build). A ratio, so a loaded machine doesn't fail it.
        #expect(guarding < measuring)
    }

    @Test func posesKeepTheSourceSizeUpTo1280() throws {
        // USB live view (~1024 px) and a Fallback frame under 1280 keep their size; HDMI shrinks to 1280.
        let usb = (0..<3).map { Self.frame(width: 1024, height: 680, shift: $0 * 4, blur: 1) }
        #expect(try #require(GifFrames.pose(from: usb)).width == 1024)
        let small = [Self.frame(width: 800, height: 600, shift: 0, blur: 1)]
        #expect(try #require(GifFrames.pose(from: small)).width == 800)
        let hdmi = (0..<3).map { Self.frame(width: 1620, height: 1080, shift: $0 * 4, blur: 1) }
        let pose = try #require(GifFrames.pose(from: hdmi))
        #expect(pose.width == 1280)
        #expect(abs(pose.height - 853) <= 1)
        #expect(LiveGifCamera.poseWidth == 1280)
        #expect(LiveGifCamera.poseBurst == .milliseconds(300))
    }
}
