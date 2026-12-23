import AVFoundation
import Combine
import Observation

/// What the recorder needs from the Capture Card's movie output. `HDMICapture` conforms; tests
/// use a stub, so the timeout and failure paths run without hardware.
@MainActor
protocol GuestbookCapture: AnyObject {
    var isRecording: Bool { get }
    /// Receives the finished file (or the failure); while set, nothing is saved to Photos.
    var onFinishedRecording: ((Result<URL, Error>) -> Void)? { get set }
    func startRecording()
    func stopRecording()
}

extension HDMICapture: GuestbookCapture {}

/// The real Guestbook recorder: records the Capture Card's feed (audio from the iPad
/// microphone) to a temporary file through the POC's `HDMICapture`. Never throws anything but
/// `KioskError`, and never waits forever: starting and finishing both have timeouts. Each recording
/// first claims the microphone (`GuestbookAudio`), and each finished file is checked for sound.
@Observable
@MainActor
final class HDMIGuestbookRecorder: GuestbookRecorder {
    struct Timeouts {
        /// How long `start()` waits for the movie output to begin writing.
        var start: Duration = .seconds(3)
        /// How long `stop()` waits for the finished file.
        var finish: Duration = .seconds(10)
    }

    private(set) var isAvailable = false
    private(set) var isRecording = false
    /// The last Message's file had no sound (`MessageSound.isSilent`); cleared by the next one that does.
    private(set) var lastMessageSilent = false

    @ObservationIgnored private let capture: any GuestbookCapture
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let timeouts: Timeouts
    @ObservationIgnored private let durationOf: @MainActor (URL) async -> TimeInterval?
    @ObservationIgnored private let audio: GuestbookAudio
    @ObservationIgnored private var audioLog: AudioSessionLog?
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var stopping = false
    /// Diagnostics sink; the real recorder points it at the camera log.
    @ObservationIgnored var log: (String) -> Void = { _ in }
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// The finished file, if it arrived before `stop()` was waiting for it.
    @ObservationIgnored private var finishedEarly: Result<URL, Error>?
    @ObservationIgnored private var waiter: CheckedContinuation<Result<URL, Error>, Never>?

    init(
        capture: any GuestbookCapture,
        clock: any Clock<Duration> = ContinuousClock(),
        timeouts: Timeouts = Timeouts(),
        durationOf: @escaping @MainActor (URL) async -> TimeInterval? = HDMIGuestbookRecorder.assetDuration,
        audio: GuestbookAudio = .none
    ) {
        self.capture = capture
        self.clock = clock
        self.timeouts = timeouts
        self.durationOf = durationOf
        self.audio = audio
    }

    /// The real recorder, available while the Capture Card is plugged in.
    convenience init(hdmi: HDMICapture) {
        self.init(capture: hdmi, audio: .live)
        hdmi.$deviceName
            .sink { [weak self] name in
                MainActor.assumeIsolated { self?.isAvailable = name != nil }
            }
            .store(in: &cancellables)
        log = { [weak hdmi] in hdmi?.log("Guestbook: \($0)") }
        for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification, AVCaptureSession.interruptionEndedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: hdmi.session, queue: .main) { [weak self] note in
                let detail = (note.userInfo?[AVCaptureSessionErrorKey] as? Error).map { ": \($0)" } ?? ""
                MainActor.assumeIsolated { self?.log("capture session \(note.name.rawValue)\(detail)") }
            })
        }
        audioLog = AudioSessionLog { [weak self] in self?.log($0) }
    }

    /// Test hook: the Capture Card came or went.
    func setAvailable(_ available: Bool) { isAvailable = available }

    func start() async throws {
        guard isAvailable, !isRecording else { throw KioskError.recorderUnavailable }
        finishedEarly = nil
        capture.onFinishedRecording = { [weak self] result in self?.finished(result) }
        if let claimed = audio.claim() { log(claimed) }
        capture.startRecording()
        let poll = Duration.milliseconds(50)
        var polls = Int(timeouts.start / poll)
        while !capture.isRecording {
            polls -= 1
            if polls < 0 || Task.isCancelled {
                // It may still start late; stop it and discard whatever it writes.
                capture.stopRecording()
                throw KioskError.recorderUnavailable
            }
            try? await clock.sleep(for: poll)
        }
        startedAt = Date()
        isRecording = true
    }

    func stop() async throws -> GuestbookMessage {
        guard isRecording else { throw KioskError.notRecording }
        isRecording = false
        let wallDuration = startedAt.map { Date().timeIntervalSince($0) } ?? 0
        startedAt = nil

        // The finished file can arrive before `stopRecording()` even returns, so keep it.
        stopping = true
        defer { stopping = false; finishedEarly = nil }
        if finishedEarly == nil { capture.stopRecording() }
        let result: Result<URL, Error>
        if let early = finishedEarly {
            result = early
        } else {
            result = await waitForFile()
        }
        let url = try result.get()
        let fileDuration = await durationOf(url)
        let duration = fileDuration ?? wallDuration
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        log(String(format: "message file %.2f s (wall clock %.2f s), %d KB", duration, wallDuration, bytes / 1024))
        if duration < wallDuration / 2 {
            log(String(format: "WARNING: file is much shorter than the recording (%.2f s vs %.2f s)", duration, wallDuration))
        }
        let sound = await audio.check(url)
        log("message \(sound.logDescription)")
        if sound.isSilent { log("WARNING: the message has no sound") }
        if sound != .unknown { lastMessageSilent = sound.isSilent }
        return GuestbookMessage(fileURL: url, duration: duration)
    }

    // MARK: - Finished file

    private func finished(_ result: Result<URL, Error>) {
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: result)
        } else if isRecording || stopping {
            // Ended by itself (card unplugged, disk full); `stop()` reports it.
            finishedEarly = result
        } else if case .success(let url) = result {
            // Nobody wants it any more (a late file after a timeout).
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func waitForFile() async -> Result<URL, Error> {
        let timeout = Task { [weak self, clock, finish = timeouts.finish] in
            try await clock.sleep(for: finish)
            self?.finished(.failure(KioskError.recorderUnavailable))
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { waiter = $0 }
    }

    static func assetDuration(of url: URL) async -> TimeInterval? {
        guard let time = try? await AVURLAsset(url: url).load(.duration), time.isNumeric, time.seconds > 0 else { return nil }
        return time.seconds
    }
}
