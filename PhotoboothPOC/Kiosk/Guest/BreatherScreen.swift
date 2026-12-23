import SwiftUI

/// Breather: no camera at all, so guests can't start. A resting screen on
/// black: a dozing camera, "The booth is taking a breather" and "Back soon" in yellow. It goes
/// back to the Attract Screen by itself when a camera returns.
struct BreatherScreen: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(AppEnvironment.self) private var env
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.guestMetrics) private var m

    var body: some View {
        ZStack {
            if theme.isLightGround {
                LookGround()
                LookMotif(animated: false).opacity(0.35)
            } else {
                theme.ground.ignoresSafeArea()
                ThemeAtmosphere()
            }
            VStack(spacing: m.scaled(36)) {
                sleepyCamera
                Text("The booth is taking a breather")
                    .font(theme.display(80))
                    .tracking(m.scaled(-0.8))
                    .foregroundStyle(theme.ink)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: m.pick(900, compact: m.content.width * 0.75))
                Text("Back soon")
                    .font(theme.body(44, weight: .semibold))
                    .foregroundStyle(theme.accent)
            }
            .padding(m.pick(EdgeInsets(top: 48, leading: 48, bottom: 48, trailing: 48), compact: m.insets))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.Breather")
    }

    /// An outlined camera with a "zzz" drifting off its top corner.
    private var sleepyCamera: some View {
        Image(systemName: "camera")
            .font(theme.symbol(132, weight: .light))
            .foregroundStyle(theme.ink.opacity(0.55))
            .overlay(alignment: .topTrailing) {
                Image(systemName: "zzz")
                    .font(theme.symbol(40, weight: .bold))
                    .foregroundStyle(theme.accent)
                    .symbolEffect(.breathe, isActive: !reduceMotion)
                    .offset(x: m.scaled(36), y: m.scaled(-44))
            }
            .frame(width: m.scaled(200), height: m.scaled(160))
            .accessibilityHidden(true)
    }
}
