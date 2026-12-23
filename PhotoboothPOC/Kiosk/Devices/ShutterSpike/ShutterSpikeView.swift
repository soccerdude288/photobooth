import SwiftUI

/// Diagnostics → Shutter sound spike: Run 10 shots, then each Shot's S1→beep and S2→click, the
/// summary, and Share for the report folder (`ShutterSpikeRun`).
struct ShutterSpikeView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var run: ShutterSpikeRun?

    var body: some View {
        Group {
            if let run { ShutterSpikeList(run: run) } else { ProgressView() }
        }
        .navigationTitle("Shutter sound spike")
        .operatorIdleHold(run?.isRunning ?? false)
        .onAppear { if run == nil { run = makeRun() } }
        .onDisappear { run?.cancel() }
    }

    private func makeRun() -> ShutterSpikeRun {
        // The Main Camera itself: the switching wrapper could hand a Shot to the Fallback Camera.
        let camera: any MainCamera = env.switchingCamera?.primary ?? env.camera
        let fake = env.usesFakeDevices
        var timing = ShutterSpikeRun.Timing()
        if fake { timing.between = .milliseconds(500) }
        let recorder: any RoomRecorder = fake ? QuietRoomRecorder() as any RoomRecorder : MicRoomRecorder()
        let poc = env.pocCamera
        return ShutterSpikeRun(
            camera: camera, recorder: recorder, timing: timing,
            // In the test sandbox the lines go to its log, never the booth's camera log (AppEnvironment.log).
            log: { [weak poc] line in AppEnvironment.log(line, to: poc) },
            cameraLog: { [weak poc] in (poc?.log ?? []).map { (time: $0.time, text: $0.text) } })
    }
}

private struct ShutterSpikeList: View {
    let run: ShutterSpikeRun

    private var cameraReady: Bool { run.camera.connection == .connected && !run.camera.isFallbackCamera }

    var body: some View {
        List {
            Section {
                Button(runTitle) { run.start() }
                    .disabled(run.isRunning || !cameraReady)
                    .accessibilityIdentifier("shutterSpikeRun")
                if let microphone = run.microphone {
                    LabeledContent("Listening with", value: microphone)
                        .accessibilityIdentifier("shutterSpikeMicrophone")
                }
                if case .failed(let message) = run.phase {
                    Text(message).foregroundStyle(.red)
                }
            } footer: {
                Text(cameraReady
                    ? "Takes 10 Shots a few seconds apart and listens with the microphone for the AF beep after the half-press and the shutter click after the full-press. Keep the room quiet; set the camera to the mechanical shutter with audio signals on."
                    : "Connect the Main Camera to run the test.")
            }
            if let summary = run.summary {
                Section("Summary") {
                    Text(summary.text).accessibilityIdentifier("shutterSpikeSummary")
                    if let folder = run.reportFolder, case .finished = run.phase {
                        Text("Documents/shutter-spike/\(folder.lastPathComponent)")
                            .font(.footnote.monospaced()).foregroundStyle(.secondary)
                        ShareLink("Share report", items: run.reportFiles)
                            .accessibilityIdentifier("shutterSpikeShare")
                    }
                }
                Section("Shots") {
                    ForEach(run.shots) { shot in
                        LabeledContent("Shot \(shot.number)", value: Self.describe(shot))
                            .accessibilityIdentifier("shutterSpikeShot\(shot.number)")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.ShutterSpike")
    }

    private var runTitle: String {
        if case .running(let shot, let total) = run.phase { return "Shot \(shot) of \(total)…" }
        return "Run 10 shots"
    }

    static func describe(_ shot: ShutterSpikeShot) -> String {
        if let error = shot.error { return "Error: \(error)" }
        let click = shot.analysis?.click.map { "click \(Int($0.afterCommandMs.rounded())) ms" } ?? "no click heard"
        let beep = shot.analysis?.beep.map { "beep \(Int($0.afterCommandMs.rounded())) ms" } ?? "no beep"
        return "\(click) · \(beep)"
    }
}
