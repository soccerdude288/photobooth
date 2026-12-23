import SwiftUI

/// A decoded Composite or GIF, drawn from the pre-decoded thumbnails.
private struct RecentMediaView: UIViewRepresentable {
    let media: RecentMedia

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        if media.isAnimated {
            view.animationImages = media.frames
            view.animationDuration = media.duration
            view.startAnimating()
        } else {
            view.stopAnimating()
            view.animationImages = nil
            view.image = media.still
        }
    }
}

/// A tilted, print-style card showing one recent item with the Event's theme.
struct RecentPrintCard: View {
    @Environment(\.boothTheme) private var theme
    @Environment(\.guestMetrics) private var m
    let media: RecentMedia
    var caption: String = "Recently at the booth"
    /// Width of the card's picture area at booth size; its height follows the item's shape
    /// (bounded to `maxHeight`). Both shrink with the window.
    var width: CGFloat = 220
    var maxHeight: CGFloat = 280
    /// The most room the whole card (picture, border and caption) may take, in window points.
    var maxCardHeight: CGFloat = .infinity
    var tilt: Double = -4

    /// The card's border on a phone: thinner than the booth's 12 pt, but still a print's edge.
    private static func border(_ m: GuestMetrics) -> CGFloat { m.pick(12, compact: 7) }

    /// The widest the card gets on a phone (picture plus border), for keeping other content clear.
    static func compactWidth(boothWidth: CGFloat, metrics m: GuestMetrics) -> CGFloat {
        m.scaled(boothWidth) + 2 * border(m)
    }

    var body: some View {
        let ratio = media.aspectRatio
        let border = Self.border(m)
        // A tall Photo strip must not outgrow its room, or it grows the whole screen with it.
        let captionLines: CGFloat = m.isCompact ? 2 : 1
        let chrome = 2 * border + m.pick(10, compact: 5) + captionLines * m.type(max(width / 14, 12)) * 1.3
        let pictureMaxHeight = max(40, min(m.scaled(maxHeight), maxCardHeight - chrome))
        let pictureWidth = min(m.scaled(width), pictureMaxHeight * ratio)
        let pictureHeight = pictureWidth / ratio
        VStack(spacing: m.pick(10, compact: 5)) {
            RecentMediaView(media: media)
                .frame(width: pictureWidth, height: pictureHeight)
                .clipShape(RoundedRectangle(cornerRadius: max(m.scaled(theme.cornerRadius / 6), 3)))
            Text(caption.uppercased())
                .font(theme.body(max(width / 14, 12), weight: .bold))
                .tracking(m.pick(2, compact: 1))
                .foregroundStyle(theme.scrim)
                // A phone's small card can't fit the caption at a readable size on one line.
                .multilineTextAlignment(.center)
                .lineLimit(m.isCompact ? 2 : 1)
                .minimumScaleFactor(0.6)
        }
        .padding(.horizontal, border)
        .padding(.top, border)
        .padding(.bottom, border)
        .frame(width: pictureWidth + 2 * border)
        .background(
            RoundedRectangle(cornerRadius: max(m.scaled(theme.cornerRadius / 5), 4)).fill(theme.flash)
                .overlay {
                    if theme.isLightGround {
                        RoundedRectangle(cornerRadius: max(m.scaled(theme.cornerRadius / 5), 4))
                            .stroke(theme.accent.opacity(0.28), lineWidth: 1)
                    }
                }
        )
        .overlay(alignment: .topTrailing) {
            Circle().fill(theme.accent).frame(width: m.pick(14, compact: 8), height: m.pick(14, compact: 8)).padding(m.pick(8, compact: 4))
        }
        .shadow(color: theme.isLightGround ? theme.ink.opacity(0.18) : .black.opacity(0.5),
                radius: m.scaled(theme.isLightGround ? 14 : 20), y: m.scaled(theme.isLightGround ? 6 : 10))
        .rotationEffect(.degrees(tilt))
    }
}

/// The corner card on the Attract Screen: cycles through recent items, crossfading.
struct RecentlyAtBoothCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: AttractRecentsModel
    /// The card's picture width at booth size.
    var width: CGFloat = 220
    /// The room the card has, in window points.
    var maxHeight: CGFloat = .infinity

    var body: some View {
        ZStack {
            if let item = model.current, let media = model.currentMedia {
                RecentPrintCard(media: media, width: width, maxCardHeight: maxHeight)
                    .id(item.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: reduceMotion ? 0.01 : 0.8), value: model.current?.id)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Full-screen showcase over the (dimmed) live preview. Any touch ends it; the Status Light is
/// drawn above every guest screen, so it stays visible.
struct AttractShowcase: View {
    @Environment(\.boothTheme) private var theme
    @Environment(\.guestMetrics) private var m
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: AttractRecentsModel
    let onTouch: () -> Void

    var body: some View {
        ZStack {
            LookGround()
            // A phone is too short to stack them: the card beside the heading and the cue.
            if m.isShort {
                HStack(spacing: m.scaled(70)) {
                    card.frame(height: m.content.height)
                    VStack(alignment: .leading, spacing: 18) {
                        heading
                        cue
                    }
                }
                .padding(.leading, m.insets.leading)
                .padding(.trailing, m.insets.trailing)
            } else if m.isPortrait {
                VStack(spacing: m.pick(44, compact: 26)) {
                    heading
                    card.frame(height: m.content.height * 0.6)
                    cue
                }
                .padding(m.insets)
            } else {
                VStack(spacing: 34) {
                    heading
                    card.frame(height: 540)
                    cue
                }
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in onTouch() })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tap to start")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("attractShowcase")
        .accessibilityAction { onTouch() }
    }

    private var heading: some View {
        Text("MADE AT THE BOOTH")
            .font(theme.body(.caption, weight: .bold))
            .tracking(m.pick(6, compact: 4))
            .foregroundStyle(theme.accent)
    }

    private var card: some View {
        ZStack {
            if let item = model.current, let media = model.currentMedia {
                RecentPrintCard(media: media, caption: "Your turn next", width: m.isPortrait ? 640 : 560,
                                maxHeight: m.isPortrait ? .infinity : m.pick(470, compact: 560),
                                maxCardHeight: m.isPortrait ? m.content.height * 0.6 : .infinity, tilt: -2.5)
                    .id(item.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: reduceMotion ? 0.01 : 0.9), value: model.current?.id)
    }

    private var cue: some View {
        Label("Tap to start", systemImage: "hand.tap.fill")
            .font(theme.display(.title))
            .foregroundStyle(theme.accentInk)
            .padding(.horizontal, m.pick(54, compact: 28))
            .frame(minHeight: m.buttonHeight)
            .background(Capsule().fill(theme.accent))
            .boothPulse()
    }
}
