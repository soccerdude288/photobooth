import SwiftUI

/// The finished Composite, print status, Share, the QR code (when the Event offers it), and automatic
/// return to Attract.
struct ReviewScreen: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.guestMetrics) private var m

    @State private var advance: Double = 0
    @State private var sharing = ShareStage.preview != nil
    @State private var appeared = false

    private var single: Bool { flow.shotThumbnails.count == 1 }

    var body: some View {
        ZStack(alignment: .bottom) {
            if theme.isLightGround {
                LookGround()
                LookMotif(animated: false).opacity(0.35)
            } else {
                theme.ground.ignoresSafeArea()
                ThemeAtmosphere()
            }
            if m.isPortrait { portrait } else { landscape }
            PhotoProgressBar(fraction: advance, height: m.pick(7, compact: 5), trackOpacity: 0.28, fill: theme.accent, rounded: false)
                .ignoresSafeArea(edges: .bottom)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.Review")
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { flow.noteReviewTouch() })
        .onChange(of: flow.reviewTouches) { _, _ in
            advance = 0
            withAnimation(.linear(duration: PhotoGuestStyle.seconds(flow.reviewWait))) { advance = 1 }
        }
        .shareOverlay(isPresented: $sharing, item: { ShareItem.composite(of: flow) })
        .onChange(of: flow.isGuestHolding) { _, holding in
            guard !holding, !flow.isPinned else { return }
            advance = 0
            withAnimation(.linear(duration: PhotoGuestStyle.seconds(flow.timings.reviewAfterShare))) { advance = 1 }
        }
        .onAppear {
            if flow.isPinned || reduceMotion { appeared = true }
            else { withAnimation(.easeOut(duration: 0.42)) { appeared = true } }
            guard !flow.isPinned else { advance = 0.4; return }
            withAnimation(.linear(duration: PhotoGuestStyle.seconds(flow.reviewDuration))) { advance = 1 }
        }
    }

    // MARK: Portrait

    /// Upright: the Composite as large as it goes, what happens next under it, and the actions at the foot.
    private var portrait: some View {
        VStack(spacing: m.pick(28, compact: 16)) {
            Spacer(minLength: 0)
            GeometryReader { proxy in
                let box = CGSize(width: proxy.size.width, height: proxy.size.height)
                ZStack {
                    composite(in: box)
                        .id(flow.currentLayout.id)
                        .transition(.opacity)
                }
                .animation(.easeInOut(duration: 0.45), value: flow.currentLayout.id)
                .frame(width: box.width, height: box.height)
            }
            .frame(maxHeight: portraitCompositeHeight)
            .layoutPriority(1)
            VStack(spacing: m.pick(12, compact: 6)) {
                Text(reviewTitle)
                    .font(theme.display(60))
                    .tracking(theme.displayTracking(for: 60))
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .fixedSize(horizontal: false, vertical: true)
                Text(reviewDetail)
                    .font(theme.body(30))
                    .foregroundStyle(theme.ink.opacity(0.78))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showsLayoutRow {
                ReviewLayoutRow(choices: layoutChoices, width: min(m.content.width, m.pick(520, compact: 300)))
                    .transition(.opacity)
            }
            // Under the words, where an upright guest looks next; nothing until the upload succeeds.
            ReviewQRCodeView(side: m.pick(150, compact: 84))
            Spacer(minLength: 0)
            portraitActions
        }
        .animation(.easeInOut(duration: 0.2), value: showsLayoutRow)
        .padding(m.insets)
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : m.scaled(16))
    }

    /// The Composite's height across the whole width, and a little for its tilt, so a wide one doesn't
    /// leave the title adrift.
    private var portraitCompositeHeight: CGFloat {
        guard let size = (flow.compositeImage ?? flow.lastShotImage)?.size, size.width > 0 else { return .infinity }
        return m.content.width * (size.height / size.width + 0.05)
    }

    private var portraitActions: some View {
        PortraitActions {
            if flow.canRequestPrint {
                PortraitPrimaryButton(title: "Print", symbol: "printer.fill", identifier: "printButton") { flow.requestPrint() }
            } else {
                PortraitPrimaryButton(title: "Share", symbol: "square.and.arrow.up", identifier: "shareButton") { sharing = true }
                    .disabled(flow.isSwitchingLayout)
            }
        } secondary: {
            if flow.canRequestPrint {
                PortraitGlassButton(title: "Share", symbol: "square.and.arrow.up", identifier: "shareButton") { sharing = true }
                    .disabled(flow.isSwitchingLayout)
            }
            if flow.canRetake {
                PortraitGlassButton(title: "Retake", symbol: "arrow.counterclockwise", identifier: "retakeButton") { flow.retake() }
            }
            PortraitGlassButton(title: "Done", symbol: "checkmark", identifier: "continueButton") { flow.finishReview() }
        }
    }

    // MARK: Landscape

    private var landscape: some View {
        ZStack(alignment: .bottom) {
            HStack(spacing: m.pick(38, compact: 28)) {
                VStack(spacing: m.scaled(20)) {
                    ZStack {
                        composite(in: compositeSize)
                            .id(flow.currentLayout.id)
                            .transition(.opacity)
                    }
                    .animation(.easeInOut(duration: 0.45), value: flow.currentLayout.id)
                    .frame(width: compositeSize.width, height: compositeSize.height)
                    if !single { shotStrip }
                }
                VStack(alignment: .leading, spacing: m.scaled(24)) {
                    Image(systemName: flow.printLine != nil && !flow.printsOnRequest ? "printer.fill" : "checkmark.circle.fill")
                        .font(.system(size: m.type(68)))
                        .foregroundStyle(theme.accent)
                        .frame(height: m.pick(78, compact: 40))
                        .accessibilityHidden(true)
                    Text(reviewTitle)
                        .font(theme.display(72))
                        .tracking(theme.displayTracking(for: 72))
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .minimumScaleFactor(0.76)
                    Text(reviewDetail)
                        .font(theme.body(34))
                        .foregroundStyle(theme.ink.opacity(0.76))
                        .fixedSize(horizontal: false, vertical: true)
                    if showsLayoutRow {
                        ReviewLayoutRow(choices: layoutChoices, width: textColumnWidth)
                            .transition(.opacity)
                    }
                    // The text column's foot; nothing until the upload succeeds.
                    ReviewQRCodeView(side: m.pick(150, compact: 72))
                }
                .frame(width: textColumnWidth, alignment: .leading)
                .animation(.easeInOut(duration: 0.2), value: showsLayoutRow)
            }
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : m.scaled(16))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, m.pick(0, compact: m.insets.top))
            .padding(.bottom, m.pick(150, compact: buttonRowClearance))
            HStack(spacing: m.pick(18, compact: 12)) {
                if flow.canRequestPrint { PrintButton { flow.requestPrint() } }
                ShareButton(isPresented: $sharing)
                    // The share sheet would hold a Composite a Layout switch is about to replace.
                    .disabled(flow.isSwitchingLayout)
                if flow.canRetake { RetakeButton { flow.retake() } }
                GuestDoneButton { flow.finishReview() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, m.pick(25, compact: m.insets.bottom))
        }
    }

    private var textColumnWidth: CGFloat { m.pick(360, compact: m.content.width * 0.36) }

    private var layoutChoices: [Layout] { flow.layoutChoices }
    /// The Layout row shows when the Event offers guests a choice, and hides while Share is open.
    private var showsLayoutRow: Bool { layoutChoices.count > 1 && !sharing }

    /// From the bottom edge to the Composite on a phone: the button row and a gap.
    private var buttonRowClearance: CGFloat { m.insets.bottom + m.buttonHeight + 14 }

    /// The photo itself is ready, but a print isn't until it comes out, so a Session with a Print
    /// talks about the print instead. One that prints on request hasn't got a Print until Print.
    private var reviewTitle: String {
        guard !flow.isTestSession, !flow.printsOnRequest, let line = flow.printLine else { return "Looking good." }
        if printerWaiting { return "Your print is saved" }
        return line.position <= 1 ? "Your print is next" : "Your print is #\(line.position) in line"
    }

    private var printerWaiting: Bool {
        flow.printQueue.isFailing || flow.printQueue.isPaused || flow.printQueue.printer.status != .ready
    }

    private var reviewDetail: String {
        if flow.isTestSession { return "Test Session · not saved to Photos" }
        if flow.isDigitalOnly {
            // Email me isn't offered on a Protected Event (see ShareOptionsView).
            return flow.event.isProtected ? "The printer's taking a break. Tap Share to get your photo with AirDrop"
                : "The printer's taking a break. Tap Share to get your photo by AirDrop or email"
        }
        if flow.printsOnRequest {
            guard flow.canRequestPrint else { return "Enjoy your photo" }
            if printerWaiting { return "Want a copy? Tap Print. It prints as soon as the printer is ready" }
            guard let line = flow.printLine else { return "Want a copy? Tap Print" }
            return "Want a copy? Tap Print. Ready in about \(minutesText(line.wait))"
        }
        guard let line = flow.printLine else { return "Enjoy your photo" }
        if printerWaiting { return "It prints as soon as the printer is ready" }
        let start = line.position <= 1 ? "It starts printing when you tap Done" : "It joins the line when you tap Done"
        return "\(start). Ready in about \(minutesText(line.wait))"
    }

    private func minutesText(_ wait: Duration) -> String {
        let minutes = max(1, Int(ceil(PhotoGuestStyle.seconds(wait) / 60)))
        return "\(minutes) \(minutes == 1 ? "minute" : "minutes")"
    }

    private var compositeSize: CGSize {
        guard m.isCompact else { return CGSize(width: 690, height: single ? 550 : 420) }
        let strip = single ? 0 : m.scaled(92) + m.scaled(20)
        return CGSize(width: m.content.width * 0.58, height: m.size.height - m.insets.top - buttonRowClearance - strip)
    }

    private var shotStrip: some View {
        HStack(spacing: m.scaled(14)) {
            ForEach(Array(flow.shotThumbnails.enumerated()), id: \.offset) { index, image in
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: m.scaled(145), height: m.scaled(92))
                    .clipShape(RoundedRectangle(cornerRadius: m.scaled(9)))
                    .overlay { RoundedRectangle(cornerRadius: m.scaled(9)).strokeBorder(theme.ink.opacity(0.38), lineWidth: m.pick(2, compact: 1.5)) }
                    .accessibilityLabel("Photo \(index + 1)")
                    .accessibilityIdentifier("reviewShot\(index + 1)")
            }
        }
    }

    /// Aspect fit keeps portrait Layouts whole; the Composite itself is never mirrored.
    @ViewBuilder private func composite(in box: CGSize) -> some View {
        if let image = flow.compositeImage ?? flow.lastShotImage {
            ReviewCompositeCard(image: image, box: box)
                .accessibilityLabel(flow.isDigitalOnly || flow.printsOnRequest ? "Your photo" : "Your print")
                .accessibilityValue(flow.currentLayout.displayName)
                .accessibilityIdentifier("reviewComposite")
        } else {
            RoundedRectangle(cornerRadius: m.scaled(14))
                .fill(theme.accent.opacity(0.12))
                .overlay { Image(systemName: "photo.fill").font(.system(size: m.type(90))).foregroundStyle(theme.accent) }
                .accessibilityHidden(true)
        }
    }
}

/// The Composite on its tilted white card. The card is drawn once at the pixels it occupies on this
/// screen (`DisplayImage.tiltedCard`), instead of SwiftUI shrinking the 1800×1200 Composite and
/// then rotating it, which came out soft. Until that first draw lands (a frame or two, off the main
/// actor) the old scaled-and-rotated rendering shows, so the card is never missing. Nonstop's quick
/// review shows its Single on it too.
struct ReviewCompositeCard: View {
    @Environment(\.boothTheme) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.guestMetrics) private var m
    let image: UIImage
    /// What the card may occupy, in points (the tilt overhangs it a little).
    let box: CGSize

    @State private var baked: UIImage?

    /// Everything the drawn card depends on.
    private struct Key: Equatable {
        let image: ObjectIdentifier
        let box: CGSize
        let scale: CGFloat
        let padding: CGFloat
    }

    private var padding: CGFloat { m.pick(8, compact: 5) }
    private var key: Key { Key(image: ObjectIdentifier(image), box: box, scale: displayScale, padding: padding) }

    var body: some View {
        Group {
            if let baked {
                Image(uiImage: baked)
                    .resizable()
                    .frame(width: baked.size.width, height: baked.size.height)
            } else {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(padding)
                    .background(.white.opacity(0.95), in: RoundedRectangle(cornerRadius: m.scaled(14)))
                    .clipShape(RoundedRectangle(cornerRadius: m.scaled(14)))
                    .overlay { RoundedRectangle(cornerRadius: m.scaled(14)).strokeBorder(theme.accent.opacity(0.8), lineWidth: 2) }
                    .rotationEffect(.degrees(-2))
            }
        }
        .shadow(color: theme.glow.opacity(0.5), radius: m.scaled(35), y: m.scaled(22))
        .task(id: key) { await bake() }
    }

    private func bake() async {
        let image = UncheckedBox(image)
        let card = DisplayImage.Card(padding: padding, cornerRadius: m.scaled(14),
                                     borderColor: UIColor(theme.accent.opacity(0.8)))
        let box = box, scale = displayScale
        let drawn = await Task.detached(priority: .userInitiated) {
            UncheckedBox(DisplayImage.tiltedCard(of: image.value, in: box, scale: scale, card: card))
        }.value
        guard !Task.isCancelled else { return }
        baked = drawn.value
    }
}

/// Print this photo and finish, at an Event that prints on request (`SessionFlow.requestPrint()`).
private struct PrintButton: View {
    @Environment(\.guestMetrics) private var m
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Print", systemImage: "printer.fill")
                .frame(minWidth: m.scaled(220))
        }
        .buttonStyle(.boothPrimary)
        .accessibilityIdentifier("printButton")
    }
}

/// Redo the Shots; nothing has printed yet.
private struct RetakeButton: View {
    @Environment(\.guestMetrics) private var m
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Retake", systemImage: "arrow.counterclockwise")
                .frame(minWidth: m.scaled(220))
        }
        .buttonStyle(.boothSecondary)
        .accessibilityIdentifier("retakeButton")
    }
}
