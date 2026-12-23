import SwiftUI

struct SessionChoiceScreen: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.guestMetrics) private var m
    let kind: SessionKind
    @State private var appeared = false

    var body: some View {
        ZStack {
            LivePreviewLayer().blur(radius: 14)
            ThemeAtmosphere()
            theme.ground.opacity(0.32).ignoresSafeArea()
            VStack(spacing: m.scaled(38)) {
                VStack(spacing: m.scaled(8)) {
                    Text(kind == .photo ? "CHOOSE YOUR PHOTO" : "CHOOSE YOUR GIF")
                        .font(theme.body(22, weight: .bold))
                        .tracking(m.pick(4, compact: 3))
                        .foregroundStyle(theme.accent)
                    Text(kind == .photo ? "Make it yours" : "Make it move")
                        .font(theme.display(78))
                        .foregroundStyle(.white)
                }
                tileStack {
                    if kind == .photo {
                        GuestThemeChoice(title: "Single", detail: "1 Shot", symbol: "photo", prominent: true,
                                         width: tileSize.width, height: tileSize.height) { flow.choosePhoto(.single) }
                            .accessibilityIdentifier("singleButton")
                        GuestThemeChoice(title: "Collage", detail: "3 Shots", symbol: "square.grid.2x2", prominent: false,
                                         width: tileSize.width, height: tileSize.height) { flow.choosePhoto(.collage) }
                            .accessibilityIdentifier("collageButton")
                    } else {
                        GuestThemeChoice(title: "Stop-motion", detail: "5 poses", symbol: "square.stack", prominent: true,
                                         width: tileSize.width, height: tileSize.height) { flow.chooseGif(.stopMotion) }
                            .accessibilityIdentifier("stopMotionButton")
                        GuestThemeChoice(title: "Boomerang", detail: "Back-and-forth clip", symbol: "arrow.left.arrow.right", prominent: false,
                                         width: tileSize.width, height: tileSize.height) { flow.chooseGif(.boomerang) }
                            .accessibilityIdentifier("boomerangButton")
                    }
                }
            }
            .opacity(appeared ? 1 : 0)
            .scaleEffect(appeared ? 1 : 0.97)
            VStack {
                HStack {
                    Button { flow.cancelSession() } label: {
                        Label("Back", systemImage: "chevron.left")
                            .font(theme.body(34, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, m.pick(0, compact: 18))
                            .frame(minWidth: m.scaled(190), minHeight: m.buttonHeight)
                            .background(.ultraThinMaterial, in: .capsule)
                            .overlay { Capsule().strokeBorder(theme.accent.opacity(0.5), lineWidth: 1.5) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("backButton")
                    Spacer()
                }
                Spacer()
            }
            .padding(.leading, m.pick(52, compact: m.insets.leading))
            .padding(.top, m.pick(m.isPortrait ? m.insets.top : 34, compact: m.insets.top))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(kind == .photo ? "screen.PhotoChoice" : "screen.GifChoice")
        .onAppear {
            if flow.isPinned || reduceMotion { appeared = true }
            else { withAnimation(.easeOut(duration: 0.42)) { appeared = true } }
        }
    }

    private var tileStack: AnyLayout {
        m.isPortrait ? AnyLayout(VStackLayout(spacing: tileSpacing)) : AnyLayout(HStackLayout(spacing: tileSpacing))
    }

    private var tileSpacing: CGFloat { m.pick(24, compact: 14) }

    /// Two big tiles; on a phone in landscape they share the content width (the button style pads each label).
    private var tileSize: CGSize {
        if m.isPortrait {
            return CGSize(width: min(m.content.width - 2 * m.buttonPadding, 560), height: m.pick(245, compact: 150))
        }
        guard m.isCompact else { return CGSize(width: 490, height: 245) }
        return CGSize(width: (m.content.width - tileSpacing) / 2 - 2 * m.buttonPadding, height: 150)
    }
}
