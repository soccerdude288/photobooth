import Observation
import SwiftUI

// Fake devices for the simulator, `-fakeDevices` and tests. Each has knobs to simulate failures.
// Timed behaviour (shot download, printing) runs on an injected clock so tests stay deterministic.

/// The fakes `AppEnvironment` built, so Operator Mode / Test Session tooling can flip failure knobs.
@MainActor
struct FakeDevices {
    let camera: FakeMainCamera
    let preview: FakePreviewSource
    let recorder: FakeGuestbookRecorder
    let printer: FakePhotoPrinter

    init(clock: any Clock<Duration> = ContinuousClock()) {
        camera = FakeMainCamera(clock: clock)
        preview = FakePreviewSource()
        recorder = FakeGuestbookRecorder(clock: clock, preview: preview)
        printer = FakePhotoPrinter(clock: clock)
    }
}

// MARK: - Camera

/// Returns generated 6000×4000 party-scene Shots after a simulated download delay.
@Observable
@MainActor
final class FakeMainCamera: MainCamera {
    var connection: CameraConnection = .connected
    var displayName: String? = "ILCE-7M3"
    var batteryPercent: Int? = 82
    var cardShotsRemaining: Int? = 940
    var isOverheating = false
    var dialMode: DialMode? = .manual
    var savesToCard: Bool? = nil
    var singleShotDrive: Bool? = true
    var focusModeName: String? = "AF-C"
    var isFallbackCamera = false
    @ObservationIgnored var shutterLead: Duration = .zero
    @ObservationIgnored var shutterReleaseDelay: Duration = .zero
    /// `prepareShot()` / `cancelPreparedShot()` calls, in order, for tests.
    @ObservationIgnored private(set) var focusCalls: [Bool] = []
    func prepareShot() { focusCalls.append(true) }
    func cancelPreparedShot() { focusCalls.append(false) }
    @ObservationIgnored private(set) var refocusCount = 0
    func refocus() { refocusCount += 1 }

    /// Time from shutter to downloaded Shot.
    @ObservationIgnored var shotDelay: Duration = .milliseconds(1500)
    /// When set, each Shot sends its full-press (S2) this long after `takeShot()` starts (within
    /// `shotDelay`) and `shutterPressed(within:)` reports it. Nil: no moment, like the Fallback Camera.
    @ObservationIgnored var shutterPressDelay: Duration?
    /// Pixel size of generated Shots (tests use a small size).
    @ObservationIgnored var shotSize = CGSize(width: 6000, height: 4000)
    /// Generate Shots off the main actor (tests set false for determinism).
    @ObservationIgnored var rendersInBackground = true
    /// The next `takeShot()` fails although the camera stays connected.
    @ObservationIgnored var failNextShot = false
    private(set) var shotStartTimes: [Duration] = []
    private(set) var cancelledShots = 0

    private(set) var shotsTaken = 0
    private(set) var appliedProfiles: [CameraProfile] = []

    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let elapsed: () -> Duration

    init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
        elapsed = stopwatch(clock)
    }

    /// The camera drops off USB (cable pulled, battery dead).
    func simulateDrop() {
        connection = .gone
        resolvePressWaiters(nil)
    }
    /// The camera is back and ready.
    func simulateReconnect() { connection = .connected }

    func takeShot() async throws -> Shot {
        shotStartTimes.append(elapsed())
        guard connection == .connected else {
            resolvePressWaiters(nil)
            throw KioskError.cameraUnavailable
        }
        do {
            if let pressDelay = shutterPressDelay.map({ min(max($0, .zero), shotDelay) }) {
                try await clock.sleep(for: pressDelay)
                if connection == .connected { resolvePressWaiters(elapsed()) }
                try await clock.sleep(for: shotDelay - pressDelay)
            } else {
                try await clock.sleep(for: shotDelay)
            }
        } catch {
            if error is CancellationError { cancelledShots += 1 }
            throw error
        }
        guard connection == .connected else {
            resolvePressWaiters(nil)
            throw KioskError.cameraUnavailable
        }
        if failNextShot {
            failNextShot = false
            throw KioskError.shotFailed("simulated failure")
        }
        shotsTaken += 1
        let variant = shotsTaken
        let size = shotSize
        let data: Data
        if rendersInBackground {
            data = await Task.detached(priority: .userInitiated) { PartyScene.shotJPEG(size: size, variant: variant) }.value
        } else {
            data = PartyScene.shotJPEG(size: size, variant: variant)
        }
        return Shot(imageData: data)
    }

    func apply(_ profile: CameraProfile) async {
        appliedProfiles.append(profile)
    }

    /// Waiting `shutterPressed(within:)` calls: when each was made, on the clock.
    @ObservationIgnored private var pressWaiters: [UUID: (since: Duration, continuation: CheckedContinuation<Duration?, Never>)] = [:]

    /// The next press after the call (never an earlier Shot's), timed on the injected clock.
    func shutterPressed(within timeout: Duration) async -> Duration? {
        guard shutterPressDelay != nil, connection == .connected, !Task.isCancelled else { return nil }
        let id = UUID()
        let since = elapsed()
        let clock = self.clock
        let timer = Task { [weak self] in
            do { try await clock.sleep(for: timeout) } catch { return }
            self?.resolvePressWaiter(id, nil)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pressWaiters[id] = (since, continuation)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resolvePressWaiter(id, nil) }
        }
    }

    /// Resumes every waiter: with the time from its call to `pressedAt`, or nil.
    private func resolvePressWaiters(_ pressedAt: Duration?) {
        for id in Array(pressWaiters.keys) {
            resolvePressWaiter(id, pressedAt.map { $0 - (pressWaiters[id]?.since ?? .zero) })
        }
    }

    private func resolvePressWaiter(_ id: UUID, _ value: Duration?) {
        pressWaiters.removeValue(forKey: id)?.continuation.resume(returning: value)
    }
}

// MARK: - Preview

/// An animated dark party scene with silhouettes, standing in for the Capture Card / USB live view.
@Observable
@MainActor
final class FakePreviewSource: PreviewSource {
    /// Knob: unplug the Capture Card (preview falls back to USB live view; Guestbook unavailable).
    var isCaptureCardConnected = true
    /// Knob: whether USB live view is available when the Capture Card is down.
    var isUSBLiveViewAvailable = true

    /// Knob: what this preview reports it shows. Nil follows `activeSource`, so simulator screens
    /// frame like the kit does: the Capture Card's 16:9 or the USB live view's 3:2 picture.
    @ObservationIgnored var framingOverride: PreviewFraming?

    init() {}

    var activeSource: PreviewSourceKind {
        if isCaptureCardConnected { return .captureCard }
        return isUSBLiveViewAvailable ? .usbLiveView : .none
    }

    var framing: PreviewFraming? {
        if let framingOverride { return framingOverride }
        switch activeSource {
        case .captureCard: return .captureCard
        case .usbLiveView: return .usbLiveView
        case .fallbackCamera: return .frontCamera
        case .none: return nil
        }
    }

    func makeView() -> AnyView { AnyView(FakePreviewView(source: self)) }
}

private struct FakePreviewView: View {
    let source: FakePreviewSource
    @Environment(\.guestMetrics) private var m

    var body: some View {
        if source.activeSource == .none {
            Color.black
        } else {
            // USB live view is choppier than HDMI; mimic that so the fallback is visible.
            let interval = source.activeSource == .captureCard ? 1.0 / 30 : 1.0 / 8
            // The picture has the real source's shape (16:9 from the Capture Card), aspect-filled, so the
            // frame mask lands on the simulator as it would on the kit.
            Color.black.overlay {
                TimelineView(.animation(minimumInterval: interval)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    Canvas { gc, size in
                        gc.withCGContext { cg in PartyScene.draw(in: cg, size: size, time: t) }
                    }
                }
                .aspectRatio(source.framing?.turned(portrait: m.isPortrait).contentAspect ?? 16.0 / 9.0, contentMode: .fill)
                .scaleEffect(x: -1, y: 1) // mirrored like a selfie camera, per the PreviewSource contract
            }
            .clipped()
        }
    }
}

// MARK: - Guestbook recorder

/// Pretends to record. The message's file is NOT written (no real video); Playback must cope
/// with a missing file.
@Observable
@MainActor
final class FakeGuestbookRecorder: GuestbookRecorder {
    /// Knob: force the recorder unavailable regardless of the Capture Card.
    var isEnabled = true
    /// Knob: false stands for a front-camera recorder, which needs no Capture Card (the simulator
    /// launch sets it, so the Guestbook is offered on iPhone and iPad alike).
    var requiresCaptureCard = true
    private(set) var isRecording = false
    /// Knob: the next `start()` throws.
    @ObservationIgnored var failNextStart = false
    /// Knob: the next `prepare()` throws (the front camera wouldn't start).
    @ObservationIgnored var failNextPrepare = false
    /// What the flow asked for, in order ("prepare", "start", "stop", "finish"), for tests.
    @ObservationIgnored private(set) var calls: [String] = []
    /// Knob: `stop()` writes these bytes as the recording (by default no file is written).
    @ObservationIgnored var recordingData: Data?
    /// Knob: the last Message recorded no sound (Status warns).
    var lastMessageSilent = false

    @ObservationIgnored private weak var preview: FakePreviewSource?
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var elapsed: (() -> Duration)?

    init(clock: any Clock<Duration> = ContinuousClock(), preview: FakePreviewSource? = nil) {
        self.clock = clock
        self.preview = preview
    }

    var isAvailable: Bool { isEnabled && (!requiresCaptureCard || (preview?.isCaptureCardConnected ?? true)) }

    func prepare() async throws {
        calls.append("prepare")
        if failNextPrepare {
            failNextPrepare = false
            throw KioskError.recorderUnavailable
        }
    }

    func finishSession() { calls.append("finish") }

    func start() async throws {
        calls.append("start")
        guard isAvailable else { throw KioskError.recorderUnavailable }
        if failNextStart {
            failNextStart = false
            throw KioskError.recorderUnavailable
        }
        elapsed = stopwatch(clock)
        isRecording = true
    }

    func stop() async throws -> GuestbookMessage {
        calls.append("stop")
        guard isRecording, let elapsed else { throw KioskError.notRecording }
        isRecording = false
        self.elapsed = nil
        let duration = elapsed()
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("guestbook-\(UUID().uuidString).mov")
        if let recordingData { try recordingData.write(to: url) }
        return GuestbookMessage(fileURL: url, duration: seconds)
    }
}

// MARK: - Printer

/// A small photo printer stand-in: an 18-sheet cassette, ~45 s per Print, and failure knobs.
@Observable
@MainActor
final class FakePhotoPrinter: PhotoPrinter {
    var status: PrinterStatus = .ready
    var paperRemaining: Int? = 18
    var paperCapacity = 18
    var inkRemaining: Double? = 1
    /// Tests play a booth with no printer set, or one that hasn't polled yet (`PrintDecision`).
    var isConfigured = true
    var hasReportedStatus = true
    /// Simulated sizes broadcast by the printer; editable in tests to exercise single- and multi-size flows.
    var availablePaperSizes: [PrintPaperSize] = [.fourBySix, .fiveBySeven, .sixByEight]
    /// Time per Print (a Canon SELPHY takes about 45 s).
    @ObservationIgnored var printDuration: Duration = .seconds(45)
    private(set) var printedCount = 0
    private(set) var printedCompositeIDs: [Composite.ID] = []
    private(set) var printedPaperSizes: [PrintPaperSize?] = []

    @ObservationIgnored private let clock: any Clock<Duration>

    init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    func simulateOutOfPaper() { paperRemaining = 0; status = .outOfPaper }
    func simulateOutOfInk() { inkRemaining = 0; status = .outOfInk }
    func simulateOffline() { status = .offline }
    /// New paper and ink cassette, printer back online.
    func refill() { paperRemaining = paperCapacity; inkRemaining = 1; status = .ready }

    func paperReloaded() { paperRemaining = paperCapacity; status = .ready; Swift.print("Fake printer: paper reloaded") }

    /// The next this-many sheets fail while the printer stays ready (the queue fails a Print after three).
    @ObservationIgnored var sheetsToFail = 0

    func print(_ composite: Composite, copies: Int) async throws {
        for _ in 0..<max(1, copies) {
            guard status == .ready else { throw KioskError.printerUnavailable(status) }
            if sheetsToFail > 0 {
                sheetsToFail -= 1
                throw KioskError.printerUnavailable(.offline)
            }
            guard (paperRemaining ?? 1) > 0 else {
                status = .outOfPaper
                throw KioskError.printerUnavailable(.outOfPaper)
            }
            try await clock.sleep(for: printDuration)
            paperRemaining = paperRemaining.map { $0 - 1 }
            inkRemaining = inkRemaining.map { max(0, $0 - 1 / Double(paperCapacity)) }
            printedCount += 1
            printedCompositeIDs.append(composite.id)
            printedPaperSizes.append(composite.paperSize)
            if paperRemaining == 0 { status = .outOfPaper } else if (inkRemaining ?? 1) < 0.001 { status = .outOfInk }
        }
    }
}

// MARK: - Clock helper

/// Starts a stopwatch on any `Duration` clock; call the result to read the elapsed time.
func stopwatch(_ clock: any Clock<Duration>) -> () -> Duration {
    func start<C: Clock>(_ clock: C) -> () -> Duration where C.Duration == Duration {
        let begin = clock.now
        return { begin.duration(to: clock.now) }
    }
    return start(clock)
}
