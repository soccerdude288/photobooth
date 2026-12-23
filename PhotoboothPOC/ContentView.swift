import SwiftUI

struct ContentView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case photo = "Photo", video = "Video", gif = "GIF"
        var id: Self { self }
    }

    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.verticalSizeClass) private var heightClass
    @EnvironmentObject private var camera: CameraController
    @EnvironmentObject private var hdmi: HDMICapture
    @EnvironmentObject private var gif: GIFMaker
    @StateObject private var latencyProbe = LatencyProbe()
    @State private var showLog = true
    @State private var mode = Mode.photo

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                Color.black
                if hdmi.deviceName != nil {
                    HDMIPreview(session: hdmi.session, generation: hdmi.sessionGeneration) { [weak camera] in
                        camera?.append("HDMI: \($0)")
                    }
                        .accessibilityIdentifier("hdmiPreview")
                } else if let image = camera.liveView {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(x: -1, y: 1) // the preview is mirrored; Shots are not
                        .accessibilityIdentifier("liveView")
                } else if heightClass == .compact {
                    ScrollView { setupHint }
                } else {
                    setupHint
                }
                if camera.isCapturing {
                    ProgressView().controlSize(.large).tint(.white)
                }
                if let started = hdmi.recordingStarted {
                    VStack {
                        recordingBadge(since: started)
                        Spacer()
                    }
                    .padding()
                }
                if gif.isCapturing {
                    VStack {
                        Label("GIF", systemImage: "square.stack.3d.forward.dottedline")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.purple, in: Capsule())
                            .accessibilityIdentifier("gifBadge")
                        Spacer()
                    }
                    .padding()
                }
            }
            controls
            if showLog { logPanel }
        }
        .overlay {
            if latencyProbe.active {
                (latencyProbe.white ? Color.white : Color.black).ignoresSafeArea()
            }
        }
        .task {
            await camera.start()
            hdmi.log = { [weak camera] in camera?.append("HDMI: \($0)") }
            gif.log = { [weak camera] in camera?.append("GIF: \($0)") }
            await hdmi.start()
            if LaunchOptions.latencyProbe {
                latencyProbe.log = { [weak camera] in camera?.append("Probe: \($0)") }
                camera.onLiveViewFrame = { [weak latencyProbe] luma, t in latencyProbe?.frame("USB", luma: luma, at: t) }
                hdmi.onFrame = { [weak latencyProbe] luma, t in latencyProbe?.frame("HDMI", luma: luma, at: t) }
                // Give both feeds a few seconds to start before flashing.
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                await latencyProbe.run()
            }
        }
        .onChange(of: hdmi.deviceName) { _, name in
            // The HDMI feed is the better preview; stop polling USB live view while it's up.
            camera.liveViewPaused = name != nil && !LaunchOptions.keepUSBLiveView
            if name == nil, mode == .video { mode = .photo }
        }
    }

    private var header: some View {
        HStack {
            Circle()
                .fill(camera.isReady ? .green : .orange)
                .frame(width: 10, height: 10)
            Text(camera.cameraName ?? "No camera")
                .font(.headline)
            Text(camera.status)
                .lineLimit(widthClass == .compact ? 1 : nil)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("status")
            if let name = hdmi.deviceName {
                Label(name, systemImage: "cable.connector")
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.green.opacity(0.2), in: Capsule())
                    .accessibilityIdentifier("hdmiDevice")
                Picker("Card fps", selection: $hdmi.cardFrameRate) {
                    Text("Auto").tag(0)
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                .pickerStyle(.menu)
                .disabled(hdmi.isRecording)
                .accessibilityIdentifier("cardFrameRate")
            }
            Spacer()
            if camera.isReady, hdmi.deviceName == nil {
                Text(String(format: "%.1f fps", camera.fps))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Toggle("Log", isOn: $showLog)
                .toggleStyle(.button)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    private var setupHint: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Connect a Sony camera over USB-C")
                .font(.title2.bold())
            Text("• Camera menu → Setup → USB Connection → **PC Remote**")
            Text("• A7 III: PC Remote Settings → Still Img. Save Dest. → **PC+Camera**")
            Text("• Turn the camera on, then plug it into the iPad")
            Text("• For video: camera HDMI → capture card → USB-C hub → iPad")
        }
        .foregroundStyle(.white)
        .padding()
    }

    private func recordingBadge(since start: Date) -> some View {
        TimelineView(.periodic(from: start, by: 1)) { context in
            let seconds = Int(context.date.timeIntervalSince(start))
            Label(String(format: "REC %d:%02d", seconds / 60, seconds % 60), systemImage: "record.circle")
                .font(.headline.monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.red, in: Capsule())
                .accessibilityIdentifier("recordingBadge")
        }
    }

    private var shutterEnabled: Bool {
        switch mode {
        case .photo: return camera.isReady && !camera.isCapturing
        case .video: return hdmi.canRecord
        case .gif: return !gif.isCapturing && !hdmi.isRecording && (hdmi.deviceName != nil || camera.liveView != nil)
        }
    }

    private var controls: some View {
        let layout = widthClass == .compact ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 24))
        return layout {
            Group {
                if mode == .gif, let frame = gif.lastFrame {
                    Image(uiImage: frame)
                        .resizable()
                        .scaledToFill()
                } else if let photo = camera.lastPhoto {
                    Image(uiImage: photo)
                        .resizable()
                        .scaledToFill()
                        .accessibilityIdentifier("lastPhoto")
                } else {
                    Color.gray.opacity(0.2)
                }
            }
            .frame(width: widthClass == .compact ? 64 : 120, height: widthClass == .compact ? 54 : 80)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 8) {
                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: widthClass == .compact ? 160 : 260)
                .disabled(hdmi.isRecording || gif.isCapturing)
                .accessibilityIdentifier("mode")
                Text("Photos: \(camera.photoCount) · Videos: \(hdmi.videoCount) · GIFs: \(gif.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
                    .accessibilityIdentifier("counts")
                if let status = { switch mode { case .photo: camera.saveStatus; case .video: hdmi.saveStatus; case .gif: gif.saveStatus } }() {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                        .accessibilityIdentifier("saveStatus")
                }
            }

            Spacer()

            Button {
                switch mode {
                case .photo: camera.takePhoto()
                case .video: hdmi.toggleRecording()
                case .gif: gif.capture(hdmi: hdmi, camera: camera)
                }
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(.white, lineWidth: 4)
                        .frame(width: 84, height: 84)
                    if hdmi.isRecording {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(.red)
                            .frame(width: 32, height: 32)
                    } else {
                        Circle()
                            .fill(shutterEnabled ? .red : .gray)
                            .frame(width: mode == .video ? 52 : 72, height: mode == .video ? 52 : 72)
                    }
                }
            }
            .disabled(!shutterEnabled)
            .accessibilityLabel(mode == .video ? (hdmi.isRecording ? "Stop recording" : "Start recording") : "Take photo")
            .accessibilityIdentifier("shutter")

            Spacer()
            if widthClass != .compact { Color.clear.frame(width: 320, height: 80) }
        }
        .padding(widthClass == .compact ? 8 : 16)
        .background(.black.opacity(0.9))
    }

    private var logPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Log").font(.caption.bold())
                Spacer()
                Button("Copy all") { UIPasteboard.general.string = camera.logText }
                    .font(.caption)
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(camera.log) { line in
                            Text(line.text)
                                .font(.system(.caption2, design: .monospaced))
                                .textSelection(.enabled)
                                .id(line.id)
                        }
                    }
                    .padding(.horizontal)
                }
                .onChange(of: camera.log.count) {
                    if let last = camera.log.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .frame(height: heightClass == .compact ? 100 : 220)
        .background(Color(.secondarySystemBackground))
    }
}
