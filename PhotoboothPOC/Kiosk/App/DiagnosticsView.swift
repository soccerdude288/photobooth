import SwiftUI

/// Diagnostics: the camera log and device state, read from the same CameraController / HDMICapture
/// the kiosk uses. The POC screen (`ContentView`) sits one tap further in: it attaches its own
/// preview layer to the running HDMI session, which reconfigures the session on the main thread
/// and froze Operator Mode for ~9 s on the iPad, so it is opt-in rather than the landing page.
/// `-diagnostics` still shows `ContentView` directly at launch.
struct DiagnosticsView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var sendingLogs = false

    var body: some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Send logs", systemImage: "square.and.arrow.up.on.square") { sendingLogs = true }
                        .accessibilityIdentifier("sendLogs")
                }
            }
            .sheet(isPresented: $sendingLogs) { LogDumpView() }
            .operatorIdleHold(sendingLogs)
    }

    @ViewBuilder
    private var content: some View {
        if KioskLaunch.isSimulator {
            // ImageCaptureCore raises an exception in the simulator, so the POC screen can't run here.
            ContentUnavailableView {
                Label("Diagnostics needs a camera", systemImage: "camera")
            } description: {
                Text("The camera and capture card can't be reached from the simulator.")
            } actions: {
                shutterSpikeLink
            }
            .navigationTitle("Diagnostics")
        } else {
            DiagnosticsLog(camera: env.pocCamera, hdmi: env.pocHDMI)
                .navigationTitle("Diagnostics")
                .toolbar {
                    shutterSpikeLink
                    NavigationLink("Camera test screen", value: OperatorRoute.cameraTest)
                }
        }
    }

    private var shutterSpikeLink: some View {
        NavigationLink("Shutter sound spike", value: OperatorRoute.shutterSpike)
            .accessibilityIdentifier("shutterSpikeLink")
    }
}

private struct DiagnosticsLog: View {
    @ObservedObject var camera: CameraController
    @ObservedObject var hdmi: HDMICapture

    var body: some View {
        List {
            Section {
                LabeledContent("Main Camera", value: camera.cameraName ?? "Not connected")
                LabeledContent("Camera status", value: camera.status)
                LabeledContent("Capture Card", value: hdmi.deviceName ?? "Not connected")
            } footer: {
                Text("The camera test screen pauses the booth preview for several seconds while it opens.")
            }
            Section {
                ForEach(camera.log.suffix(200).reversed()) { line in
                    Text(line.text)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            } header: {
                HStack {
                    Text("Log (newest first)")
                    Spacer()
                    Button("Copy all") { UIPasteboard.general.string = camera.logText }
                        .textCase(nil)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.Diagnostics")
    }
}
