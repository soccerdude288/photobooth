import SwiftUI

/// Nonstop's quick review: the Single just taken, then the next
/// countdown by itself after about 3 s; "Now" skips the wait, Done ends the chain with Thank you. Every
/// tenth photo with no touch it asks "Still going?": a tap or a thumbs-up keeps going, nothing ends it.
struct QuickReviewScreen: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.guestMetrics) private var m

    @State private var advance: Double = 0
    @State private var appeared = false
    /// The photo as the screen appeared. Again resets the flow's Composite before the next countdown
    /// replaces this screen, so the card keeps its own copy.
    @State private var photo: UIImage?

    var body: some View {
        ZStack(alignment: .bottom) {
            if theme.isLightGround {
                LookGround()
                LookMotif(animated: false).opacity(0.35)
            } else {
                theme.ground.ignoresSafeArea()
                ThemeAtmosphere()
            }
            Group {
                if m.isPortrait {
                    portrait
                } else if m.isCompact {
                    // A phone is too short for photo, title and buttons stacked: the photo on the left.
                    HStack(spacing: 24) {
                        card
                        VStack(alignment: .leading, spacing: 14) {
                            title(alignment: .leading)
                            againButton
                            doneButton
                        }
                        .frame(width: m.content.width * 0.36, alignment: .leading)
                    }
                    .padding(m.insets)
                } else {
                    VStack(spacing: 30) {
                        title(alignment: .center)
                        card
                        HStack(spacing: 22) {
                            doneButton
                            againButton
                        }
                    }
                    .padding(.bottom, 20)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(appeared ? 1 : 0)
            .scaleEffect(appeared ? 1 : 0.97)
            PhotoProgressBar(fraction: advance, height: m.pick(7, compact: 5), trackOpacity: 0.28, fill: theme.accent, rounded: false)
                .ignoresSafeArea(edges: .bottom)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.QuickReview")
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { flow.noteReviewTouch() })
        .onChange(of: flow.reviewTouches) { _, _ in restartProgress() }
        .onChange(of: flow.isNonstopCheckIn) { _, _ in restartProgress() }
        .onAppear {
            photo = flow.compositeImage ?? flow.lastShotImage
            if flow.isPinned || reduceMotion { appeared = true }
            else { withAnimation(.easeOut(duration: 0.3)) { appeared = true } }
            guard !flow.isPinned else { advance = 0.4; return }
            restartProgress()
        }
    }

    private func restartProgress() {
        advance = 0
        let wait = flow.isNonstopCheckIn ? flow.timings.nonstopCheckIn : Duration.seconds(max(1, flow.event.nonstopReviewSeconds))
        withAnimation(.linear(duration: PhotoGuestStyle.seconds(wait))) { advance = 1 }
    }

    private var portrait: some View {
        VStack(spacing: m.pick(30, compact: 18)) {
            title(alignment: .center)
            GeometryReader { proxy in card(in: proxy.size) }
            PortraitActions {
                PortraitPrimaryButton(title: flow.isNonstopCheckIn ? "Keep going" : "Now",
                                      symbol: flow.isNonstopCheckIn ? "hand.thumbsup.fill" : "camera.fill",
                                      identifier: "againButton") { flow.again() }
            } secondary: {
                PortraitGlassButton(title: "Done", symbol: "checkmark", identifier: "continueButton") { flow.finishReview() }
            }
        }
        .padding(m.insets)
    }

    private func title(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: m.scaled(4)) {
            Text(eyebrow)
                .font(theme.mono(21, weight: .bold))
                .tracking(theme.monoTracking(for: 21))
                .foregroundStyle(theme.accent)
            Text(flow.isNonstopCheckIn ? "Still going?" : "Next one coming")
                .font(theme.display(70))
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if flow.isNonstopCheckIn {
                Text("Tap the screen or give a thumbs-up")
                    .font(theme.body(24, weight: .semibold))
                    .foregroundStyle(theme.ink.opacity(0.85))
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
            }
        }
        .multilineTextAlignment(alignment == .center ? .center : .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(flow.isNonstopCheckIn ? "nonstopCheckIn" : "nonstopNext")
    }

    /// "PHOTO 3 · SAVED": which Single of the chain this is.
    private var eyebrow: String {
        let item = flow.chain?.item ?? 1
        return "PHOTO \(item) · SAVED"
    }

    private var cardSize: CGSize {
        guard m.isCompact else { return CGSize(width: 760, height: 470) }
        return CGSize(width: m.content.width * 0.58, height: m.content.height)
    }

    private var card: some View { card(in: cardSize) }

    @ViewBuilder private func card(in cardSize: CGSize) -> some View {
        if let image = photo ?? flow.compositeImage {
            ReviewCompositeCard(image: image, box: cardSize)
                .frame(width: cardSize.width, height: cardSize.height)
                .accessibilityLabel("Your photo")
                .accessibilityIdentifier("quickReviewPhoto")
        } else {
            RoundedRectangle(cornerRadius: m.scaled(14))
                .fill(theme.accent.opacity(0.12))
                .overlay { Image(systemName: "photo.fill").font(.system(size: m.type(90))).foregroundStyle(theme.accent) }
                .frame(width: cardSize.width, height: cardSize.height)
                .accessibilityHidden(true)
        }
    }

    private var againButton: some View {
        Button { flow.again() } label: {
            Label(flow.isNonstopCheckIn ? "Keep going" : "Now", systemImage: flow.isNonstopCheckIn ? "hand.thumbsup.fill" : "camera.fill")
                .frame(minWidth: m.pick(360, compact: 0), maxWidth: m.isCompact ? .infinity : nil)
        }
        .buttonStyle(.boothPrimary)
        .accessibilityIdentifier("againButton")
    }

    private var doneButton: some View {
        Button { flow.finishReview() } label: {
            Text("Done").frame(minWidth: m.scaled(180), maxWidth: m.isCompact ? .infinity : nil)
        }
        .buttonStyle(.boothSecondary)
        .accessibilityIdentifier("continueButton")
    }
}
