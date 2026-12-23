import Combine
import CoreGraphics
import Foundation
import Observation
import Testing
import UIKit
@testable import PhotoboothPOC

/// The group-size detector samples at most twice a second and is parked around each
/// Shot; the preview view's feed only changes for what the view draws.
@Suite(.serialized)
@MainActor
struct PreviewLagTests {
    // MARK: Detector cadence and parking

    @Test func theDetectorSamplesAtMostTwiceASecond() async {
        let clock = TestClock()
        let samples = SampleLog()
        let detector = Self.detector(clock: clock) { samples.times.append(clock.elapsed) }
        detector.startSensing()
        await clock.advance(by: .seconds(10))
        detector.stopSensing()
        // 0, 0.5, … 10 s: never two starts closer than half a second, and the loop keeps going.
        #expect(samples.times.count <= 21)
        #expect(samples.times.count >= 15)
        for (earlier, later) in zip(samples.times, samples.times.dropFirst()) {
            #expect(later - earlier >= .milliseconds(500))
        }
    }

    @Test func aParkedDetectorTakesNoSamplesAndCarriesOnAfter() async {
        let clock = TestClock()
        let samples = SampleLog()
        let detector = Self.detector(clock: clock) { samples.times.append(clock.elapsed) }
        detector.startSensing()
        await clock.advance(by: .seconds(1))
        let beforePark = samples.times.count
        #expect(beforePark >= 2)
        detector.park()
        #expect(detector.isParked)
        await clock.advance(by: .seconds(3))
        #expect(samples.times.count == beforePark)
        detector.unpark()
        await clock.advance(by: .seconds(1))
        #expect(samples.times.count > beforePark)
        detector.stopSensing()
    }

    @Test func theBucketSurvivesAParkLongerThanItWouldStayFresh() async {
        let clock = TestClock()
        let detector = Self.detector(clock: clock, people: 1) {}
        detector.startSensing()
        await clock.advance(by: .seconds(1.5))
        #expect(detector.bucket == .single)
        // Longer than GroupSizeTracker.staleAfter (2 s): a Shot's park doesn't make the answer stale.
        detector.park()
        await clock.advance(by: .seconds(3))
        #expect(detector.bucket == .single)
        detector.unpark()
        #expect(detector.bucket == .single)
        detector.stopSensing()
        #expect(detector.bucket == nil)
        #expect(!detector.isParked)
    }

    @Test func stoppingClearsAPark() async {
        let clock = TestClock()
        let samples = SampleLog()
        let detector = Self.detector(clock: clock) { samples.times.append(clock.elapsed) }
        detector.startSensing()
        detector.park()
        detector.stopSensing()
        #expect(!detector.isParked)
        detector.startSensing()
        await clock.advance(by: .seconds(1))
        #expect(!samples.times.isEmpty)
        detector.stopSensing()
    }

    /// The real detector in a Photo Session on fake devices: no sample starts from `prepareShot()`
    /// until the Shot moment ends, sampling comes back for the next countdown, and every Shot's
    /// hint matches the solo guest (the park doesn't let the bucket go stale).
    @Test func theDetectorIsParkedFromPrepareShotUntilTheShotMomentEnds() async throws {
        let h = FlowHarness { $0.poseHints = true; $0.firstShotCountdown = 5; $0.betweenShotsCountdown = 3 }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let flow = h.flow, camera = h.camera
        let samples = SampleLog()
        let detector = GroupSizeDetector(
            frame: {
                let prepared = camera.focusCalls.filter { $0 }.count
                switch flow.screen {
                case .shotMoment(let shot):
                    samples.violations.append("Shot moment \(shot)")
                case .countdown(let shot, let remaining) where prepared >= shot:
                    samples.violations.append("Shot \(shot) at \(remaining), after prepareShot")
                case .countdown(let shot, _):
                    samples.countdownShots.insert(shot)
                default: break
                }
                samples.times.append(h.clock.elapsed)
                return Self.frame
            },
            counter: FixedCounter(people: 1),
            canSample: { [weak flow] in GroupSizeDetector.samples(on: flow?.screen) },
            clock: h.clock,
            now: { h.clock.elapsed / .seconds(1) })
        flow.groupSizeSource = detector
        flow.startPhoto()
        var hints: [Int: PoseHint.Audience] = [:]
        var parkedOnShotMoment = true
        for _ in 0..<240 {
            await h.clock.advance(by: .milliseconds(250))
            if case .countdown(let shot, _) = flow.screen, let hint = flow.currentPoseHint { hints[shot] = hint.audience }
            if case .shotMoment = flow.screen, !detector.isParked { parkedOnShotMoment = false }
            if flow.screen == .review { break }
        }
        #expect(flow.screen == .review)
        let shots = camera.shotsTaken
        #expect(shots >= 2)
        #expect(samples.violations.isEmpty, "\(samples.violations)")
        #expect(parkedOnShotMoment)
        // Unparked after each Shot moment: the later countdowns are sampled too.
        #expect(samples.countdownShots.contains(2))
        for (earlier, later) in zip(samples.times, samples.times.dropFirst()) {
            #expect(later - earlier >= .milliseconds(500))
        }
        for shot in 1...shots { #expect(hints[shot] == .single, "Shot \(shot)") }
    }

    /// The camera drops after `prepareShot()`, so the Shot never fires: the retried countdown samples again.
    @Test func aShotThatDoesNotFireUnparksForTheRetriedCountdown() async {
        let h = FlowHarness { $0.poseHints = true; $0.firstShotCountdown = 3 }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let source = FakeGroupSizeSource(bucket: .small)
        h.flow.groupSizeSource = source
        h.flow.startPhoto()
        var dropped = false, parkedWhileDropped = false, sawHangOn = false
        var retried = false, parkedOnTheRetry = false
        for _ in 0..<120 {
            await h.clock.advance(by: .milliseconds(250))
            let prepared = h.camera.focusCalls.filter { $0 }.count
            if !dropped, prepared == 1, case .countdown(1, _) = h.flow.screen {
                dropped = true
                parkedWhileDropped = source.isParked
                h.camera.connection = .reconnecting
            }
            if dropped, !sawHangOn, h.flow.screen == .hangOn {
                sawHangOn = true
                h.camera.connection = .connected
            }
            if sawHangOn, prepared == 1, case .countdown(1, _) = h.flow.screen {
                retried = true
                if source.isParked { parkedOnTheRetry = true }
            }
            if h.flow.screen == .review { break }
        }
        #expect(dropped && parkedWhileDropped)
        #expect(sawHangOn)
        #expect(retried)
        #expect(!parkedOnTheRetry)
        #expect(source.parkCount >= 2)
        #expect(h.flow.screen == .review)
    }

    // MARK: Preview feed

    @Test func cameraLogAndStatusDoNotChangeThePreviewFeed() async throws {
        let camera = FakePreviewCamera()
        let feed = PreviewFeed(cardName: camera.$deviceName, sessionGeneration: camera.$sessionGeneration,
                               liveView: camera.$liveView, prepare: { $0 })
        var cameraPublished = 0
        let watch = camera.objectWillChange.sink { cameraPublished += 1 }
        defer { watch.cancel() }
        let changed = Flag()
        withObservationTracking {
            _ = (feed.cardName, feed.isCardConnected, feed.sessionGeneration, feed.liveView)
        } onChange: { changed.set() }

        camera.log.append("Shutter: full-press")
        camera.status = "Capturing…"
        camera.isCapturing = true
        camera.lastPhoto = Self.image
        camera.shutterPressedAt = .now
        await Self.settle()

        // The old view observed the whole camera and re-ran for each of these.
        #expect(cameraPublished == 5)
        #expect(!changed.value)
        #expect(feed.liveView == nil)
        #expect(feed.cardName == nil)
        #expect(feed.sessionGeneration == 0)

        // What the view draws does change it.
        let frame = Self.image
        camera.liveView = frame
        #expect(await Self.eventually { feed.liveView === frame })
        #expect(changed.value)
    }

    @Test func theCardAndSessionGenerationAreRepublished() {
        let camera = FakePreviewCamera()
        let feed = PreviewFeed(cardName: camera.$deviceName, sessionGeneration: camera.$sessionGeneration,
                               liveView: camera.$liveView, prepare: { $0 })
        camera.deviceName = "USB3 Video"
        camera.sessionGeneration = 2
        #expect(feed.isCardConnected)
        #expect(feed.cardName == "USB3 Video")
        #expect(feed.sessionGeneration == 2)
        camera.deviceName = nil
        #expect(!feed.isCardConnected)
    }

    @Test func onlyTheNewestLiveViewFrameIsDecodedAndShown() async throws {
        let camera = FakePreviewCamera()
        let decoded = ImageLog()
        let feed = PreviewFeed(cardName: camera.$deviceName, sessionGeneration: camera.$sessionGeneration,
                               liveView: camera.$liveView, prepare: { image in
                                   decoded.append(image)
                                   try? await Task.sleep(for: .milliseconds(50))
                                   return image
                               })
        let a = Self.image, b = Self.image, c = Self.image
        camera.liveView = a
        #expect(await Self.eventually { decoded.images.count == 1 })
        // Both arrive while a is decoding.
        camera.liveView = b
        camera.liveView = c
        #expect(await Self.eventually { feed.liveView === c })
        // b was replaced by c before its turn: never decoded, never shown.
        #expect(decoded.images.count == 2)
        #expect(decoded.images.first === a)
        #expect(decoded.images.last === c)
    }

    @Test func aFrameDecodedAfterTheLiveViewWentAwayIsDropped() async throws {
        let camera = FakePreviewCamera()
        let feed = PreviewFeed(cardName: camera.$deviceName, sessionGeneration: camera.$sessionGeneration,
                               liveView: camera.$liveView, prepare: { image in
                                   try? await Task.sleep(for: .milliseconds(50))
                                   return image
                               })
        camera.liveView = Self.image
        camera.liveView = nil
        try await Task.sleep(for: .milliseconds(200))
        #expect(feed.liveView == nil)
    }

    @Test func theDefaultPreparationDecodesAJPEGFrame() async throws {
        let camera = FakePreviewCamera()
        let feed = PreviewFeed(cardName: camera.$deviceName, sessionGeneration: camera.$sessionGeneration,
                               liveView: camera.$liveView)
        let jpeg = try #require(Self.image.jpegData(compressionQuality: 0.8))
        camera.liveView = try #require(UIImage(data: jpeg))
        #expect(await Self.eventually { feed.liveView != nil })
        #expect(feed.liveView?.size == CGSize(width: 64, height: 48))
    }

    @Test func theCountingFrameIsScaledDownOnTheCPU() throws {
        let big = try #require(Self.cgImage(width: 1600, height: 1066))
        let scaled = try #require(LiveGifCamera.scaled(big, maxWidth: 800))
        #expect(scaled.width == 800)
        #expect(scaled.height == 533)
        let small = try #require(Self.cgImage(width: 320, height: 200))
        #expect(LiveGifCamera.scaled(small, maxWidth: 800)?.width == 320)
    }

    @Test func theFirstSampledFrameIsTakenOnceWithATimeout() async throws {
        let early = FirstFrame()
        early.offer(Self.frame)
        early.offer(nil)
        #expect(await early.wait(timeout: .seconds(1)) === Self.frame)

        let late = FirstFrame()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
            late.offer(Self.frame)
            late.offer(nil)
        }
        #expect(await late.wait(timeout: .seconds(2)) === Self.frame)

        let none = FirstFrame()
        #expect(await none.wait(timeout: .milliseconds(50)) == nil)
        none.offer(Self.frame)
    }

    // MARK: Helpers

    private static func detector(clock: TestClock, people: Int = 2,
                                 onFrame: @escaping @MainActor () -> Void) -> GroupSizeDetector {
        GroupSizeDetector(frame: { onFrame(); return frame }, counter: FixedCounter(people: people),
                          clock: clock, now: { clock.elapsed / .seconds(1) })
    }

    private static let frame: CGImage = cgImage(width: 8, height: 8)!

    private static var image: UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 64, height: 48), format: {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return format
        }()).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        }
    }

    private static func cgImage(width: Int, height: Int) -> CGImage? {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.setFillColor(UIColor.gray.cgColor)
        context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context?.makeImage()
    }

    private static func settle() async {
        for _ in 0..<60 { await Task.yield() }
    }

    /// Waits up to 2 s (real time) for `condition`.
    private static func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}

private struct FixedCounter: HumanCounter {
    let people: Int
    func count(in image: CGImage) async -> Int { people }
}

@MainActor
private final class SampleLog {
    var times: [Duration] = []
    var violations: [String] = []
    var countdownShots: Set<Int> = []
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool { lock.withLock { _value } }
    func set() { lock.withLock { _value = true } }
}

private final class ImageLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _images: [UIImage] = []
    var images: [UIImage] { lock.withLock { _images } }
    func append(_ image: UIImage) { lock.withLock { _images.append(image) } }
}

/// Stands in for `CameraController` and `HDMICapture`: everything they publish that the preview
/// view used to observe.
@MainActor
private final class FakePreviewCamera: ObservableObject {
    @Published var log: [String] = []
    @Published var status = "Looking for a camera…"
    @Published var isCapturing = false
    @Published var lastPhoto: UIImage?
    @Published var shutterPressedAt: ContinuousClock.Instant?
    @Published var liveView: UIImage?
    @Published var deviceName: String?
    @Published var sessionGeneration = 0
}
