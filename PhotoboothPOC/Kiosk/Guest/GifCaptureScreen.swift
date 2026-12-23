import SwiftUI

/// GIF countdown and frame capture share one preview, with themed ring and per-frame flash.
struct GifCaptureScreen: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(\.cameraPlacement) private var cameraPlacement
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.guestMetrics) private var m
    @Environment(AppEnvironment.self) private var env
    @State private var ringFraction: Double = 1
    @State private var flash = false
    @State private var boomerangProgress = 0.0
    @State private var recordingPulse = false

    private var style: GifStyle { flow.isPinned ? (KioskLaunch.previewGifStyle ?? flow.gifStyle) : flow.gifStyle }
    private var explainer: String {
        style == .stopMotion ? "5 photos, 1 second apart — new pose each time!" : "2 seconds of video that plays back and forth — keep moving!"
    }

    var body: some View {
        ZStack {
            if m.isPortrait {
                portrait
            } else {
                LivePreviewLayer()
                ThemeAtmosphere()
            }
            if flash {
                theme.flash.opacity(reduceMotion ? 0.16 : 0.58)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            if !m.isPortrait { landscapeControls }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.GifCapture")
        .onChange(of: flow.screen, initial: true) { _, next in
            if case .gifCountdown(let remaining) = next {
                let total = max(flow.timings.gifCountdownSeconds, 1)
                ringFraction = PhotoScreenText.ringFraction(remaining: remaining, total: total)
            }
            guard case .gifCapture(_, let total) = next else { return }
            if total == 0 {
                boomerangProgress = flow.isPinned ? (flow.gifBanner == .done ? 1 : 0.58) : 0
                if !flow.isPinned { withAnimation(.linear(duration: 2)) { boomerangProgress = 1 } }
            }
        }
        // A Stop-motion pose flashes when its burst is taken, not when its screen appears.
        .onChange(of: flow.gifPosesTaken) { _, taken in
            guard taken > 0, !flow.isPinned else { return }
            flash = true
            Task {
                try? await Task.sleep(for: .milliseconds(130))
                flash = false
            }
        }
    }

    // MARK: Portrait

    private var portrait: some View {
        PortraitStage(aspect: env.portraitPreviewAspect) {
            HStack(spacing: m.pick(16, compact: 8)) {
                PortraitCameraCue()
                if case .gifCapture(_, 0) = flow.screen, flow.gifBanner == .recording { recordingBadge.transition(.opacity) }
            }
        } picture: {
            LivePreviewLayer()
        } deck: {
            switch flow.screen {
            case .gifCountdown(let remaining):
                PortraitCountdownDeck(remaining: remaining, fraction: ringFraction, identifier: "gifCountdownDigits") {
                    if PoseHintRules.isVisible(enabled: flow.event.poseHints, remaining: remaining), let hint = flow.currentPoseHint {
                        PoseHintCard(hint: hint, pinned: flow.isPinned).transition(.opacity)
                    }
                } trailing: {
                    EmptyView()
                } foot: {
                    PortraitCaptureFoot { explainerText }
                }
            case .gifCapture(let frame, let total):
                capturePanel(frame: frame, total: total)
                    .frame(maxHeight: .infinity)
            default: EmptyView()
            }
        }
    }

    private var explainerText: some View {
        Text(explainer)
            .font(theme.body(.caption, weight: .semibold))
            .foregroundStyle(theme.ink)
            .lineLimit(3)
            .minimumScaleFactor(0.8)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Landscape

    private var landscapeControls: some View {
        ZStack {
            switch flow.screen {
            case .gifCountdown(let remaining):
                countdown(remaining)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .startOverControl(cameraPlacement)
                if PoseHintRules.isVisible(enabled: flow.event.poseHints, remaining: remaining),
                   let hint = flow.currentPoseHint {
                    PoseHintCard(hint: hint, pinned: flow.isPinned, maxFigureHeight: cameraPlacement == .below ? 110 : 160)
                        .poseHintPlacement(cameraPlacement, extraTop: cameraPlacement == .below ? 58 : 0)
                        .transition(.opacity)
                }
            case .gifCapture(let frame, let total): capture(frame: frame, total: total)
            default: EmptyView()
            }
        }
    }

    /// Red REC while a Boomerang records.
    private var recordingBadge: some View {
        HStack(spacing: m.scaled(12)) {
            Circle()
                .fill(.white)
                .frame(width: m.pick(18, compact: 12), height: m.pick(18, compact: 12))
                .opacity(recordingPulse ? 0.35 : 1)
            Text("REC")
                .font(theme.body(30, weight: .heavy))
                .tracking(m.scaled(3))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, m.scaled(24))
        .frame(height: m.pick(62, compact: 38))
        .background(Color(red: 0.86, green: 0.1, blue: 0.12), in: .capsule)
        .shadow(color: .red.opacity(0.55), radius: m.scaled(18))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recording")
        .accessibilityIdentifier("gif.recording")
        .onAppear {
            guard !flow.isPinned, !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.5).repeatForever(autoreverses: true)) { recordingPulse = true }
        }
        .onDisappear { recordingPulse = false }
    }

    private func countdown(_ remaining: Int) -> some View {
        // On a phone the ring leaves room above and below for the two capsules.
        let ring = m.pick(555, compact: m.size.height * 0.55)
        let label: CGFloat = m.pick(62, compact: 38), labelGap = label + m.scaled(31)
        let explainerHeight: CGFloat = m.pick(58, compact: 38), explainerGap = explainerHeight + m.scaled(33)
        return ZStack {
            PhotoCountdownRing(fraction: ringFraction, lineWidth: m.scaled(theme.ringThickness))
                .frame(width: ring, height: ring)
            Text("\(remaining)")
                .font(theme.countdownNumeral(ring * 2 / 3))
                .monospacedDigit()
                .foregroundStyle(.white)
                .shadow(color: theme.glow.opacity(0.9), radius: m.scaled(32))
                .contentTransition(.numericText(countsDown: true))
                .animation(reduceMotion ? nil : theme.countdownMotion, value: remaining)
        }
        .overlay(alignment: cameraPlacement == .below ? .bottom : .top) {
            Label(cameraPlacement.lookCopy, systemImage: cameraPlacement.arrowSymbol)
                .font(theme.body(28, weight: .semibold))
                .fixedSize()
                .foregroundStyle(.white)
                .padding(.horizontal, m.scaled(26))
                .frame(height: label)
                .background(.ultraThinMaterial, in: .capsule)
                .offset(y: cameraPlacement == .below ? labelGap : -labelGap)
        }
        .overlay(alignment: cameraPlacement == .below ? .top : .bottom) {
            Text(explainer)
                .font(theme.body(31, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .foregroundStyle(.white)
                .padding(.horizontal, m.scaled(28))
                .frame(width: m.pick(970, compact: m.content.width * 0.8), height: explainerHeight)
                .background(.ultraThinMaterial, in: .capsule)
                .offset(y: cameraPlacement == .below ? -explainerGap : explainerGap)
        }
        .offset(x: cameraPlacement == .left ? -m.scaled(120) : cameraPlacement == .right ? m.scaled(120) : 0)
    }

    private func capture(frame: Int, total: Int) -> some View {
        VStack {
            HStack(spacing: m.scaled(16)) {
                Label(cameraPlacement.lookCopy, systemImage: cameraPlacement.arrowSymbol)
                    .font(theme.body(27, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, m.scaled(26))
                    .frame(height: m.pick(62, compact: 38))
                    .background(.ultraThinMaterial, in: .capsule)
                if total == 0, flow.gifBanner == .recording { recordingBadge.transition(.opacity) }
            }
            .padding(.top, m.pick(34, compact: m.insets.top))
            Spacer()
            capturePanel(frame: frame, total: total)
                .padding(.bottom, m.pick(58, compact: m.insets.bottom))
        }
    }

    /// Which pose of how many, or the Boomerang's progress.
    private func capturePanel(frame: Int, total: Int) -> some View {
        let done = total == 0 && flow.gifBanner == .done
        return GuestThemePanel(padding: 28) {
                VStack(spacing: m.scaled(12)) {
                    Text(total > 0 ? "STOP-MOTION" : "BOOMERANG")
                        .font(theme.body(23, weight: .bold))
                        .tracking(m.scaled(4))
                        .foregroundStyle(theme.accent)
                    Group {
                        if done {
                            Label("Done!", systemImage: "checkmark.circle.fill")
                                .accessibilityIdentifier("gif.done")
                        } else {
                            Text(total > 0 ? "Pose \(frame) of \(total)" : "Recording… keep moving")
                        }
                    }
                    .font(theme.display(total > 0 || done ? 82 : 66))
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    if total > 0 {
                        HStack(spacing: m.pick(11, compact: 8)) {
                            ForEach(1...total, id: \.self) { index in
                                Circle().fill(index <= frame ? theme.accent : .white.opacity(0.27))
                                    .frame(width: m.pick(15, compact: 10), height: m.pick(15, compact: 10))
                            }
                        }
                    } else {
                        PhotoProgressBar(fraction: done ? 1 : boomerangProgress, height: m.pick(10, compact: 6), trackOpacity: 0.34, fill: theme.accent)
                            .frame(width: m.scaled(450))
                    }
                    Text(done ? "Here comes your GIF…" : explainer)
                        .font(theme.body(27, weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .multilineTextAlignment(.center)
                        .lineLimit(m.isPortrait ? 2 : 1)
                        .minimumScaleFactor(0.8)
                }
                .frame(minWidth: m.scaled(total > 0 ? 530 : 670))
        }
    }
}
