import AVFoundation
import CoreImage
import SwiftUI

/// Records the camera's HDMI output through a UVC capture card (HDMI-to-USB dongle) plugged
/// into the iPad, usually via a USB-C hub alongside the camera's own USB cable.
/// Audio comes from the iPad microphone; the card's HDMI audio input is silent while the camera is tethered.
@MainActor
final class HDMICapture: NSObject, ObservableObject {
    @Published private(set) var deviceName: String?
    @Published private(set) var isRecording = false
    @Published private(set) var recordingStarted: Date?
    @Published private(set) var saveStatus: String?
    @Published private(set) var videoCount = 0
    /// Bumped after each session (re)configuration so the preview can re-apply its rotation.
    @Published private(set) var sessionGeneration = 0

    /// Where status lines go; wired to the on-screen log by the app.
    var log: (String) -> Void = { print("[HDMI] \($0)") }

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "PhotoboothPOC.hdmi")
    private let movieOutput = AVCaptureMovieFileOutput()
    /// Raw HDMI frames, for GIF mode and the latency probe.
    private let frameOutput = AVCaptureVideoDataOutput()
    private let frameQueue = DispatchQueue(label: "PhotoboothPOC.hdmi.frames")
    /// Called with each HDMI frame's brightness and arrival time (latency probe only).
    var onFrame: ((Double, CFTimeInterval) -> Void)?

    /// GIF frame sampling, read and written from the frame queue, hence the lock.
    private struct FrameSampler {
        let until: CFTimeInterval
        let interval: CFTimeInterval
        let maxWidth: CGFloat
        var last: CFTimeInterval = 0
        let sink: (CGImage) -> Void
    }
    nonisolated private let samplerLock = NSLock()
    nonisolated(unsafe) private var sampler: FrameSampler?

    /// Delivers downscaled, unmirrored HDMI frames at `fps` for `duration` seconds.
    func sampleFrames(duration: Double, fps: Double, maxWidth: CGFloat, sink: @escaping (CGImage) -> Void) {
        samplerLock.withLock {
            sampler = FrameSampler(until: CACurrentMediaTime() + duration, interval: 1 / fps, maxWidth: maxWidth, sink: sink)
        }
    }
    private var videoInput: AVCaptureDeviceInput?
    private var observers: [NSObjectProtocol] = []

    /// Largest frame size used. 1080p keeps file sizes sane and is what most cheap cards do at 60 fps.
    private let maxPixels = 1920 * 1080

    /// Frame rate requested from the capture card; 0 leaves the format's default. A setting to test
    /// whether the frame rate affects the tearing cheap MS2109 cards show on movement.
    @Published var cardFrameRate = UserDefaults.standard.integer(forKey: "cardFrameRate") {
        didSet {
            UserDefaults.standard.set(cardFrameRate, forKey: "cardFrameRate")
            guard let device = videoInput?.device else { return }
            let fps = cardFrameRate
            sessionQueue.async { [weak self] in
                let note = Self.applyFrameRate(fps, to: device)
                Task { @MainActor in self?.log(note) }
            }
        }
    }

    /// Sets the device's frame rate (0 = leave it alone) and describes the rate it ends up at.
    nonisolated private static func applyFrameRate(_ fps: Int, to device: AVCaptureDevice) -> String {
        var note = ""
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        let supported = ranges.map { String(format: "%.0f–%.0f", $0.minFrameRate, $0.maxFrameRate) }.joined(separator: ", ")
        // .invalid restores the format's default, so switching back to Auto takes effect without a reconnect.
        var duration = CMTime.invalid
        if fps > 0 {
            if ranges.contains(where: { $0.minFrameRate - 0.5 <= Double(fps) && Double(fps) <= $0.maxFrameRate + 0.5 }) {
                duration = CMTime(value: 1, timescale: CMTimeScale(fps))
            } else {
                note = " (\(fps) fps not supported by this format)"
            }
        }
        do {
            try device.lockForConfiguration()
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            note += " (couldn't lock device: \(error))"
        }
        let min = device.activeVideoMinFrameDuration, max = device.activeVideoMaxFrameDuration
        let rate = { (d: CMTime) in d.isValid && d.seconds > 0 ? String(format: "%.1f", 1 / d.seconds) : "?" }
        return "Card frame rate: \(fps > 0 ? "\(fps) fps requested" : "Auto"), device reports \(rate(min))–\(rate(max)) fps, format supports \(supported)\(note)"
    }

    func start() async {
        guard observers.isEmpty else { return }
        let video = await AVCaptureDevice.requestAccess(for: .video)
        let audio = await AVCaptureDevice.requestAccess(for: .audio)
        log("HDMI capture: camera access=\(video) microphone access=\(audio)")
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            })
        }
        refresh()
    }

    var canRecord: Bool { deviceName != nil }

    /// When set, a finished recording goes to this hook (the file is the caller's to move or delete)
    /// instead of being saved to Photos. The kiosk's Guestbook recorder uses it; Diagnostics leaves it nil.
    var onFinishedRecording: ((Result<URL, Error>) -> Void)?

    func toggleRecording() {
        guard canRecord else { return }
        if movieOutput.isRecording { stopRecording() } else { startRecording() }
    }

    func startRecording() {
        guard canRecord, !movieOutput.isRecording else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("photobooth-\(Int(Date().timeIntervalSince1970)).mov")
        saveStatus = nil
        sessionQueue.async { self.movieOutput.startRecording(to: url, recordingDelegate: self) }
    }

    func stopRecording() {
        sessionQueue.async { if self.movieOutput.isRecording { self.movieOutput.stopRecording() } }
    }

    // MARK: - Device handling

    private func refresh() {
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified).devices
        if let current = videoInput?.device, devices.contains(current) { return }
        if let device = devices.first {
            attach(device)
        } else if videoInput != nil {
            log("HDMI capture device disconnected")
            detach()
        } else {
            log("No HDMI capture device found (plug in a UVC HDMI capture card)")
        }
    }

    private func attach(_ device: AVCaptureDevice) {
        log("HDMI capture device: \(device.localizedName) (\(device.modelID))")
        let formats = device.formats.map { f -> String in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let fps = f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
            return "\(d.width)x\(d.height)@\(Int(fps)) \(fourCC(CMFormatDescriptionGetMediaSubType(f.formatDescription)))"
        }
        log("Formats: \(formats.joined(separator: ", "))")

        // Pick the largest format up to 1080p that does at least ~30 fps, preferring higher frame rates.
        let best = device.formats
            .filter { f in
                let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
                return Int(d.width) * Int(d.height) <= maxPixels && (f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0) >= 29
            }
            .max { a, b in
                let da = CMVideoFormatDescriptionGetDimensions(a.formatDescription), db = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
                let pa = Int(da.width) * Int(da.height), pb = Int(db.width) * Int(db.height)
                if pa != pb { return pa < pb }
                return (a.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0) < (b.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0)
            }

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            log("Couldn't open HDMI capture device: \(error)")
            return
        }
        videoInput = input
        deviceName = device.localizedName
        let audioDevice = configureAudioInput()

        let frameDelegate: AVCaptureVideoDataOutputSampleBufferDelegate = self
        let fps = cardFrameRate
        sessionQueue.async { [session, movieOutput, frameOutput, frameQueue, weak self] in
            session.beginConfiguration()
            session.automaticallyConfiguresApplicationAudioSession = false
            session.inputs.forEach { session.removeInput($0) }
            if session.canAddInput(input) { session.addInput(input) }
            if let best, (try? device.lockForConfiguration()) != nil {
                device.activeFormat = best
                device.unlockForConfiguration()
            }
            var audioNote = "no audio device"
            if let audioDevice {
                do {
                    let audioInput = try AVCaptureDeviceInput(device: audioDevice)
                    if session.canAddInput(audioInput) {
                        session.addInput(audioInput)
                        audioNote = "added \(audioDevice.localizedName)"
                    } else {
                        audioNote = "can't add \(audioDevice.localizedName)"
                    }
                } catch {
                    audioNote = "input error: \(error)"
                }
            }
            if !session.outputs.contains(movieOutput), session.canAddOutput(movieOutput) { session.addOutput(movieOutput) }
            var probeNote = ""
            if !session.outputs.contains(frameOutput) {
                frameOutput.alwaysDiscardsLateVideoFrames = true
                frameOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
                frameOutput.setSampleBufferDelegate(frameDelegate, queue: frameQueue)
                if session.canAddOutput(frameOutput) {
                    session.addOutput(frameOutput)
                    probeNote = ", frame output added"
                } else {
                    probeNote = ", frame output NOT addable alongside movie output (GIF mode needs it)"
                }
            }
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
            // After the format is set and the session committed, either of which can reset the frame rate.
            let rateNote = Self.applyFrameRate(fps, to: device)

            // HDMI frames arrive upright; AVFoundation otherwise applies a device-orientation rotation
            // meant for built-in cameras, which turns the recording upside down in landscape.
            var rotation = "n/a"
            if let connection = movieOutput.connection(with: .video) {
                let before = connection.videoRotationAngle
                if connection.isVideoRotationAngleSupported(0) { connection.videoRotationAngle = 0 }
                rotation = "\(Int(before))° → \(Int(connection.videoRotationAngle))°"
            }
            if let connection = frameOutput.connection(with: .video) {
                if connection.isVideoRotationAngleSupported(0) { connection.videoRotationAngle = 0 }
                if connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = false
                }
            }

            let d = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            let connections = movieOutput.connections.map { c in
                "\(c.inputPorts.map(\.mediaType.rawValue).joined(separator: "+"))(enabled=\(c.isEnabled) active=\(c.isActive))"
            }.joined(separator: ", ")
            Task { @MainActor in
                self?.log("HDMI session running at \(d.width)x\(d.height), audio: \(audioNote), recording rotation \(rotation)")
                self?.log("Movie output connections: \(connections)\(probeNote)")
                self?.log(rateNote)
                self?.sessionGeneration += 1
            }
        }
    }

    private func detach() {
        videoInput = nil
        deviceName = nil
        sessionQueue.async { [session] in
            session.beginConfiguration()
            session.inputs.forEach { session.removeInput($0) }
            session.commitConfiguration()
            session.stopRunning()
        }
    }

    /// Chooses the audio input for recordings: the iPad microphone by default (see below).
    private func configureAudioInput() -> AVCaptureDevice? {
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.playAndRecord, mode: .videoRecording, options: [])
            try audio.setActive(true)
            let inputs = audio.availableInputs ?? []
            log("Audio inputs: \(inputs.map { "\($0.portName) (\($0.portType.rawValue))" }.joined(separator: ", "))")
            // The A7 III sends no audio over HDMI while tethered in PC Remote (stills) mode, so the
            // card's USB audio input records nothing (no track at all). Default to the iPad
            // microphone; launch with -preferHDMIAudio to try the capture card's audio instead.
            let preferHDMI = ProcessInfo.processInfo.arguments.contains("-preferHDMIAudio")
            let usb = inputs.first { $0.portType == .usbAudio }
            let mic = inputs.first { $0.portType == .builtInMic }
            if preferHDMI, let usb {
                try audio.setPreferredInput(usb)
                log("Recording audio from \(usb.portName) (-preferHDMIAudio)")
            } else if let mic {
                try audio.setPreferredInput(mic)
                log("Recording audio from \(mic.portName)")
            } else {
                log("No built-in microphone found; using the default audio input")
            }
        } catch {
            log("Audio session setup failed: \(error)")
        }
        return AVCaptureDevice.default(for: .audio)
    }

    /// Logs the recorded audio level once a second, to tell "no samples" apart from "silent samples".
    private func logAudioLevelsWhileRecording() {
        Task { @MainActor [weak self] in
            while let self, self.isRecording {
                let levels: String = await withCheckedContinuation { cont in
                    self.sessionQueue.async {
                        guard let audio = self.movieOutput.connection(with: .audio) else {
                            cont.resume(returning: "no audio connection")
                            return
                        }
                        let channels = audio.audioChannels.map { String(format: "%.0f/%.0f dB", $0.averagePowerLevel, $0.peakHoldLevel) }
                        cont.resume(returning: channels.isEmpty ? "no audio channels" : channels.joined(separator: ", "))
                    }
                }
                self.log("Audio level (avg/peak): \(levels)")
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func fourCC(_ code: FourCharCode) -> String {
        let chars = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((code >> $0) & 0xFF))) }
        return String(chars)
    }
}

extension HDMICapture: AVCaptureFileOutputRecordingDelegate {
    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        Task { @MainActor in
            self.isRecording = true
            self.recordingStarted = Date()
            self.log("Recording started")
            self.logAudioLevelsWhileRecording()
        }
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        // A non-nil error can still mean the file finished fine (e.g. it hit a size limit).
        let finished = error == nil || ((error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false)
        Task { @MainActor in
            self.isRecording = false
            let seconds = self.recordingStarted.map { Date().timeIntervalSince($0) } ?? 0
            self.recordingStarted = nil
            if let hook = self.onFinishedRecording {
                self.log("Recording finished: \(finished)")
                hook(finished ? .success(outputFileURL) : .failure(error ?? KioskError.notRecording))
                return
            }
            guard finished else {
                self.log("Recording failed: \(error.map { "\($0)" } ?? "?")")
                self.saveStatus = "Recording failed"
                return
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: outputFileURL.path)[.size] as? Int) ?? 0
            self.log(String(format: "Recording finished: %.1f s, %d KB", seconds, size / 1024))
            do {
                try await PhotoLibrary.save(videoAt: outputFileURL)
                self.videoCount += 1
                self.saveStatus = "Video saved to Photos"
                self.log("Video saved to the \(PhotoLibrary.albumName) album")
            } catch {
                self.saveStatus = "Video save failed"
                self.log("Video save failed: \(error)")
            }
            // Keep the latest clip in Documents so it can be pulled off the device for inspection.
            let keep = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("last-video.mov")
            try? FileManager.default.removeItem(at: keep)
            if (try? FileManager.default.moveItem(at: outputFileURL, to: keep)) == nil {
                try? FileManager.default.removeItem(at: outputFileURL)
            }
        }
    }
}

/// Shows the HDMI feed upright and mirrored (see keepUpright).
struct HDMIPreview: UIViewRepresentable {
    let session: AVCaptureSession
    /// Changes whenever the session is reconfigured, so the rotation is re-applied to the new connection.
    let generation: Int
    var log: (String) -> Void = { _ in }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var log: (String) -> Void = { _ in }

        override func layoutSubviews() {
            super.layoutSubviews()
            keepUpright()
        }

        /// Shows the feed upright (no rotation) and mirrored like a mirror: guests see
        /// a mirror image, while Shots and recordings stay unmirrored.
        func keepUpright() {
            guard let connection = previewLayer.connection else { return }
            if connection.videoRotationAngle != 0, connection.isVideoRotationAngleSupported(0) {
                log("Preview rotation \(Int(connection.videoRotationAngle))° → 0°")
                connection.videoRotationAngle = 0
            }
            if connection.isVideoMirroringSupported, connection.automaticallyAdjustsVideoMirroring || !connection.isVideoMirrored {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = true
                log("Preview mirrored")
            }
        }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.log = log
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.log = log
        uiView.keepUpright()
    }
}

extension HDMICapture: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let arrivedAt = CACurrentMediaTime()
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        var deliver: ((CGImage) -> Void)?
        var maxWidth: CGFloat = 0
        samplerLock.withLock {
            guard var s = sampler else { return }
            if arrivedAt > s.until {
                sampler = nil
            } else if arrivedAt - s.last >= s.interval {
                s.last = arrivedAt
                sampler = s
                deliver = s.sink
                maxWidth = s.maxWidth
            }
        }
        if let deliver, let image = GIFMaker.downscale(CIImage(cvPixelBuffer: buffer), maxWidth: maxWidth) {
            deliver(image)
        }

        if LaunchOptions.latencyProbe {
            let luma = Luma.mean(buffer)
            Task { @MainActor in self.onFrame?(luma, arrivedAt) }
        }
    }
}
