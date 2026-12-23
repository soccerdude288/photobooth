import Foundation
import Observation

/// Diagnostics → Shutter sound spike: takes Shots in a row with the Main Camera while recording
/// the room, then times the AF beep after S1 and the shutter click after S2
/// (`ShutterSoundAnalysis`) and writes the report (`ShutterSpikeReport`). A bench tool,
/// not a calibration: nothing in the booth reads its result.
///
/// Each Shot runs the Session's sequence: listen 1 s, `prepareShot()` (S1), wait `focusAhead`,
/// `takeShot()` (S2), listen 2 s more after it returns. S1 and S2 are stamped on the host clock
/// just before the calls on the camera wrapper (`SonyMainCamera`). When the full-press PTP command
/// actually went out comes from the camera (`shutterPressed(within:)`), the half-press from its log.
@Observable
@MainActor
final class ShutterSpikeRun {
    struct Timing: Sendable {
        var preRoll: Duration = .seconds(1)
        var focusAhead: Duration = SessionFlow.Timings().focusAhead
        var postRoll: Duration = .seconds(2)
        /// Waited on top of `postRoll` so the tap's last buffers have arrived.
        var tapMargin: Duration = .milliseconds(300)
        /// Between Shots (the camera writes to its card and settles).
        var between: Duration = .seconds(3)
    }

    enum Phase: Equatable {
        case idle
        case running(shot: Int, of: Int)
        case finished
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var shots: [ShutterSpikeShot] = []
    private(set) var reportFolder: URL?
    private(set) var reportFiles: [URL] = []
    /// The input being recorded, once the run has started (so a wrong route shows at Shot 1).
    private(set) var microphone: String?

    var summary: ShutterSpikeSummary? { shots.isEmpty ? nil : ShutterSpikeSummary(shots) }
    var isRunning: Bool { if case .running = phase { true } else { false } }

    @ObservationIgnored let camera: any MainCamera
    @ObservationIgnored private let recorder: any RoomRecorder
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private let settings: ShutterSoundAnalysis.Settings
    @ObservationIgnored private let documents: URL
    @ObservationIgnored private let log: (String) -> Void
    @ObservationIgnored private let cameraLog: () -> [(time: Date, text: String)]
    @ObservationIgnored private var task: Task<Void, Never>?

    /// - Parameters:
    ///   - camera: the Main Camera itself (not the switching wrapper, which could hand the Shot
    ///     to the Fallback Camera).
    ///   - cameraLog: `CameraController`'s log, to time its S1 line against the wrapper call.
    init(camera: any MainCamera, recorder: any RoomRecorder, timing: Timing = Timing(),
         settings: ShutterSoundAnalysis.Settings = .init(), documents: URL = KioskLaunch.storage.documentsURL,
         log: @escaping (String) -> Void = { _ in }, cameraLog: @escaping () -> [(time: Date, text: String)] = { [] }) {
        self.camera = camera
        self.recorder = recorder
        self.timing = timing
        self.settings = settings
        self.documents = documents
        self.log = log
        self.cameraLog = cameraLog
    }

    func start(shots count: Int = 10) {
        guard !isRunning else { return }
        task = Task { await run(shots: count) }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    func run(shots count: Int) async {
        phase = .running(shot: 1, of: count)
        shots = []
        reportFiles = []
        let folder = documents.appendingPathComponent("shutter-spike", isDirectory: true)
            .appendingPathComponent(Date().formatted(.iso8601).replacingOccurrences(of: ":", with: ""), isDirectory: true)
        reportFolder = folder
        log("Shutter spike: \(count) Shots with \(camera.displayName ?? "the camera")")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try await recorder.start()
            microphone = recorder.name
            log("Shutter spike: listening with \(recorder.name)")
        } catch {
            phase = .failed(error.localizedDescription)
            log("Shutter spike: couldn't start: \(error.localizedDescription)")
            return
        }
        defer { recorder.stop() }
        do {
            try await Task.sleep(for: .milliseconds(500)) // let the input settle
            for number in 1...count {
                phase = .running(shot: number, of: count)
                let shot = try await takeShot(number, folder: folder)
                shots.append(shot)
                if number < count { try await Task.sleep(for: timing.between) }
            }
        } catch {
            camera.cancelPreparedShot() // cancelled (the screen closed) mid-Shot
        }
        writeReport(folder: folder)
        phase = .finished
    }

    private func takeShot(_ number: Int, folder: URL) async throws -> ShutterSpikeShot {
        let clipStart = HostTime.now()
        try await Task.sleep(for: timing.preRoll)
        let s1 = HostTime.now(), s1Date = Date()
        camera.prepareShot()
        try await Task.sleep(for: timing.focusAhead)
        let s2 = HostTime.now()
        var failure: String?
        // Started before the wait is called (in this same turn), so the wait sees this Shot's press.
        async let shot = camera.takeShot()
        let pressed = await camera.shutterPressed(within: .seconds(5))
        do { _ = try await shot } catch {
            failure = "\(error)"
            camera.cancelPreparedShot()
        }
        let returned = HostTime.now()
        try await Task.sleep(for: timing.postRoll + timing.tapMargin)
        let clip = recorder.clip(from: clipStart, to: returned &+ HostTime.ticks(timing.postRoll / .seconds(1)))

        let at = { (t: UInt64) in HostTime.seconds(from: clip.startHostTime, to: t) }
        let analysis = clip.samples.isEmpty ? nil : ShutterSoundAnalysis.analyse(
            .init(samples: clip.samples, sampleRate: clip.sampleRate, s1: at(s1), s2: at(s2)), settings: settings)
        let wavName = String(format: "shot-%02d.wav", number)
        let wav = folder.appendingPathComponent(wavName)
        let saved = (try? ShutterSpikeReport.wav(clip.samples, sampleRate: clip.sampleRate).write(to: wav)) != nil
        if saved { reportFiles.append(wav) }
        let lines = cameraLog()
        return ShutterSpikeShot(
            number: number, s1At: at(s1), s2At: at(s2), returnedAt: at(returned), analysis: analysis,
            s1LoggedMs: Self.loggedMs(after: s1Date, prefix: "Focus: half-press held", in: lines),
            s2LoggedMs: pressed.map { $0 / .milliseconds(1) },
            error: failure ?? (clip.samples.isEmpty ? "no audio recorded" : nil),
            wavName: saved ? wavName : nil)
    }

    /// Milliseconds from `date` to the first camera log line at or after it starting with `prefix`.
    nonisolated static func loggedMs(after date: Date, prefix: String, in lines: [(time: Date, text: String)]) -> Double? {
        lines.first { $0.time >= date && $0.text.hasPrefix(prefix) }.map { $0.time.timeIntervalSince(date) * 1000 }
    }

    private func writeReport(folder: URL) {
        let header = ShutterSpikeReport.Header(
            date: Date(), camera: camera.displayName ?? "unknown", microphone: recorder.name,
            sampleRate: recorder.sampleRate, inputLatency: recorder.inputLatency,
            focusAhead: timing.focusAhead, settings: settings)
        let url = folder.appendingPathComponent("report.csv")
        do {
            try Data(ShutterSpikeReport.csv(header, shots: shots).utf8).write(to: url)
            reportFiles.insert(url, at: 0)
        } catch {
            log("Shutter spike: couldn't write the report: \(error.localizedDescription)")
        }
        let where_ = "Documents/shutter-spike/\(folder.lastPathComponent)/report.csv"
        log("Shutter spike: \(summary?.text ?? "no Shots"); report \(where_)")
    }
}
