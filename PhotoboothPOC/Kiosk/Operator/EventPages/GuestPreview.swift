import SwiftUI

/// What the pane beside an Event page shows: decided here, drawn by `GuestPreviewPane`.
struct GuestPreview: Equatable {
    enum Kind: Equatable { case startScreen, print, session }

    /// The start screen's buttons, the Start button first.
    let presets: [SessionPreset]
    let showsRecents: Bool
    /// The Layout the pane's print is drawn in, and the Preset it's for; nil with no photo Preset offered.
    let printPreset: SessionPreset?
    let layout: Layout?
    /// A Single never carries the Overlay; others do when they're the same way up as the Collage Layout.
    let carriesOverlay: Bool
    let printCaption: String
    let countdown: Int
    let poseHints: Bool
    let reviewSeconds: Int
    let reviewButtons: [String]

    @MainActor
    init(store: EventStore) {
        let event = store.event
        presets = event.offeredPresets
        showsRecents = event.showRecentOnStart && !event.isProtected
        let preset = presets.first { $0.kind == .photo }
        printPreset = preset
        layout = switch preset {
        case .strip: store.stripLayout
        case .collage: store.collageLayout
        case .single, .nonstop: store.singleLayout
        default: nil
        }
        let single = preset == .single || preset == .nonstop
        carriesOverlay = !single && event.overlayFileName != nil
            && layout.map { CompositeRecipe.overlayFits($0, eventCollageLayout: store.collageLayout) } ?? false
        printCaption = Self.caption(event, preset: preset)
        countdown = event.firstShotCountdown
        poseHints = event.poseHints
        reviewSeconds = event.reviewSeconds
        var buttons = ["Done"]
        if event.allowRetake { buttons.append("Retake") }
        if event.printingEnabled && event.printsOnRequest && preset != .nonstop { buttons.append("Print") }
        reviewButtons = buttons
    }

    static func caption(_ event: Event, preset: SessionPreset?) -> String {
        guard let preset else { return "No photo Session is offered, so nothing prints" }
        if preset == .nonstop { return "Nonstop is never printed" }
        guard event.printingEnabled else { return "Digital only: nothing prints" }
        let copies = "\(event.copiesPerSession) \(event.copiesPerSession == 1 ? "copy" : "copies")"
        return event.printsOnRequest ? "\(copies) when a guest taps Print" : "\(copies) per Session"
    }
}

extension View {
    /// Puts "What guests get" beside an Event page when there's room (a booth iPad); nothing on a phone.
    func guestPreview(_ kind: GuestPreview.Kind) -> some View { modifier(GuestPreviewBeside(kind: kind)) }
}

private struct GuestPreviewBeside: ViewModifier {
    let kind: GuestPreview.Kind
    @State private var width: CGFloat = 0

    /// The form keeps at least 520 pt.
    private var fits: Bool { width >= 820 }

    func body(content: Content) -> some View {
        HStack(spacing: 0) {
            content
            if fits {
                GuestPreviewPane(kind: kind)
                    .frame(width: 290)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(Color(.systemGroupedBackground))
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

struct GuestPreviewPane: View {
    @Environment(EventStore.self) private var store
    let kind: GuestPreview.Kind
    @State private var print: UIImage?

    private struct PrintKey: Equatable {
        let layout: Layout?
        let carriesOverlay: Bool
        let name: String
        let overlay: String?
        let logo: Int
        let logoVariants: LogoVariants
        let revision: Int
        let oneStripBlackAndWhite: Bool
    }

    var body: some View {
        let preview = GuestPreview(store: store)
        VStack(spacing: 14) {
            Text("What guests get").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            switch kind {
            case .startScreen:
                StartScreenPreview(look: store.event.look, eventName: store.event.name, logo: store.logoImage(for: .start),
                                   presets: preview.presets, showsRecents: preview.showsRecents, width: 258)
            case .print:
                printView(preview)
            case .session:
                tile("First Shot countdown") { countdown(preview) }
                tile("Review · \(preview.reviewSeconds) s") { review(preview) }
            }
        }
        .padding(.top, 16)
        .padding(.trailing, 20)
        .padding(.leading, 12)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .task(id: printKey(preview)) { await renderPrint(preview) }
    }

    // MARK: Print

    @ViewBuilder
    private func printView(_ preview: GuestPreview) -> some View {
        Group {
            if preview.layout == nil {
                Image(systemName: "photo.badge.exclamationmark").font(.largeTitle).foregroundStyle(.secondary).frame(height: 140)
            } else if let print {
                Image(uiImage: print).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .opacity(store.event.printingEnabled && preview.printPreset != .nonstop ? 1 : 0.55)
            } else {
                ProgressView().frame(height: 140)
            }
        }
        .frame(maxHeight: 400)
        .fixedSize(horizontal: false, vertical: true)
        if let preset = preview.printPreset { Text(preset.displayName).font(.subheadline) }
        Text(preview.printCaption).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }

    private func printKey(_ preview: GuestPreview) -> PrintKey? {
        guard kind != .startScreen else { return nil }
        return PrintKey(layout: preview.layout, carriesOverlay: preview.carriesOverlay, name: store.event.name,
                        overlay: store.event.overlayFileName, logo: store.logoRevision,
                        logoVariants: store.event.logoVariants, revision: store.layouts.revision,
                        oneStripBlackAndWhite: store.event.oneStripBlackAndWhite)
    }

    /// Drawn by the recipe a real Session uses, from the sample Shots.
    private func renderPrint(_ preview: GuestPreview) async {
        guard kind != .startScreen, let layout = preview.layout else { print = nil; return }
        let recipe = CompositeRecipe(layout: layout, overlay: preview.carriesOverlay ? store.overlayImage() : nil,
                                     event: store.event, store: store)
        let image = await Task.detached {
            UncheckedBox(recipe.render(shots: LayoutThumbnails.sampleShots(width: 700), scale: 0.4))
        }.value
        if !Task.isCancelled { print = image.value }
    }

    // MARK: Session

    private func tile(_ caption: String, @ViewBuilder _ content: () -> some View) -> some View {
        let look = store.event.look
        return VStack(spacing: 6) {
            content()
                .frame(width: 258, height: 172)
                .background(look.ground)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            Text(caption).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func countdown(_ preview: GuestPreview) -> some View {
        let look = store.event.look
        return VStack(spacing: 4) {
            Text("\(preview.countdown)").font(look.display(84)).foregroundStyle(look.ink)
            if preview.poseHints {
                Label("Pose hint", systemImage: "figure.arms.open").font(look.body(15, weight: .semibold)).foregroundStyle(look.accent)
            }
        }
    }

    private func review(_ preview: GuestPreview) -> some View {
        let look = store.event.look
        return HStack(spacing: 14) {
            if let print { Image(uiImage: print).resizable().scaledToFit().frame(maxWidth: 120, maxHeight: 140) }
            VStack(spacing: 8) {
                ForEach(Array(preview.reviewButtons.enumerated()), id: \.offset) { index, title in
                    Text(title)
                        .font(look.body(14, weight: .semibold))
                        .frame(width: 86, height: 34)
                        .foregroundStyle(index == 0 ? look.accentInk : look.ink)
                        .background {
                            if index == 0 { Capsule().fill(look.accent) } else { Capsule().strokeBorder(look.ink.opacity(0.5)) }
                        }
                }
            }
        }
        .padding(10)
    }
}

/// The start screen in small: the Look's ground, the Event's name or logo, and the buttons offered.
struct StartScreenPreview: View {
    let look: BoothLook
    let eventName: String
    let logo: UIImage?
    let presets: [SessionPreset]
    let showsRecents: Bool
    let width: CGFloat

    private let designSize = GuestMetrics.designSize

    var body: some View {
        ZStack {
            LookGroundView(look: look)
            LookMotifView(look: look)
            VStack(spacing: 0) {
                if let logo {
                    Image(uiImage: logo).resizable().scaledToFit().frame(height: 120)
                }
                Text(eventName.isEmpty ? "Your party" : eventName)
                    .font(look.display(GuestTextStep.display))
                    .foregroundStyle(look.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                Spacer()
                tiles
            }
            .padding(90)
            if showsRecents {
                RoundedRectangle(cornerRadius: 20).fill(look.ink.opacity(0.25)).frame(width: 190, height: 250)
                    .overlay { Image(systemName: "photo").font(.system(size: 60)).foregroundStyle(look.ink) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .padding(.trailing, 60)
            }
        }
        .frame(width: designSize.width, height: designSize.height)
        .environment(\.boothLook, look)
        .scaleEffect(width / designSize.width, anchor: .topLeading)
        .frame(width: width, height: width * designSize.height / designSize.width, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var tiles: some View {
        HStack(spacing: 14) {
            ForEach(Array(presets.enumerated()), id: \.element) { index, preset in
                VStack(spacing: 8) {
                    Image(systemName: preset.guestSymbol).font(.system(size: 38))
                    Text(preset.guestTitle).font(look.body(28, weight: .semibold)).lineLimit(2).minimumScaleFactor(0.5)
                        .multilineTextAlignment(.center)
                }
                .padding(8)
                .frame(maxWidth: index == 0 ? 330 : 210)
                .frame(height: 150)
                .foregroundStyle(index == 0 ? look.accentInk : look.ink)
                .background {
                    if index == 0 { look.buttonShape.shape(in: look).fill(look.accent) }
                    else { look.buttonShape.shape(in: look).stroke(look.ink.opacity(0.4), lineWidth: 3) }
                }
            }
        }
    }
}
