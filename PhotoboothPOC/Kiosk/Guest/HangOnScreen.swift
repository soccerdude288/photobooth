import SwiftUI

/// Hang on: the camera dropped mid-Session. A spinner, "Hang on a sec…" and
/// "We'll pick up right where we left off" in a glass card over the blurred last frame: the
/// last Shot (never mirrored) or, before any Shot, the blurred preview. After a while
/// (`flow.hangOnStartOverAvailable`) the card offers Start over. No tech words.
struct HangOnScreen: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(AppEnvironment.self) private var env
    @Environment(\.guestMetrics) private var m

    var body: some View {
        ZStack {
            PhotoBlurredBackdrop(radius: 24, dim: 0.35) {
                if let image = flow.lastShotImage {
                    PhotoFillImage(image: image)
                } else {
                    LivePreviewLayer()
                }
            }

            ThemeAtmosphere()
            VStack(spacing: m.scaled(28)) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.large)
                    .tint(.white)
                    .scaleEffect(m.pick(2.4, compact: 1.4))
                    .frame(width: m.pick(96, compact: 56), height: m.pick(96, compact: 56))
                    .accessibilityLabel("Waiting")
                Text("Hang on a sec…")
                    .font(theme.display(88))
                    .tracking(m.scaled(-0.9))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("We'll pick up right where we left off")
                    .font(theme.body(36, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                // Only once Hang on has lasted a while (pinned previews show it for screenshots).
                if flow.hangOnStartOverAvailable || flow.isPinned {
                    StartOverButton()
                        .padding(.vertical, -m.pick(26, compact: 12))
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: BoothMotion.base), value: flow.hangOnStartOverAvailable)
            .padding(.vertical, m.scaled(56))
            .padding(.horizontal, m.scaled(80))
            .glassEffect(.regular, in: .rect(cornerRadius: m.scaled(theme.cornerRadius)))
            .shadow(color: .black.opacity(0.4), radius: m.scaled(30), y: m.scaled(20))
            .padding(m.pick(EdgeInsets(top: 48, leading: 48, bottom: 48, trailing: 48), compact: m.insets))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.HangOn")
    }
}
