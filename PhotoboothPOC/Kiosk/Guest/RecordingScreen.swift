import SwiftUI

/// Recording: the mirrored preview, a red "0:18 left" capsule, a red
/// progress bar over `flow.recordingLimitSeconds` and a big yellow "Done" (`flow.finishRecording()`).
struct RecordingScreen: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(AppEnvironment.self) private var env
    @Environment(\.guestMetrics) private var m

    private static let red = Color(uiColor: .systemRed)

    private var elapsed: Int {
        if case .recording(let elapsed) = flow.screen { return elapsed }
        return 0
    }

    private var secondsLeft: Int { flow.recordingSecondsLeft ?? 0 }

    var body: some View {
        Group {
            if m.isPortrait { portrait } else { landscape }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.Recording")
    }

    private var portrait: some View {
        PortraitStage(aspect: env.portraitPreviewAspect) {
            PortraitCameraCue()
        } picture: {
            LivePreviewLayer()
        } deck: {
            VStack(spacing: m.pick(30, compact: 18)) {
                Spacer(minLength: 0)
                timeLeftCapsule
                progress.frame(maxWidth: m.pick(680, compact: .infinity))
                Spacer(minLength: 0)
                doneButton
            }
        }
    }

    private var progress: some View {
        PhotoProgressBar(
            fraction: Double(elapsed) / Double(max(flow.recordingLimitSeconds, 1)),
            height: m.pick(12, compact: 8), trackOpacity: 0.45, fill: Self.red)
            .animation(.linear(duration: 1), value: elapsed)
    }

    private var landscape: some View {
        ZStack {
            LivePreviewLayer()
            ThemeAtmosphere()

            VStack {
                timeLeftCapsule.padding(.top, m.pick(32, compact: m.insets.top))
                Spacer()
                VStack(spacing: m.pick(28, compact: 18)) {
                    progress.frame(width: m.pick(720, compact: m.content.width * 0.6))
                    doneButton
                }
                .padding(.bottom, m.pick(48, compact: m.insets.bottom))
            }
        }
    }

    private var timeLeftCapsule: some View {
        HStack(spacing: m.scaled(18)) {
            Circle().fill(.white).frame(width: m.pick(22, compact: 12), height: m.pick(22, compact: 12))
            Text(Self.clock(secondsLeft))
                .font(theme.symbol(56, weight: .bold))
                .monospacedDigit()
                .accessibilityIdentifier("recordingTimeLeft")
            Text("left")
                .font(theme.symbol(32, weight: .semibold))
                .opacity(0.9)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, m.pick(36, compact: 22))
        .frame(height: m.pick(88, compact: 52))
        .background(Self.red, in: .capsule)
        .shadow(color: .black.opacity(0.35), radius: m.scaled(16), y: m.scaled(8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(secondsLeft) seconds left")
    }

    private var doneButton: some View {
        Button { flow.finishRecording() } label: {
            HStack(spacing: m.scaled(20)) {
                Image(systemName: "stop.fill").font(theme.symbol(48, weight: .regular))
                Text("Done").font(theme.symbol(72, weight: .bold))
            }
            .foregroundStyle(theme.accentInk)
            // Still the biggest target on the phone: wider than tall, well past a thumb.
            .frame(width: m.isPortrait ? min(m.content.width, 560) : m.pick(440, compact: 260), height: m.pick(168, compact: max(88, m.buttonHeight * 1.35)))
            .background(theme.accent, in: .capsule)
            .contentShape(.capsule)
            .shadow(color: .black.opacity(0.4), radius: m.scaled(20), y: m.scaled(12))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("doneButton")
    }

    /// "0:18".
    static func clock(_ seconds: Int) -> String {
        "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }
}
