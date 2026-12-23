import SwiftUI

/// Sizes of an upright guest screen over the camera: a bar, the picture in a window of its own shape,
/// and the deck of controls below it, within thumb reach and never over faces.
struct PortraitStageLayout: Equatable {
    /// The bar above the picture (the camera cue).
    let bar: CGFloat
    let gap: CGFloat
    /// The picture's window.
    let picture: CGSize

    /// - Parameter aspect: width over height of what the window shows. It's never cropped: a landscape
    ///   Main Camera gets a wide window, a front camera in an upright booth a tall one.
    init(metrics m: GuestMetrics, aspect: CGFloat) {
        bar = m.pick(60, compact: 40)
        gap = m.pick(24, compact: 14)
        let content = m.content
        // The deck keeps room for a countdown ring and a row of buttons, however tall the picture is.
        let deck = min(m.pick(380, compact: 268), content.height * 0.48)
        let tallest = max(0, content.height - bar - 2 * gap - deck)
        let width = min(content.width, tallest * max(aspect, 0.1))
        picture = CGSize(width: width, height: width / max(aspect, 0.1))
    }

    /// The deck's height: what the bar and the picture leave.
    func deckHeight(in m: GuestMetrics) -> CGFloat { max(0, m.content.height - bar - 2 * gap - picture.height) }
}

/// An upright guest screen over the camera, on the Look's ground. Every capture screen uses it, so
/// the picture stays put from countdown to flash.
struct PortraitStage<Bar: View, Picture: View, Deck: View>: View {
    @Environment(\.guestMetrics) private var m
    let aspect: CGFloat
    @ViewBuilder var bar: () -> Bar
    @ViewBuilder var picture: () -> Picture
    @ViewBuilder var deck: () -> Deck

    var body: some View {
        let layout = PortraitStageLayout(metrics: m, aspect: aspect)
        ZStack {
            LookGround()
            LookMotif(animated: false).opacity(0.45)
            VStack(spacing: layout.gap) {
                bar().frame(maxWidth: .infinity).frame(height: layout.bar)
                picture()
                    .frame(width: layout.picture.width, height: layout.picture.height)
                    .portraitWindow()
                deck().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(m.insets)
        }
    }
}

extension AppEnvironment {
    /// Width over height of a Shot from the camera the preview comes from, in an upright window:
    /// 3:2 for the Main Camera, 3:4 for the front camera.
    var portraitPreviewAspect: CGFloat {
        preview.framing?.turned(portrait: true).shotAspect ?? 3 / 2
    }
}

private struct PortraitWindow: ViewModifier {
    @Environment(\.guestMetrics) private var m
    @Environment(\.boothTheme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: m.pick(40, compact: 28), style: .continuous)
        content
            .clipShape(shape)
            .overlay { shape.strokeBorder(theme.ink.opacity(0.35), lineWidth: 1).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.4), radius: m.scaled(30), y: m.scaled(14))
            // The window itself, for UI tests: the feed inside it overflows and is clipped.
            .background {
                Color.clear
                    .accessibilityElement()
                    .accessibilityIdentifier("portraitPicture")
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    /// The rounded window a live picture shows in on an upright booth.
    func portraitWindow() -> some View { modifier(PortraitWindow()) }
}

/// "Look up at the camera", in the bar above the picture so it covers nobody.
struct PortraitCameraCue: View {
    @Environment(\.boothTheme) private var theme
    @Environment(\.cameraPlacement) private var cameraPlacement
    @Environment(\.guestMetrics) private var m

    var body: some View {
        Label(cameraPlacement.lookCopy, systemImage: cameraPlacement.arrowSymbol)
            .font(theme.body(.caption, weight: .semibold))
            .foregroundStyle(theme.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, m.pick(26, compact: 16))
            .frame(height: m.pick(58, compact: 38))
            .glassEffect(.regular, in: .capsule)
    }
}

/// The countdown in the deck: the ring with its number, and room at each side (or, under a wide
/// picture, below) for a Pose Hint and the Shots taken so far.
struct PortraitCountdownDeck<Leading: View, Trailing: View, Foot: View>: View {
    @Environment(\.boothTheme) private var theme
    @Environment(\.guestMetrics) private var m
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let remaining: Int
    let fraction: Double
    let identifier: String
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var foot: () -> Foot

    var body: some View {
        VStack(spacing: m.pick(20, compact: 12)) {
            GeometryReader { proxy in
                let size = proxy.size
                // Room under the ring for the corner pieces, so it can be as big as the deck is wide.
                let corner = m.pick(CGFloat(170), compact: 92)
                let roomy = size.height > size.width * 0.5 + corner
                let ring = roomy ? min(size.height - corner, size.width * 0.78) : min(size.height, size.width * 0.58)
                ZStack {
                    self.ring(ring)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: roomy ? .top : .center)
                    leading()
                        .frame(maxWidth: roomy ? size.width / 2 : max(0, (size.width - ring) / 2 - 6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: roomy ? .bottomLeading : .leading)
                    trailing()
                        .frame(maxWidth: roomy ? size.width / 2 : max(0, (size.width - ring) / 2 - 6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: roomy ? .bottomTrailing : .trailing)
                }
            }
            foot().frame(maxWidth: .infinity)
        }
    }

    private func ring(_ size: CGFloat) -> some View {
        ZStack {
            PhotoCountdownRing(fraction: fraction, lineWidth: theme.ringThickness, onGround: true)
                .padding(m.pick(theme.ringThickness / 2, compact: 5))
            Text("\(remaining)")
                .font(theme.countdownNumeral(size * 0.66))
                .monospacedDigit()
                .foregroundStyle(theme.ink)
                .shadow(color: theme.glow.opacity(0.8), radius: m.scaled(36))
                .contentTransition(.numericText(countsDown: true))
                .animation(reduceMotion ? nil : theme.countdownMotion, value: remaining)
                .accessibilityLabel("\(remaining)")
                .accessibilityIdentifier(identifier)
        }
        .frame(width: size, height: size)
    }
}

/// The Shots taken so far, a small pile beside the countdown.
struct PortraitShotPile: View {
    @Environment(\.boothTheme) private var theme
    @Environment(\.guestMetrics) private var m
    let images: [UIImage]
    let total: Int

    var body: some View {
        let side: CGFloat = m.pick(130, compact: 68)
        VStack(spacing: m.pick(14, compact: 8)) {
            ZStack {
                ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                    let aspect = image.size.height > 0 ? image.size.width / image.size.height : 1.5
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: aspect >= 1 ? side : side * aspect, height: aspect >= 1 ? side / aspect : side)
                        .clipShape(RoundedRectangle(cornerRadius: m.pick(12, compact: 7), style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: m.pick(12, compact: 7), style: .continuous)
                                .strokeBorder(.white.opacity(0.85), lineWidth: m.pick(4, compact: 2))
                        }
                        .rotationEffect(.degrees(Double(index) * 7 - 4))
                        .shadow(color: .black.opacity(0.5), radius: 6, y: 3)
                }
            }
            Text("\(images.count) of \(total)")
                .font(theme.body(.caption, weight: .semibold))
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(images.count) Shots taken")
    }
}

/// The foot of a capture screen: what's happening on the left, Start over on the right.
struct PortraitCaptureFoot<Content: View>: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.guestMetrics) private var m
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: m.pick(18, compact: 10)) {
            content()
            Spacer(minLength: 0)
            if flow.canCancelByGuest || flow.isPinned {
                // The chip is small; its guest-sized target may reach past the row.
                StartOverButton().padding(.vertical, m.pick(-26, compact: -10))
            }
        }
        .frame(minHeight: m.pick(72, compact: 46))
    }
}

/// "Photo 2 of 3" with its dots.
struct PortraitPhotoNumber: View {
    @Environment(\.boothTheme) private var theme
    @Environment(\.guestMetrics) private var m
    let shot: Int
    let total: Int

    var body: some View {
        HStack(spacing: m.pick(18, compact: 10)) {
            Text(PhotoScreenText.photoNumber(shot: shot, of: total))
            PhotoProgressDots(current: shot, total: total, size: 14, onGround: true)
        }
        .font(theme.body(.caption, weight: .semibold))
        .foregroundStyle(theme.ink)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, m.pick(26, compact: 16))
        .frame(height: m.pick(64, compact: 44))
        .glassEffect(.regular, in: .capsule)
    }
}
