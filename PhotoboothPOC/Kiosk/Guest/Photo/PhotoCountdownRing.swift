import SwiftUI

/// The Countdown ring: a dark translucent disc with a faint track and a
/// yellow arc that drains clockwise from 12 o'clock as `fraction` falls to 0.
struct PhotoCountdownRing: View {
    @Environment(\.boothTheme) private var theme
    @Environment(\.guestMetrics) private var m
    /// 1 = full, 0 = empty.
    var fraction: Double
    /// At booth size; thinner on a phone's smaller ring.
    var lineWidth: CGFloat = 16
    /// True when the ring sits over the Look's ground (portrait deck) rather than live camera video.
    var onGround: Bool = false

    var body: some View {
        let lineWidth = m.pick(lineWidth, compact: max(6, (lineWidth * 0.6).rounded()))
        ZStack {
            if onGround && theme.isLightGround {
                Circle().fill(theme.card.opacity(0.92))
                Circle().stroke(theme.accent.opacity(0.22), lineWidth: lineWidth)
                Circle().stroke(theme.accent.opacity(0.32), lineWidth: 1.25).padding(-lineWidth * 0.9)
            } else {
                Circle().fill(theme.scrim.opacity(0.42))
                Circle().stroke(.white.opacity(0.22), lineWidth: lineWidth)
            }
            Circle()
                .trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(theme.accent, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .shadow(color: theme.glow.opacity(theme.isLightGround && onGround ? 0.22 : 0.38), radius: m.scaled(28))
        .accessibilityHidden(true)
    }
}
