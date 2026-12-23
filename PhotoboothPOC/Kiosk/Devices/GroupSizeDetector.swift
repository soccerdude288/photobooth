import CoreGraphics
import Foundation
import Vision

/// Counts the people in one image.
protocol HumanCounter: Sendable {
    func count(in image: CGImage) async -> Int
}

/// What one frame's detection found: faces and upper bodies, counted separately.
struct PeopleDetections: Equatable, Sendable {
    var faces: Int
    var bodies: Int

    /// The people in frame: the larger of the two. Overlapping guests hide each other's bodies but
    /// rarely their faces, and a guest turned away still has a body, so each covers the other's misses.
    var count: Int { max(faces, bodies) }
}

/// Counts faces (`VNDetectFaceRectanglesRequest`) and upper bodies (`VNDetectHumanRectanglesRequest`;
/// guests at a booth are often cut off at the waist) on the same frame, in one `perform`, off the
/// main actor at utility priority. Nothing found, or both requests failing, counts as 0 ("unsure").
struct VisionHumanCounter: HumanCounter {
    /// The detection itself; tests swap in fixed results.
    var detect: @Sendable (CGImage) -> PeopleDetections = VisionHumanCounter.detect

    func count(in image: CGImage) async -> Int {
        let detect = self.detect
        return await Task.detached(priority: .utility) { detect(image).count }.value
    }

    /// Both requests in one handler, so the frame is prepared once. A request that failed has no
    /// results and counts 0; the other still counts.
    static func detect(_ image: CGImage) -> PeopleDetections {
        let faces = VNDetectFaceRectanglesRequest()
        let bodies = VNDetectHumanRectanglesRequest()
        bodies.upperBodyOnly = true
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([faces, bodies])
        return PeopleDetections(faces: faces.results?.count ?? 0, bodies: bodies.results?.count ?? 0)
    }
}

/// The real `GroupSizeSource`: while a Session with Pose hints runs, it takes a small frame from the
/// preview at most twice a second, counts the people and lets `GroupSizeTracker` steady the answer.
///
/// Frames come from the preview feeds (`LiveGifCamera.countingFrame()`): the Capture Card's
/// always-attached frame output, the front camera's, or the USB live view, prepared off the main
/// actor. Nothing is added to a running capture session. The Capture Card's sampler has one slot,
/// which a GIF's capture also takes, so `canSample` keeps the detector out of the way of it.
///
/// Parked around each Shot (`park()` from `prepareShot()` until the Shot moment ends), so nothing
/// competes with the shutter, the flash and the download. Parked time doesn't
/// count towards the tracker's hold or staleness: the bucket seen before a Shot is still there after it.
@MainActor
final class GroupSizeDetector: GroupSizeSource {
    private var tracker: GroupSizeTracker
    private var task: Task<Void, Never>?
    private let frame: @MainActor () async -> CGImage?
    private let counter: any HumanCounter
    private let canSample: @MainActor () -> Bool
    private let clock: any Clock<Duration>
    private let now: @MainActor () -> TimeInterval
    /// The shortest time from the start of one sample to the start of the next.
    private let interval: TimeInterval
    /// How long to wait before asking `canSample` again when it said no.
    private let idleGap: Duration
    /// When the next sample may start (real time).
    private var nextSampleAt: TimeInterval?
    /// Time spent parked this Session, and when the current park began.
    private var parkedTotal: TimeInterval = 0
    private var parkedSince: TimeInterval?
    private var parkedSignpost: PreviewSignposts.Interval?
    /// How many readings have been taken, for tests and the log.
    private(set) var samples = 0
    private(set) var isSensing = false
    var isParked: Bool { parkedSince != nil }

    /// - Parameters:
    ///   - frame: One small, upright, unmirrored frame from whichever preview is live; nil if none.
    ///   - canSample: False while a screen needs the frame sampler for itself (GIF capture).
    ///   - interval: At least this long between the starts of two samples (2 a second).
    ///   - now: Seconds on `clock`; the default reads the system uptime.
    init(frame: @escaping @MainActor () async -> CGImage?,
         counter: any HumanCounter = VisionHumanCounter(),
         canSample: @escaping @MainActor () -> Bool = { true },
         tracker: GroupSizeTracker = GroupSizeTracker(),
         interval: TimeInterval = 0.5,
         idleGap: Duration = .milliseconds(250),
         clock: any Clock<Duration> = ContinuousClock(),
         now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.frame = frame
        self.counter = counter
        self.canSample = canSample
        self.tracker = tracker
        self.interval = interval
        self.idleGap = idleGap
        self.clock = clock
        self.now = now
    }

    /// Which screens the detector samples on: choice screens, the photo countdowns and the gaps
    /// between Shots (parking keeps it off the Shots themselves), and a GIF countdown until its
    /// last two digits, when the GIF needs the sampler.
    static func samples(on screen: GuestScreen?) -> Bool {
        switch screen {
        // The gaps between Shots too, so the answer doesn't go stale before the next one.
        case .photoChoice, .gifChoice, .countdown, .shotMoment: return true
        case .gifCountdown(let remaining): return remaining >= 2
        default: return false
        }
    }

    var bucket: GroupSizeBucket? { tracker.bucket(at: sensingTime) }

    func startSensing() {
        guard task == nil else { return }
        tracker.reset()
        clearPark()
        nextSampleAt = nil
        isSensing = true
        startLoop()
    }

    func stopSensing() {
        task?.cancel()
        task = nil
        isSensing = false
        clearPark()
        tracker.reset()
    }

    /// A Shot is about to fire: no new samples until `unpark()`. A sample already counting finishes
    /// off the main actor and is dropped.
    func park() {
        guard isSensing, parkedSince == nil else { return }
        parkedSince = now()
        parkedSignpost = PreviewSignposts.beginParked()
        task?.cancel()
        task = nil
    }

    /// The Shot moment is over (or the Shot didn't happen): sample again.
    func unpark() {
        guard let since = parkedSince else { return }
        parkedTotal += max(0, now() - since)
        parkedSince = nil
        PreviewSignposts.end(parkedSignpost)
        parkedSignpost = nil
        if isSensing { startLoop() }
    }

    /// Real time minus the time spent parked; frozen while parked.
    private var sensingTime: TimeInterval { (parkedSince ?? now()) - parkedTotal }

    private func clearPark() {
        PreviewSignposts.end(parkedSignpost)
        parkedSignpost = nil
        parkedSince = nil
        parkedTotal = 0
    }

    private func startLoop() {
        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let pause = self.nextStep() else { return }
                if pause > .zero {
                    try? await self.clock.sleep(for: pause)
                    continue
                }
                await self.sampleOnce()
                // A frame source that answers at once never starves the main actor.
                await Task.yield()
            }
        }
    }

    /// Nil to stop; zero to sample now; otherwise how long to wait first.
    private func nextStep() -> Duration? {
        guard isSensing, !isParked else { return nil }
        if let nextSampleAt {
            let wait = nextSampleAt - now()
            if wait > 0.001 { return .milliseconds(Int((wait * 1000).rounded(.up))) }
        }
        return canSample() ? .zero : idleGap
    }

    private func sampleOnce() async {
        nextSampleAt = now() + interval
        let signpost = PreviewSignposts.beginSample()
        defer { PreviewSignposts.end(signpost) }
        guard let image = await frame() else { return }
        let people = await counter.count(in: image)
        // Stopped, parked, or the Session ended, while counting: the answer is for nobody now.
        guard !Task.isCancelled, isSensing, !isParked else { return }
        tracker.record(count: people, at: sensingTime)
        samples += 1
    }
}
