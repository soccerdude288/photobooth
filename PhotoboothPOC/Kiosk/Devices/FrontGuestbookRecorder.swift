import AVFoundation
import Observation
import SwiftUI

/// Records Guestbook Messages with the device's front camera and microphone, for when there's no
/// Capture Card (always, on iPhone). The file is unmirrored and upright in either landscape
/// direction; the preview is mirrored like a selfie camera.
///
/// The camera only runs between `prepare()` (before Get ready) and `finishSession()`. For that time it
/// borrows the front camera from the Fallback Camera, so the two never drive it at once. Starting and
/// stopping go through `HDMIGuestbookRecorder`, so the timeouts and errors are the Capture Card's.
@Observable
@MainActor
final class FrontGuestbookRecorder: PreviewingGuestbookRecorder, SharedPreviewOwner {
    /// The device has a front camera and the app may use it and the microphone (after `authorize()`).
    private(set) var isAvailable = false
    private(set) var isPrepared = false
    var isRecording: Bool { recording.isRecording }
    var lastMessageSilent: Bool { recording.lastMessageSilent }

    @ObservationIgnored private let capture = FrontGuestbookCapture()
    @ObservationIgnored private let recording: HDMIGuestbookRecorder
    @ObservationIgnored private let switchingCamera: SwitchingMainCamera
    /// The last Session's teardown; the next `prepare()` waits for it.
    @ObservationIgnored private var teardown: Task<Void, Never>?
    /// The one preview view for Get ready and Recording (`SharedPreviewOwner`), so changing screens
    /// as recording starts doesn't reconfigure the session.
    @ObservationIgnored private var preview: FrontCameraPreview.PreviewView?
    @ObservationIgnored var liveContainers: [WeakContainer] = []

    init(switchingCamera: SwitchingMainCamera) {
        self.switchingCamera = switchingCamera
        recording = HDMIGuestbookRecorder(capture: capture, audio: .live)
    }

    /// Asks for camera and microphone access; the Guestbook is offered once both are granted.
    func authorize() async {
        guard AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) != nil else { return }
        let video = await Self.hasAccess(to: .video)
        let audio = await Self.hasAccess(to: .audio)
        isAvailable = video && audio
    }

    func prepare() async throws {
        guard isAvailable else { throw KioskError.recorderUnavailable }
        guard !isPrepared else { return }
        try Task.checkCancellation()
        await teardown?.value
        await switchingCamera.reserveFrontCamera()
        guard await capture.start() else {
            await capture.stop()
            await switchingCamera.releaseFrontCamera()
            throw KioskError.recorderUnavailable
        }
        isPrepared = true
        recording.setAvailable(true)
        if Task.isCancelled {
            finishSession()
            throw CancellationError()
        }
    }

    func start() async throws { try await recording.start() }

    func stop() async throws -> GuestbookMessage { try await recording.stop() }

    func finishSession() {
        guard isPrepared else { return }
        isPrepared = false
        recording.setAvailable(false)
        let previous = teardown, recording = self.recording, capture = self.capture, switchingCamera = self.switchingCamera
        teardown = Task {
            await previous?.value
            // The Session was abandoned mid-recording: nobody wants the file.
            if recording.isRecording, let message = try? await recording.stop() {
                try? FileManager.default.removeItem(at: message.fileURL)
            }
            await capture.stop()
            await switchingCamera.releaseFrontCamera()
        }
    }

    func makePreviewView() -> AnyView { AnyView(SharedPreviewHost(owner: self)) }

    func sharedPreviewView() -> UIView {
        let view = preview ?? FrontCameraPreview.makeView(session: capture.session)
        preview = view
        if view.coordinator == nil, let device = capture.rotation?.device { FrontCameraPreview.followRotation(of: device, in: view) }
        return view
    }

    private static func hasAccess(to media: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: media) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: media)
        default: false
        }
    }
}

/// The focus settings of a capture device that Guestbook Messages change (`AVCaptureDevice`; tests use a stand-in).
protocol FocusConfigurable: AnyObject {
    var focusMode: AVCaptureDevice.FocusMode { get set }
    func isFocusModeSupported(_ mode: AVCaptureDevice.FocusMode) -> Bool
    var isSmoothAutoFocusSupported: Bool { get }
    var isSmoothAutoFocusEnabled: Bool { get set }
    var automaticallyAdjustsFaceDrivenAutoFocusEnabled: Bool { get set }
    func lockForConfiguration() throws
    func unlockForConfiguration()
}

extension AVCaptureDevice: FocusConfigurable {}

/// A Message is a video, so the front camera keeps refocusing as the guest moves, on faces where it can.
enum ContinuousFocus {
    /// Sets continuous autofocus (when supported), smooth focus transitions and face-driven focus.
    /// Leaves the device alone if it can't be locked for configuration.
    @discardableResult
    static func configure(_ device: some FocusConfigurable) -> Bool {
        do { try device.lockForConfiguration() } catch { return false }
        defer { device.unlockForConfiguration() }
        let continuous = device.isFocusModeSupported(.continuousAutoFocus)
        if continuous { device.focusMode = .continuousAutoFocus }
        // Smooth transitions suit video: the lens doesn't hunt visibly while a guest talks.
        if device.isSmoothAutoFocusSupported { device.isSmoothAutoFocusEnabled = true }
        // Lets the system follow faces (it does by default).
        device.automaticallyAdjustsFaceDrivenAutoFocusEnabled = true
        return continuous
    }
}

/// The front camera and microphone feeding a movie file output, on a capture session of their own.
@MainActor
final class FrontGuestbookCapture: NSObject, GuestbookCapture {
    let session = AVCaptureSession()
    private(set) var rotation: AVCaptureDevice.RotationCoordinator?
    private(set) var isRecording = false
    var onFinishedRecording: ((Result<URL, Error>) -> Void)?

    private let output = AVCaptureMovieFileOutput()
    private let queue = DispatchQueue(label: "FrontGuestbookCapture.session")

    /// Configures and starts the session. False if the camera or microphone can't be used.
    func start() async -> Bool {
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let mic = AVCaptureDevice.default(for: .audio) else { return false }
        rotation = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: nil)
        // Speaker, not the iPhone's earpiece, for anything played while the session is set up for recording.
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker])
            try audio.setActive(true)
            if let builtIn = audio.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try audio.setPreferredInput(builtIn)
            }
        } catch {
            return false
        }
        ContinuousFocus.configure(camera)
        let session = self.session, output = self.output
        output.maxRecordedDuration = CMTime(seconds: 30, preferredTimescale: 600)
        return await withCheckedContinuation { continuation in
            queue.async {
                session.beginConfiguration()
                session.automaticallyConfiguresApplicationAudioSession = false
                session.sessionPreset = .high
                if let video = try? AVCaptureDeviceInput(device: camera), session.canAddInput(video),
                   let sound = try? AVCaptureDeviceInput(device: mic), session.canAddInput(sound),
                   session.canAddOutput(output) {
                    session.addInput(video)
                    session.addInput(sound)
                    session.addOutput(output)
                }
                session.commitConfiguration()
                guard !session.inputs.isEmpty else { return continuation.resume(returning: false) }
                session.startRunning()
                continuation.resume(returning: session.isRunning)
            }
        }
    }

    /// Stops the session and empties it, releasing the camera and microphone.
    func stop() async {
        let session = self.session
        await withCheckedContinuation { continuation in
            queue.async {
                if session.isRunning { session.stopRunning() }
                session.beginConfiguration()
                session.inputs.forEach(session.removeInput)
                session.outputs.forEach(session.removeOutput)
                session.commitConfiguration()
                continuation.resume()
            }
        }
    }

    func startRecording() {
        guard !output.isRecording else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("guestbook-\(UUID().uuidString).mov")
        // The guest's landscape direction, fixed for the whole file.
        let angle = rotation?.videoRotationAngleForHorizonLevelCapture
        let output = self.output
        queue.async {
            if let connection = output.connection(with: .video) {
                FrontCameraRotation.capture(connection, angle: angle)
            }
            output.startRecording(to: url, recordingDelegate: self)
        }
    }

    func stopRecording() {
        let output = self.output
        queue.async { if output.isRecording { output.stopRecording() } }
    }
}

extension FrontGuestbookCapture: AVCaptureFileOutputRecordingDelegate {
    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        Task { @MainActor in self.isRecording = true }
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                                from connections: [AVCaptureConnection], error: Error?) {
        // A non-nil error can still mean the file finished fine (e.g. it hit the 30 s limit).
        let finished = error == nil || ((error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false)
        Task { @MainActor in
            self.isRecording = false
            self.onFinishedRecording?(finished ? .success(outputFileURL) : .failure(error ?? KioskError.notRecording))
        }
    }
}

/// The Capture Card's recorder while a card is plugged in, the front camera's otherwise. The choice
/// is made in `prepare()` and kept until `finishSession()`, so a Session never switches recorders.
@Observable
@MainActor
final class AvailableGuestbookRecorder: PreviewingGuestbookRecorder {
    let card: any GuestbookRecorder
    let front: any PreviewingGuestbookRecorder
    /// This Session records from the front camera.
    private(set) var usesFront = false
    /// The last Message came from the front camera (kept after `finishSession()`, for Status).
    private var lastFromFront = false

    init(card: any GuestbookRecorder, front: any PreviewingGuestbookRecorder) {
        self.card = card
        self.front = front
    }

    var isAvailable: Bool { card.isAvailable || front.isAvailable }
    var isRecording: Bool { card.isRecording || front.isRecording }
    var isPrepared: Bool { usesFront && front.isPrepared }
    var lastMessageSilent: Bool { lastFromFront ? front.lastMessageSilent : card.lastMessageSilent }

    func prepare() async throws {
        usesFront = !card.isAvailable
        if usesFront { try await front.prepare() } else { try await card.prepare() }
    }

    func start() async throws {
        if usesFront { try await front.start() } else { try await card.start() }
    }

    /// Stops whichever is recording, even after `finishSession()` (a cancelled Session).
    func stop() async throws -> GuestbookMessage {
        lastFromFront = front.isRecording
        if lastFromFront { return try await front.stop() }
        return try await card.stop()
    }

    func finishSession() {
        card.finishSession()
        front.finishSession()
        usesFront = false
    }

    func makePreviewView() -> AnyView { front.makePreviewView() }
}

/// The live preview with Guestbook recording in mind: the recorder's own camera while it is prepared
/// (Get ready and Recording from the front camera), otherwise `base`.
@Observable
@MainActor
final class GuestbookPreviewSource: PreviewSource {
    let base: any PreviewSource
    let recorder: any PreviewingGuestbookRecorder

    init(base: any PreviewSource, recorder: any PreviewingGuestbookRecorder) {
        self.base = base
        self.recorder = recorder
    }

    var activeSource: PreviewSourceKind { recorder.isPrepared ? .fallbackCamera : base.activeSource }
    var isCaptureCardConnected: Bool { base.isCaptureCardConnected }

    var framing: PreviewFraming? { recorder.isPrepared ? .frontCamera : base.framing }

    func makeView() -> AnyView { AnyView(GuestbookPreviewView(source: self)) }
}

private struct GuestbookPreviewView: View {
    let source: GuestbookPreviewSource

    var body: some View {
        if source.recorder.isPrepared {
            source.recorder.makePreviewView()
        } else {
            source.base.makeView()
        }
    }
}
