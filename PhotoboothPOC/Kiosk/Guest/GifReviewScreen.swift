import ImageIO
import SwiftUI

struct GifReviewScreen: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.guestMetrics) private var m
    @State private var sharing = false
    @State private var appeared = false

    var body: some View {
        ZStack {
            theme.ground.ignoresSafeArea()
            ThemeAtmosphere()
            Group {
                if m.isPortrait {
                    VStack(spacing: m.pick(30, compact: 18)) {
                        title(alignment: .center)
                        GeometryReader { proxy in
                            card(size: DisplayImage.fitSize(of: gifSize, in: proxy.size, scale: 1))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        PortraitActions {
                            PortraitPrimaryButton(title: "Share", symbol: "square.and.arrow.up", identifier: "shareButton") { sharing = true }
                        } secondary: {
                            PortraitGlassButton(title: "Done", symbol: "checkmark", identifier: "continueButton") { flow.finishReview() }
                        }
                    }
                    .padding(m.insets)
                } else if m.isCompact {
                    // A phone is too short for title, card and buttons stacked: the GIF on the
                    // left, the title and actions beside it.
                    // The card takes whatever width the title and buttons leave.
                    HStack(spacing: 28) {
                        card(size: nil)
                        VStack(alignment: .leading, spacing: 18) {
                            title(alignment: .leading)
                            VStack(alignment: .leading, spacing: 12) {
                                ShareButton(isPresented: $sharing)
                                GuestDoneButton { flow.finishReview() }
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(m.insets)
                } else {
                    VStack(spacing: 22) {
                        title(alignment: .center)
                        card(size: CGSize(width: 790, height: 485))
                        HStack(spacing: 18) {
                            ShareButton(isPresented: $sharing)
                            GuestDoneButton { flow.finishReview() }
                        }
                    }
                }
            }
            .opacity(appeared ? 1 : 0)
            .scaleEffect(appeared ? 1 : 0.97)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.GifReview")
        .shareOverlay(isPresented: $sharing, item: {
            flow.currentGif.flatMap { $0.fileURL.pathExtension == SealedFile.fileExtension ? nil : ShareItem(fileURL: $0.fileURL, kind: .gif) }
        })
        .onAppear {
            if flow.isPinned || reduceMotion { appeared = true }
            else { withAnimation(.easeOut(duration: 0.4)) { appeared = true } }
        }
    }

    /// The GIF's own shape, so an upright card fits it: portrait from an upright booth's front camera.
    private var gifSize: CGSize {
        guard let data = flow.gifData, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat else { return CGSize(width: 790, height: 485) }
        return CGSize(width: width, height: height)
    }

    private func title(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: m.scaled(3)) {
            Text("MADE TO MOVE")
                .font(theme.mono(21, weight: .bold))
                .tracking(theme.monoTracking(for: 21))
                .foregroundStyle(theme.accent)
            Text("Looking good.")
                .font(theme.display(70))
                .tracking(theme.displayTracking(for: 70))
                .foregroundStyle(theme.ink)
        }
    }

    /// A fixed `size` on the booth; `nil` fits the booth's 790:485 into the space offered.
    private func card(size: CGSize?) -> some View {
        ZStack {
            theme.ground
            if let data = flow.gifData {
                AnimatedGifView(data: data)
                    .padding(m.scaled(12))
            } else {
                Image(systemName: "livephoto")
                    .font(theme.symbol(110, weight: .regular))
                    .foregroundStyle(theme.accent)
            }
        }
        .modifier(CardSize(size: size))
        .clipShape(RoundedRectangle(cornerRadius: m.scaled(theme.cornerRadius)))
        .overlay {
            RoundedRectangle(cornerRadius: m.scaled(theme.cornerRadius))
                .strokeBorder(theme.accent.opacity(0.75), lineWidth: m.pick(3, compact: 2))
        }
        .shadow(color: theme.glow.opacity(0.44), radius: m.scaled(38), y: m.scaled(18))
    }
}

/// Sizes the card before it's clipped, so the clip follows the card and not the GIF inside it.
private struct CardSize: ViewModifier {
    let size: CGSize?

    func body(content: Content) -> some View {
        if let size {
            content.frame(width: size.width, height: size.height)
        } else {
            content.aspectRatio(790 / 485, contentMode: .fit)
        }
    }
}

private struct AnimatedGifView: UIViewRepresentable {
    let data: Data

    /// Take the offered size rather than the GIF's pixel size, and fit the GIF inside it.
    /// Otherwise the iPad's card takes the pixel size, and a 1280 px pose is blown up past it and cropped.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIImageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return }
        let count = CGImageSourceGetCount(source)
        let frames = (0..<count).compactMap { CGImageSourceCreateImageAtIndex(source, $0, nil).map(UIImage.init(cgImage:)) }
        view.animationImages = frames
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let gifProperties = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = gifProperties?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0.5
        view.animationDuration = Double(count) * delay
        view.startAnimating()
    }
}
