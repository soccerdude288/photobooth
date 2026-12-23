import SwiftUI

/// The actions at the foot of an upright guest screen: one full-width primary button in the Look's
/// shape, and a row of equal glass buttons, all within thumb reach.
struct PortraitActions<Primary: View, Secondary: View>: View {
    @Environment(\.guestMetrics) private var m
    @ViewBuilder var primary: () -> Primary
    @ViewBuilder var secondary: () -> Secondary

    var body: some View {
        let gap = m.pick(CGFloat(18), compact: 10)
        VStack(spacing: gap) {
            primary()
            GlassEffectContainer(spacing: gap) {
                HStack(spacing: gap) { secondary() }
            }
        }
        .frame(maxWidth: m.pick(680, compact: .infinity))
    }
}

/// A full-width primary button: solid accent, never glass.
struct PortraitPrimaryButton: View {
    let title: String
    let symbol: String
    let identifier: String
    let action: () -> Void

    @Environment(\.guestMetrics) private var m
    @State private var taps = 0

    var body: some View {
        Button {
            taps += 1
            action()
        } label: {
            HStack(spacing: m.pick(18, compact: 10)) {
                Image(systemName: symbol)
                Text(title)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.boothPrimary)
        .sensoryFeedback(.impact(weight: .medium), trigger: taps)
        .accessibilityIdentifier(identifier)
    }
}

/// One of a row of equal secondary buttons: its symbol over its name, on glass.
struct PortraitGlassButton: View {
    let title: String
    let symbol: String
    let identifier: String
    let action: () -> Void

    @Environment(\.boothTheme) private var theme
    @Environment(\.guestMetrics) private var m

    var body: some View {
        Button(action: action) {
            VStack(spacing: m.pick(8, compact: 4)) {
                Image(systemName: symbol)
                    .font(theme.symbol(34))
                    .foregroundStyle(theme.accent)
                    .frame(height: m.pick(40, compact: 24))
                Text(title)
                    .font(theme.body(.caption, weight: .semibold))
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.horizontal, m.pick(14, compact: 8))
            .frame(maxWidth: .infinity, minHeight: m.pick(116, compact: 68))
            .contentShape(Rectangle())
        }
        .buttonStyle(PortraitGlassStyle())
        .accessibilityIdentifier(identifier)
    }
}

struct PortraitGlassStyle: ButtonStyle {
    @Environment(\.guestMetrics) private var m
    @Environment(\.boothTheme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        if theme.buttonShape == .placeCard {
            let plate = NotchedPlate(radius: m.pick(12, compact: 8))
            configuration.label
                .background {
                    ZStack {
                        plate.fill(theme.card.opacity(0.98))
                        plate.stroke(theme.accent.opacity(0.62), lineWidth: 1.4).padding(0.7)
                        plate.stroke(theme.accent.opacity(0.28), lineWidth: 0.85).padding(m.pick(6, compact: 4))
                    }
                    .shadow(color: theme.ink.opacity(0.08), radius: m.scaled(6), y: m.scaled(2))
                }
                .contentShape(plate)
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed) { _, pressed in pressed }
        } else {
            let shape = RoundedRectangle(cornerRadius: m.pick(34, compact: 22), style: .continuous)
            configuration.label
                .glassEffect(.regular.tint(theme.card.opacity(0.45)).interactive(), in: shape)
                .overlay { shape.strokeBorder(theme.accent.opacity(0.3), lineWidth: 1).allowsHitTesting(false) }
                .opacity(configuration.isPressed ? 0.85 : 1)
                .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed) { _, pressed in pressed }
        }
    }
}
