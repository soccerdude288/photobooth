import SwiftUI

/// Thank you: the blurred, dimmed live preview, a yellow check, "Thank you!"
/// and "Next group, you're up". Ends every Session (~3 s).
struct ThankYouScreen: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(AppEnvironment.self) private var env
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.guestMetrics) private var m

    @State private var appeared = false

    var body: some View {
        ZStack {
            PhotoBlurredBackdrop(radius: 40, dim: 0.35) { LivePreviewLayer() }
            ThemeAtmosphere()

            VStack(spacing: m.scaled(28)) {
                HostLogoView(maxHeight: 130, place: .thankYou)
                Image(systemName: "checkmark.circle.fill")
                    .font(theme.symbol(150, weight: .regular))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(theme.accentInk, theme.accent)
                    .symbolEffect(.bounce, value: appeared)
                    .accessibilityHidden(true)
                Text("Looking good!")
                    .font(theme.display(136))
                    .tracking(m.scaled(-2.7))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text("Next group, step right up")
                    .font(theme.body(40, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
            }
            .padding(m.pick(EdgeInsets(top: 48, leading: 48, bottom: 48, trailing: 48), compact: m.insets))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.ThankYou")
        .contentShape(Rectangle())
        .onTapGesture { flow.skipThankYou() }
        .onAppear {
            if !reduceMotion, !flow.isPinned { appeared = true }
        }
    }
}
