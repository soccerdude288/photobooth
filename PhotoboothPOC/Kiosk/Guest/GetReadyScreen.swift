import SwiftUI

/// A bounded prompt above the countdown keeps long Event names clear of the ring.
struct GetReadyScreen: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(\.cameraPlacement) private var cameraPlacement
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.guestMetrics) private var m
    @Environment(AppEnvironment.self) private var env
    @State private var ringFraction: Double = 1

    private var remaining: Int {
        if case .getReady(let remaining) = flow.screen { return remaining }
        return 0
    }
    private var total: Int { max(flow.timings.getReadySeconds, remaining) }

    var body: some View {
        Group {
            if m.isPortrait { portrait } else { landscape }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.GetReady")
        .onChange(of: remaining, initial: true) { _, newValue in secondStarted(remaining: newValue) }
    }

    private var portrait: some View {
        PortraitStage(aspect: env.portraitPreviewAspect) {
            PortraitCameraCue()
        } picture: {
            LivePreviewLayer()
        } deck: {
            VStack(spacing: m.pick(24, compact: 12)) {
                Text(flow.event.guestbookPrompt)
                    .font(theme.display(44))
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("guestbookPrompt")
                PortraitCountdownDeck(remaining: remaining, fraction: ringFraction, identifier: "getReadyDigits") {
                    EmptyView()
                } trailing: {
                    EmptyView()
                } foot: {
                    PortraitCaptureFoot {
                        Text("Up to \(flow.recordingLimitSeconds) seconds")
                            .font(theme.body(.caption, weight: .semibold))
                            .foregroundStyle(theme.ink.opacity(0.85))
                    }
                }
            }
        }
    }

    private var landscape: some View {
        ZStack {
            LivePreviewLayer()
            ThemeAtmosphere()
            VStack(spacing: m.scaled(24)) {
                promptCard
                    .frame(maxWidth: promptWidth)
                    .frame(height: m.pick(210, compact: 112))
                Spacer(minLength: 0)
                ZStack {
                    PhotoCountdownRing(fraction: ringFraction, lineWidth: m.scaled(theme.ringThickness))
                    Text("\(remaining)")
                        .font(theme.countdownNumeral(ring * 250 / 370))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .shadow(color: theme.glow.opacity(0.8), radius: m.scaled(30))
                        .contentTransition(.numericText(countsDown: true))
                        .animation(reduceMotion ? nil : theme.countdownMotion, value: remaining)
                        .accessibilityLabel("\(remaining)")
                        .accessibilityIdentifier("getReadyDigits")
                }
                .frame(width: ring, height: ring)
                .frame(maxWidth: .infinity, alignment: cameraPlacement == .left ? .leading : cameraPlacement == .right ? .trailing : .center)
                .padding(.horizontal, m.pick(72, compact: m.insets.leading))
                Spacer(minLength: 0)
            }
            .padding(.top, m.pick(50, compact: m.insets.top))
            .padding(.bottom, m.pick(36, compact: m.insets.bottom))
        }
        .startOverControl(cameraPlacement)
    }

    /// On a phone the ring takes most of the height the prompt card leaves.
    private var ring: CGFloat { m.pick(370, compact: (m.content.height - 112) * 0.85) }

    /// On a phone the card spans the content, less the Status Light's corner on both sides so it stays centred.
    private var promptWidth: CGFloat {
        m.pick(1000, compact: m.size.width - 2 * (m.size.width - m.statusLightCenter.x + 30))
    }

    private var promptCard: some View {
        VStack(spacing: m.pick(12, compact: 4)) {
            Text(flow.event.guestbookPrompt)
                .font(theme.display(62))
                .lineLimit(2)
                .minimumScaleFactor(0.52)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: m.pick(124, compact: 70))
            Label("\(cameraPlacement.lookCopy), up to \(flow.recordingLimitSeconds) seconds", systemImage: cameraPlacement.arrowSymbol)
                .font(theme.body(27, weight: .semibold))
                .foregroundStyle(.white.opacity(0.82))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, m.scaled(32))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: m.scaled(theme.cornerRadius)))
        .overlay { RoundedRectangle(cornerRadius: m.scaled(theme.cornerRadius)).strokeBorder(theme.accent.opacity(0.55), lineWidth: 1.5) }
        .shadow(color: theme.glow.opacity(0.35), radius: m.scaled(36), y: m.scaled(12))
        .accessibilityIdentifier("guestbookPrompt")
    }

    private func secondStarted(remaining: Int) {
        var snap = Transaction(); snap.disablesAnimations = true
        withTransaction(snap) { ringFraction = PhotoScreenText.ringFraction(remaining: remaining, total: total) }
        guard !reduceMotion, !flow.isPinned else { return }
        withAnimation(.linear(duration: 1)) {
            ringFraction = PhotoScreenText.ringFraction(remaining: remaining - 1, total: total)
        }
    }
}
