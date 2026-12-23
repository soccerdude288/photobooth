import SwiftUI

/// The Event's invitation to start a Session: the mirrored live preview in a framed viewfinder,
/// the Event name and logo above it, and one row of start tiles below it, the primary Preset first.
///
/// Every piece has its own lane, so nothing can overlap: the header owns the top (on a phone, the
/// margin left of the viewfinder), the tiles own the foot, the viewfinder takes what's left at 3:2,
/// and the Recently card sits in the margin beside the viewfinder only when that margin has room.
struct AttractScreen: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cameraPlacement) private var cameraPlacement
    @Environment(EventStore.self) private var store
    @Environment(AppEnvironment.self) private var env
    @Environment(\.guestMetrics) private var m
    @State private var appeared = false
    @State private var recents = AttractRecentsModel(timings: KioskLaunch.attractRecentsTimings)
    /// The viewfinder's frame in the screen's coordinates, for the header and card beside it.
    @State private var viewfinder: CGRect = .zero

    private static let space = "attract"

    var body: some View {
        ZStack {
            LookGround()
            LookMotif(animated: !flow.isPinned && !reduceMotion).opacity(0.9)
            if m.isPortrait {
                portrait
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : m.scaled(24))
            } else {
                landscape
            }
            if recents.showcaseActive {
                AttractShowcase(model: recents) { recents.touched() }
                    .transition(.opacity)
            }
        }
        .coordinateSpace(.named(Self.space))
        .animation(.easeInOut(duration: 0.5), value: recents.showcaseActive)
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in recents.touched() })
        .task(id: store.contentRevision) { await refreshRecents() }
        .task { await runRecents() }
        .onChange(of: store.event.showRecentOnStart) { _, _ in applyRecentSettings() }
        .onChange(of: store.event.showcaseWhenIdle) { _, _ in applyRecentSettings() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.Attract")
        .onAppear {
            if flow.isPinned || reduceMotion { appeared = true }
            else { withAnimation(.easeOut(duration: 0.55)) { appeared = true } }
        }
    }

    private var landscape: some View {
        ZStack {
            VStack(spacing: m.pick(18, compact: 10)) {
                if !m.isCompact { header }
                viewfinderBlock
                    // On the booth the viewfinder would fill the width, so it makes room for the card.
                    .padding(cardSideIsTrailing ? .trailing : .leading, showsCard && !m.isCompact ? 220 : 0)
                startRow
            }
            .padding(.top, m.pick(18, compact: m.insets.top - 6))
            .padding(.leading, m.insets.leading)
            .padding(.trailing, m.insets.trailing)
            .padding(.bottom, m.pick(40, compact: m.insets.bottom))
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : m.scaled(24))
            if m.isCompact { compactHeader.opacity(appeared ? 1 : 0) }
            recentCard.opacity(appeared ? 1 : 0)
        }
    }

    private func applyRecentSettings() {
        recents.apply(showRecents: store.event.showRecentOnStart,
                      showcase: store.event.showcaseWhenIdle && !KioskLaunch.hardwareTestSessions)
    }

    private func refreshRecents() async {
        applyRecentSettings()
        // A Protected Event shows guests nothing, even while a Remote has it unlocked.
        if store.event.isProtected {
            await recents.refresh(composites: [], gifs: [])
        } else {
            await recents.refresh(composites: store.composites(), gifs: store.gifs())
        }
        if KioskLaunch.screen == .attractShowcase { recents.startShowcaseNow() }
    }

    /// Rotation and idle timing run only on a live booth; a pinned preview stays on its first item.
    private func runRecents() async {
        guard !flow.isPinned else { return }
        await recents.run()
    }

    // MARK: Header

    /// The host logo above the Event name, centred over the viewfinder and clear of the Status Light.
    private var header: some View {
        VStack(spacing: theme.signatureFace != nil ? 2 : 6) {
            HostLogoView(maxHeight: theme.signatureFace != nil ? 72 : 54)
            if theme.signatureFace != nil {
                if store.logoURL == nil {
                    ToileSignatureView(eventName: flow.event.name, look: theme, baseSize: m.type(74), compactSingleLine: true)
                    ToileEyeDividerView(color: theme.accent, width: m.scaled(220), height: m.scaled(12), lineWidth: 1.2)
                } else {
                    ToileEyeDividerView(color: theme.accent, width: m.scaled(200), height: m.scaled(11), lineWidth: 1.2)
                }
            } else {
                eventName
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: max(0, m.size.width - 2 * 150))
    }

    /// On a phone the header sits in the margin left of the viewfinder, where it has more room.
    @ViewBuilder
    private var compactHeader: some View {
        let width = viewfinder.minX - m.insets.leading - 12
        if viewfinder.width > 0, width > 40 {
            VStack(alignment: .leading, spacing: 6) {
                HostLogoView(maxHeight: 80)
                if theme.signatureFace != nil {
                    if store.logoURL == nil {
                        ToileSignatureView(eventName: flow.event.name, look: theme, baseSize: m.type(56))
                    }
                    ToileEyeDividerView(color: theme.accent, width: min(width, 130), height: 10, lineWidth: 1)
                } else {
                    eventName
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                }
            }
            .frame(width: width, alignment: .leading)
            .padding(.top, m.insets.top)
            .padding(.leading, m.insets.leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var eventName: some View {
        Text(flow.event.name)
            .font(theme.display(.title))
            .tracking(theme.displayTracking(for: GuestTextStep.title.size))
            .foregroundStyle(theme.ink)
            .minimumScaleFactor(0.5)
            .shadow(color: theme.isLightGround || theme.id == .snapSpot ? .clear : theme.ground.opacity(0.9), radius: 12)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: Viewfinder

    private var viewfinderShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: m.scaled(min(theme.cornerRadius, 24)), style: .continuous)
    }

    private var isStationeryLook: Bool { theme.motif == .engravedGarden }

    private var viewfinderBlock: some View {
        Group {
            if isStationeryLook {
                stationeryLandscapeViewfinder
            } else {
                LivePreviewLayer()
                    .aspectRatio(3 / 2, contentMode: .fit)
                    .overlay {
                        ViewfinderCorners(length: m.scaled(44))
                            .stroke(theme.accent.opacity(0.9), style: StrokeStyle(lineWidth: m.pick(2.5, compact: 2), lineCap: .round))
                            .padding(m.scaled(28))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .overlay(alignment: cueAlignment) {
                        cameraCue.padding(m.scaled(24))
                    }
                    .clipShape(viewfinderShape)
                    .overlay(viewfinderShape.stroke(theme.ink.opacity(0.45), lineWidth: 1))
                    .shadow(color: .black.opacity(0.45), radius: m.scaled(30), y: m.scaled(14))
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { viewfinder = $0 }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Toile's matted portrait plate: a gentle segmental-arch viewfinder with an offset periwinkle
    /// hairline, warm paper mat, and archival photo-corner accents along the lower sill.
    private var stationeryLandscapeViewfinder: some View {
        let arch = ArchedFrame(rise: m.scaled(48), bottomCorner: m.scaled(6))
        return LivePreviewLayer()
            .aspectRatio(3 / 2, contentMode: .fit)
            .overlay(alignment: cueAlignment) {
                cameraCue.padding(m.scaled(26))
            }
            .clipShape(arch)
            .overlay(arch.stroke(theme.accent.opacity(0.75), lineWidth: 1.5))
            .padding(m.scaled(10))
            .background {
                arch.fill(theme.card)
                    .overlay(arch.stroke(theme.accent.opacity(0.42), lineWidth: 1))
                    .shadow(color: theme.ink.opacity(0.16), radius: m.scaled(22), y: m.scaled(10))
            }
            .overlay {
                // Fine bottom archival corner brackets framing the matted plate.
                PhotoCornerMounts(leg: m.scaled(22), outset: m.scaled(-2))
                    .fill(theme.accent.opacity(0.65))
                    .mask(VStack(spacing: 0) { Color.clear; Color.black.frame(height: m.scaled(36)) })
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    /// The cue sits on the viewfinder's edge nearest the camera.
    private var cueAlignment: Alignment {
        switch cameraPlacement {
        case .above: .top
        case .below: .bottom
        case .left: .topLeading
        case .right: .topTrailing
        }
    }

    private var cameraCue: some View {
        Label(cameraPlacement.lookCopy, systemImage: cameraPlacement.arrowSymbol)
            .font(theme.body(.caption, weight: .semibold))
            .foregroundStyle(theme.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, m.pick(20, compact: 12)).padding(.vertical, m.pick(8, compact: 5))
            .background {
                let pill = RoundedRectangle(cornerRadius: m.scaled(14), style: .continuous)
                pill.fill(theme.isLightGround ? theme.card.opacity(0.94) : theme.ground.opacity(0.78))
                    .overlay { if theme.isLightGround { pill.stroke(theme.accent.opacity(0.45), lineWidth: 1) } }
            }
    }

    // MARK: Portrait

    /// Upright: the name, the viewfinder in the camera's own shape, the Recently card in whatever room
    /// is left, and the start tiles at the foot, where a thumb reaches.
    private var portrait: some View {
        VStack(spacing: m.pick(26, compact: 16)) {
            VStack(spacing: m.pick(8, compact: 4)) {
                HostLogoView(maxHeight: m.pick(isStationeryLook ? 130 : 90, compact: 110))
                if isStationeryLook {
                    if store.logoURL == nil {
                        ToileSignatureView(eventName: flow.event.name, look: theme, baseSize: m.pick(86, compact: 52))
                    }
                    ToileEyeDividerView(color: theme.accent, width: m.pick(240, compact: 150), height: m.pick(14, compact: 10), lineWidth: 1.25)
                } else {
                    eventName
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity)
            if !showsCard { Spacer(minLength: 0) }
            portraitViewfinder.layoutPriority(1)
            if showsCard { portraitRecents } else { Spacer(minLength: 0) }
            portraitTiles
        }
        .padding(m.insets)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var portraitViewfinder: some View {
        if isStationeryLook {
            let rise = m.pick(CGFloat(120), compact: 64)
            let arch = ArchedFrame(rise: rise, bottomCorner: m.pick(12, compact: 8))
            LivePreviewLayer()
                .aspectRatio(env.portraitPreviewAspect, contentMode: .fit)
                .overlay(alignment: cueAlignment) {
                    cameraCue.padding(env.portraitPreviewAspect < 1 ? m.pick(64, compact: 40) : m.pick(24, compact: 14))
                }
                .clipShape(arch)
                .overlay(arch.stroke(theme.accent.opacity(0.75), lineWidth: 1.5))
                .padding(m.pick(12, compact: 7))
                .background {
                    arch.fill(theme.card)
                        .overlay(arch.stroke(theme.accent.opacity(0.4), lineWidth: 1))
                        .shadow(color: theme.ink.opacity(0.16), radius: m.scaled(22), y: m.scaled(10))
                }
                .background {
                    Color.clear
                        .accessibilityElement()
                        .accessibilityIdentifier("portraitPicture")
                        .allowsHitTesting(false)
                }
        } else {
            LivePreviewLayer()
                .aspectRatio(env.portraitPreviewAspect, contentMode: .fit)
                .overlay {
                    ViewfinderCorners(length: m.pick(44, compact: 28))
                        .stroke(theme.accent.opacity(0.9), style: StrokeStyle(lineWidth: m.pick(2.5, compact: 2), lineCap: .round))
                        .padding(m.pick(30, compact: 20))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                // Over a tall picture the cue sits between the corner marks, which it's too wide to fit beside.
                .overlay(alignment: cueAlignment) { cameraCue.padding(env.portraitPreviewAspect < 1 ? m.pick(64, compact: 40) : m.pick(24, compact: 14)) }
                .portraitWindow()
        }
    }

    private var portraitRecents: some View {
        GeometryReader { proxy in
            let size = proxy.size
            if size.height >= m.pick(220, compact: 130) {
                RecentlyAtBoothCard(model: recents, width: min(size.width * 0.52, size.height * 1.1) / (m.isCompact ? m.scale : 1),
                                    maxHeight: size.height * 0.92)
                    .frame(width: size.width, height: size.height)
            }
        }
    }

    @ViewBuilder
    private var portraitTiles: some View {
        let gap: CGFloat = m.pick(18, compact: 10)
        if let primary = flow.primaryPreset {
            let extras = flow.extraPresets
            VStack(spacing: gap) {
                Button { flow.start(primary) } label: { primaryLabel(primary) }
                    .buttonStyle(AttractTileStyle(primary: true))
                    .frame(height: m.pick(140, compact: 88))
                    .boothPulse()
                    .accessibilityIdentifier("startButton")
                ForEach(Self.tileRows(extras), id: \.self) { row in
                    GlassEffectContainer(spacing: gap) {
                        HStack(spacing: gap) {
                            ForEach(row, id: \.self) { preset in
                                PortraitGlassButton(title: preset.guestTitle, symbol: preset.guestSymbol,
                                                    identifier: "start-\(preset.rawValue)") { flow.start(preset) }
                            }
                        }
                    }
                }
            }
        } else {
            breather.frame(minHeight: m.pick(140, compact: 88))
        }
    }

    /// The extra Presets in rows of at most three, the last row never a lone tile beside wide gaps:
    /// two, or four, sit two to a row.
    static func tileRows(_ presets: [SessionPreset]) -> [[SessionPreset]] {
        let columns = presets.count == 4 ? 2 : 3
        return stride(from: 0, to: presets.count, by: columns).map { Array(presets[$0..<min($0 + columns, presets.count)]) }
    }

    // MARK: Start tiles

    @ViewBuilder
    private var startRow: some View {
        let height: CGFloat = m.pick(140, compact: m.buttonHeight)
        if let primary = flow.primaryPreset {
            let extras = flow.extraPresets
            let gap: CGFloat = m.pick(14, compact: 8)
            let count = CGFloat(extras.count)
            // The primary tile is 1.6 tiles wide; a short row keeps its tiles from growing huge.
            let unit = min((m.content.width - gap * count) / (1.6 + count), m.scaled(extras.isEmpty ? 400 : 240))
            HStack(spacing: gap) {
                Button { flow.start(primary) } label: { primaryLabel(primary) }
                    .buttonStyle(AttractTileStyle(primary: true))
                    .frame(width: unit * 1.6)
                    .boothPulse()
                    .accessibilityIdentifier("startButton")
                ForEach(extras, id: \.self) { preset in
                    Button { flow.start(preset) } label: { tileLabel(preset) }
                        .buttonStyle(AttractTileStyle(primary: false))
                        .frame(width: unit)
                        .accessibilityIdentifier("start-\(preset.rawValue)")
                }
            }
            .frame(height: height)
            .frame(maxWidth: .infinity)
        } else {
            breather.frame(minHeight: height)
        }
    }

    private var breather: some View {
        Text("The booth is taking a breather")
            .font(theme.display(.title))
            .foregroundStyle(theme.ink)
            .multilineTextAlignment(.center)
            .accessibilityIdentifier("noAvailableSessions")
    }

    private func primaryLabel(_ preset: SessionPreset) -> some View {
        HStack(spacing: m.pick(18, compact: 9)) {
            Image(systemName: preset.guestSymbol).font(theme.symbol(44))
            VStack(alignment: .leading, spacing: m.pick(4, compact: 2)) {
                Text(preset.guestTitle)
                    .font(theme.labelsInBodyFace ? theme.body(.body, weight: .semibold) : theme.display(.body))
                Text(theme.id == .snapSpot ? "Strike a pose" : "Tap to start")
                    .font(theme.body(.caption, weight: .medium))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    private func tileLabel(_ preset: SessionPreset) -> some View {
        VStack(spacing: m.pick(10, compact: 4)) {
            Image(systemName: preset.guestSymbol)
                .font(theme.symbol(38, weight: .regular))
                .foregroundStyle(theme.accent)
            Text(preset.guestTitle)
                .font(theme.body(.caption, weight: .semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
        }
    }

    // MARK: Recently card

    private var showsCard: Bool { recents.current != nil && !recents.showcaseActive }

    private var cardSideIsTrailing: Bool { m.isCompact || cameraPlacement != .right }

    /// In the margin beside the viewfinder, opposite a side-mounted camera (always the right on a
    /// phone, whose left margin holds the header). Hidden when the margin is too narrow for it.
    @ViewBuilder
    private var recentCard: some View {
        if showsCard, viewfinder.width > 0 {
            let trailing = cardSideIsTrailing
            let edge = trailing ? m.size.width - m.insets.trailing : m.insets.leading
            let room = trailing ? edge - viewfinder.maxX : viewfinder.minX - edge
            let border: CGFloat = m.pick(12, compact: 7) * 2
            let picture = min(room - m.pick(CGFloat(40), compact: 16) - border, m.pick(CGFloat(180), compact: 110))
            if picture >= m.pick(CGFloat(100), compact: 56) {
                RecentlyAtBoothCard(model: recents, width: picture / (m.isCompact ? m.scale : 1),
                                    maxHeight: viewfinder.height * 0.8)
                    .position(x: trailing ? (viewfinder.maxX + edge) / 2 : (edge + viewfinder.minX) / 2,
                              y: viewfinder.midY)
            }
        }
    }
}

/// The four L-shaped corner marks of a viewfinder.
private struct ViewfinderCorners: Shape {
    var length: CGFloat

    func path(in rect: CGRect) -> Path {
        let l = min(length, rect.width / 3, rect.height / 3)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + l)); p.addLine(to: CGPoint(x: rect.minX, y: rect.minY)); p.addLine(to: CGPoint(x: rect.minX + l, y: rect.minY))
        p.move(to: CGPoint(x: rect.maxX - l, y: rect.minY)); p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY)); p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + l))
        p.move(to: CGPoint(x: rect.maxX, y: rect.maxY - l)); p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY)); p.addLine(to: CGPoint(x: rect.maxX - l, y: rect.maxY))
        p.move(to: CGPoint(x: rect.minX + l, y: rect.maxY)); p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY)); p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - l))
        return p
    }
}

/// A start tile in the Look's button shape: the primary filled with the accent, the others a card
/// with a fine accent outline.
private struct AttractTileStyle: ButtonStyle {
    @Environment(\.boothLook) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let primary: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = look.buttonShape.shape(in: look)
        let pressed = configuration.isPressed
        configuration.label
            .foregroundStyle(primary ? look.accentInk : look.ink)
            .padding(.horizontal, look.metrics.scaled(14))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if primary {
                    ZStack {
                        shape.fill(look.accent)
                        if look.buttonShape == .placeCard {
                            shape.stroke(look.accentInk.opacity(0.55), lineWidth: 1.25)
                                .padding(look.metrics.scaled(8))
                        }
                    }
                    .shadow(color: look.buttonShape == .plain || look.buttonShape == .snapSpotBlock ? .clear
                                : look.buttonShape == .placeCard ? look.ink.opacity(0.18)
                                : look.accent.opacity(0.3),
                            radius: look.metrics.scaled(look.buttonShape == .placeCard ? 12 : 18),
                            y: look.metrics.scaled(look.buttonShape == .placeCard ? 5 : 8))
                } else {
                    ZStack {
                        shape.fill(look.card.opacity(look.buttonShape == .placeCard ? 0.98 : look.buttonShape == .snapSpotBlock ? 1.0 : 0.94))
                        shape.stroke(look.buttonShape == .snapSpotBlock ? look.ink.opacity(0.22)
                                        : look.accent.opacity(look.buttonShape == .placeCard ? 0.65 : 0.4),
                                     lineWidth: 1.5).padding(0.75)
                        if look.buttonShape == .placeCard {
                            shape.stroke(look.accent.opacity(0.32), lineWidth: 0.9)
                                .padding(look.metrics.scaled(7))
                        }
                    }
                    .shadow(color: look.buttonShape == .placeCard ? look.ink.opacity(0.08) : .clear,
                            radius: look.metrics.scaled(8), y: look.metrics.scaled(3))
                }
            }
            .contentShape(shape)
            .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : look.motion.press, value: pressed)
    }
}

extension SessionPreset {
    /// The start button's name, as Guests see it (the Remote's start tiles use it too).
    var guestTitle: String {
        switch self {
        case .strip: "Photo strip"
        case .collage: "Collage"
        case .single: "Single photo"
        case .stopMotion: "Stop-motion"
        case .boomerang: "GIF"
        case .message: "Video message"
        case .nonstop: "Nonstop"
        }
    }

    var guestSymbol: String {
        switch self {
        case .strip: "rectangle.grid.1x2.fill"
        case .collage: "square.grid.2x2.fill"
        case .single: "camera.fill"
        case .stopMotion: "square.stack.3d.up.fill"
        case .boomerang: "arrow.left.arrow.right"
        case .message: "video.fill"
        case .nonstop: "infinity"
        }
    }
}
