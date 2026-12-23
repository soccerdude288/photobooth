import AVFoundation
import CoreImage
import Observation
import SwiftUI

/// The device's front camera as a `MainCamera`, for when the Sony has been gone for a while.
/// Shots are unmirrored JPEGs in landscape; the preview is mirrored like a selfie camera.
///
/// The capture session only runs between `activate()` and `deactivate()`. The iPad generally can't
/// run this session and the Capture Card's at once, so if the system interrupts this one the camera
/// reports `.gone` rather than fighting the Capture Card for the hardware, and `activate()` leaves it
/// alone until the interruption ends. After a runtime error the next `activate()` restarts it.
@Observable
@MainActor
final class FrontFallbackCamera: NSObject, FallbackCamera, SharedPreviewOwner {
    private(set) var connection: CameraConnection = .gone
    let displayName: String? = "Front camera"
    let batteryPercent: Int? = nil
    let cardShotsRemaining: Int? = nil
    let isOverheating = false
    let dialMode: DialMode? = nil
    let savesToCard: Bool? = nil
    let isFallbackCamera = true

    /// Longest wait for a Shot.
    @ObservationIgnored var shotTimeout: Duration = .seconds(10)
    /// Where status lines go; wired to the camera log by the app.
    @ObservationIgnored var log: (String) -> Void = { print("[Front camera] \($0)") }
    /// The system interrupted the session; it resumes by itself when the interruption ends.
    private(set) var isInterrupted = false

    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored private let output = AVCapturePhotoOutput()
    /// Raw frames for GIFs, added once with the photo output so a GIF never reconfigures the session.
    @ObservationIgnored private let frameOutput = AVCaptureVideoDataOutput()
    @ObservationIgnored private let frames = FrameSampler()
    @ObservationIgnored private let queue = DispatchQueue(label: "FrontFallbackCamera.session")
    @ObservationIgnored private var device: AVCaptureDevice?
    @ObservationIgnored private(set) var rotation: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private var configured = false
    /// Bumped by every `activate()` and `deactivate()`, so a start that was overtaken can tell.
    @ObservationIgnored private var activations = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var inFlight: [Int64: PhotoRequest] = [:]
    /// The one preview view, shared by every screen (`SharedPreviewOwner`). A layer per screen
    /// reconfigured the session at each screen change, freezing the preview and stalling Shots.
    @ObservationIgnored private var preview: FrontCameraPreview.PreviewView?
    @ObservationIgnored var liveContainers: [WeakContainer] = []

    func activate() async {
        guard connection != .connected, !isInterrupted else { return }
        activations += 1
        let activation = activations
        guard await Self.hasAccess(),
              let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) else {
            connection = .gone
            return
        }
        // Deactivated while starting (the Guestbook took the front camera): stay off. A deactivation
        // after `configureAndStart` queues its stop behind the start.
        guard activation == activations else { return }
        device = camera
        let started = await configureAndStart(camera)
        guard activation == activations else { return }
        guard started else {
            log("Front camera didn't start")
            connection = .gone
            return
        }
        rotation = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: nil)
        observeSession()
        log("Front camera started")
        connection = .connected
    }

    func deactivate() {
        activations += 1
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        isInterrupted = false
        connection = .gone
        let session = self.session
        queue.async { if session.isRunning { session.stopRunning() } }
    }

    /// Deactivates and returns once the session has stopped, so another session can take the front camera.
    func suspend() async {
        deactivate()
        let session = self.session
        await withCheckedContinuation { continuation in
            queue.async {
                if session.isRunning { session.stopRunning() }
                continuation.resume()
            }
        }
    }

    func takeShot() async throws -> Shot {
        guard connection == .connected else { throw KioskError.cameraUnavailable }
        // capturePhoto on a connection that isn't streaming raises an exception (a crash), not an error.
        guard session.isRunning, !session.isInterrupted, let photoConnection = output.connection(with: .video),
              photoConnection.isActive, photoConnection.isEnabled else {
            log("Shot refused: front camera isn't streaming")
            throw KioskError.cameraUnavailable
        }
        let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
        FrontCameraRotation.capture(photoConnection, angle: rotation?.videoRotationAngleForHorizonLevelCapture)
        let id = settings.uniqueID
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            let request = PhotoRequest(continuation: continuation) { [weak self] id in
                MainActor.assumeIsolated { _ = self?.inFlight.removeValue(forKey: id) }
            }
            inFlight[id] = request
            output.capturePhoto(with: settings, delegate: request)
            // A photo that never arrives must fail the Shot, not stall the Session forever.
            Task { [weak self, shotTimeout] in
                try? await Task.sleep(for: shotTimeout)
                self?.inFlight[id]?.fail(KioskError.shotFailed("front camera didn't deliver a photo in \(shotTimeout)"))
            }
        }
        return Shot(imageData: data)
    }

    func apply(_ profile: CameraProfile) async {}

    func makePreviewView() -> AnyView { AnyView(SharedPreviewHost(owner: self)) }

    func sharedPreviewView() -> UIView {
        let view = preview ?? FrontCameraPreview.makeView(session: session)
        preview = view
        // The rotation coordinator needs the device, known once the camera has started.
        if view.coordinator == nil, let device = rotation?.device { FrontCameraPreview.followRotation(of: device, in: view) }
        return view
    }

    /// Unmirrored, upright frames at `fps` for `duration`, at most `maxWidth` px wide, for GIFs
    /// (a Stop-motion pose asks for more).
    func gifFrames(duration: Duration, fps: Double, maxWidth: CGFloat = 800) async -> [CGImage] {
        guard connection == .connected else { return [] }
        let angle = rotation?.videoRotationAngleForHorizonLevelCapture
        let frameOutput = self.frameOutput
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                if let connection = frameOutput.connection(with: .video) { FrontCameraRotation.capture(connection, angle: angle) }
                continuation.resume()
            }
        }
        frames.begin(interval: 1 / fps, maxWidth: maxWidth)
        try? await Task.sleep(for: duration)
        return frames.end()
    }

    // MARK: - Session

    private static func hasAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    private func configureAndStart(_ camera: AVCaptureDevice) async -> Bool {
        let session = self.session, output = self.output, frameOutput = self.frameOutput, frames = self.frames
        let alreadyConfigured = configured
        let ok: Bool = await withCheckedContinuation { continuation in
            queue.async {
                if !alreadyConfigured {
                    session.beginConfiguration()
                    session.sessionPreset = .photo
                    if let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input),
                       session.canAddOutput(output) {
                        session.addInput(input)
                        session.addOutput(output)
                        frameOutput.alwaysDiscardsLateVideoFrames = true
                        frameOutput.setSampleBufferDelegate(frames, queue: frames.queue)
                        if session.canAddOutput(frameOutput) { session.addOutput(frameOutput) }
                    }
                    session.commitConfiguration()
                }
                guard !session.inputs.isEmpty else { return continuation.resume(returning: false) }
                if !session.isRunning { session.startRunning() }
                continuation.resume(returning: session.isRunning)
            }
        }
        if ok { configured = true }
        return ok
    }

    private func observeSession() {
        observers.forEach(NotificationCenter.default.removeObserver)
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] note in
                let reason = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int)
                    .flatMap(AVCaptureSession.InterruptionReason.init(rawValue:))
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.log("Front camera interrupted: \(reason.map(Self.describe) ?? "unknown reason")")
                    self.isInterrupted = true
                    self.connection = .gone
                }
            },
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] note in
                let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.log("Front camera error: \(error?.localizedDescription ?? "unknown"); will restart")
                    self.isInterrupted = false
                    self.connection = .gone
                }
            },
            center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isInterrupted = false
                    let running = self.session.isRunning
                    self.log("Front camera interruption ended\(running ? "" : "; session stopped, will restart")")
                    if running { self.connection = .connected }
                }
            },
        ]
    }

    private static func describe(_ reason: AVCaptureSession.InterruptionReason) -> String {
        switch reason {
        case .videoDeviceNotAvailableInBackground: "app in background"
        case .audioDeviceInUseByAnotherClient: "audio in use by another app"
        case .videoDeviceInUseByAnotherClient: "camera in use by another app or session"
        case .videoDeviceNotAvailableWithMultipleForegroundApps: "multiple foreground apps"
        case .videoDeviceNotAvailableDueToSystemPressure: "system pressure (heat)"
        case .sensitiveContentMitigationActivated: "sensitive content mitigation"
        @unknown default: "reason \(reason.rawValue)"
        }
    }
}

/// The parts of `AVCaptureConnection` that `FrontCameraRotation` sets, so tests can check it.
protocol FrontRotationConnection: AnyObject {
    var videoRotationAngle: CGFloat { get set }
    var isVideoMirroringSupported: Bool { get }
    var automaticallyAdjustsVideoMirroring: Bool { get set }
    var isVideoMirrored: Bool { get set }
    func isVideoRotationAngleSupported(_ angle: CGFloat) -> Bool
}

extension AVCaptureConnection: FrontRotationConnection {}

/// How front-camera files are written: upright and never mirrored, whatever the front camera does
/// by default. Only the preview is mirrored.
enum FrontCameraRotation {
    /// Sets up a still, GIF or movie connection. `angle` is the rotation coordinator's horizon-level
    /// capture angle, which keeps either landscape direction upright (nil: leave the rotation alone).
    static func capture(_ connection: any FrontRotationConnection, angle: CGFloat?) {
        if let angle, connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
        // Setting mirroring on a connection that doesn't support it raises an exception.
        guard connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = false
    }
}

/// Collects GIF frames from the always-attached video data output, only between `begin` and `end`.
private final class FrameSampler: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "FrontFallbackCamera.frames")
    private let lock = NSLock()
    private var sampling = false
    private var interval = 1.0 / 12
    private var maxWidth: CGFloat = 800
    private var last: CFTimeInterval = 0
    private var captured: [CGImage] = []

    func begin(interval: Double, maxWidth: CGFloat) {
        lock.withLock {
            self.interval = interval
            self.maxWidth = maxWidth
            last = 0
            captured = []
            sampling = true
        }
    }

    func end() -> [CGImage] {
        lock.withLock {
            sampling = false
            defer { captured = [] }
            return captured
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        let width: CGFloat? = lock.withLock {
            guard sampling, now - last >= interval else { return nil }
            last = now
            return maxWidth
        }
        guard let width, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let image = GIFMaker.downscale(CIImage(cvPixelBuffer: buffer), maxWidth: width) else { return }
        lock.withLock { if sampling { captured.append(image) } }
    }
}

/// Bridges one `AVCapturePhotoOutput` capture to async/await.
private final class PhotoRequest: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let continuation: CheckedContinuation<Data, Error>
    private let finished: (Int64) -> Void
    private var resumed = false
    private let lock = NSLock()

    /// True the first time only: the delegate and the timeout race to finish the request.
    private func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if resumed { return false }
        resumed = true
        return true
    }

    init(continuation: CheckedContinuation<Data, Error>, finished: @escaping (Int64) -> Void) {
        self.continuation = continuation
        self.finished = finished
    }

    /// Gives up on the photo (the timeout); a late delegate call is then ignored.
    func fail(_ error: Error) {
        guard claim() else { return }
        continuation.resume(throwing: error)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard claim() else { return }
        if let data = photo.fileDataRepresentation(), error == nil {
            continuation.resume(returning: data)
        } else {
            continuation.resume(throwing: KioskError.shotFailed(error?.localizedDescription ?? "no image arrived"))
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        finished(resolvedSettings.uniqueID)
    }
}

/// The session's video, aspect fill, mirrored only in the preview layer.
enum FrontCameraPreview {
    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var observation: NSKeyValueObservation?
        var coordinator: AnyObject?
    }

    @MainActor
    static func makeView(session: AVCaptureSession) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        mirror(view)
        return view
    }

    /// Keeps the preview upright as the device turns.
    @MainActor
    static func followRotation(of device: AVCaptureDevice, in view: PreviewView) {
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: view.previewLayer)
        let apply = { [weak view] in
            guard let view, let connection = view.previewLayer.connection else { return }
            let angle = coordinator.videoRotationAngleForHorizonLevelPreview
            if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
            mirror(view)
        }
        view.coordinator = coordinator
        apply()
        view.observation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview) { _, _ in
            DispatchQueue.main.async(execute: apply)
        }
    }

    @MainActor
    private static func mirror(_ view: PreviewView) {
        guard let connection = view.previewLayer.connection, connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = true
    }
}
