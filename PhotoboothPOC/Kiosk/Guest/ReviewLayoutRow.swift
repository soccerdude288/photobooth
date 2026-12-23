import SwiftUI

/// Review's row of Layouts a guest can switch to (`SessionFlow.layoutChoices`, the Event's own
/// first, up to three). Each slot is this Session's Shots in that Layout, rendered small in the
/// background while Review already shows the Composite. Until a slot's thumbnail is ready it shows
/// a placeholder and can't be tapped; no slot can be tapped while a switch renders.
struct ReviewLayoutRow: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(\.guestMetrics) private var m

    let choices: [Layout]
    /// The width of Review's text column, which the row fills.
    let width: CGFloat

    @State private var thumbnails: [String: UIImage] = [:]
    /// The slot a guest tapped, which shows a spinner while its Composite renders.
    @State private var picked: String?

    /// A 4×6 canvas at this scale is 252×168 px: sharp in a slot about 110 pt wide, and quick to
    /// render three of on the iPad.
    static let thumbnailScale: CGFloat = 0.14

    var body: some View {
        VStack(alignment: .leading, spacing: m.scaled(12)) {
            Text("Try another layout")
                .font(theme.body(26, weight: .semibold))
                .foregroundStyle(theme.ink.opacity(0.76))
                .accessibilityHidden(true)
            HStack(spacing: gap) {
                ForEach(Array(choices.enumerated()), id: \.element.id) { index, layout in
                    slot(layout, index: index)
                }
            }
        }
        .task(id: renderKey) { await renderThumbnails() }
        .onChange(of: flow.isSwitchingLayout) { _, switching in
            if !switching { picked = nil }
        }
    }

    private var gap: CGFloat { m.scaled(14) }

    /// Every choice has the Session's orientation (`GuestLayoutChoices`), so one size fits the row:
    /// landscape slots share the column's width, portrait ones are capped in height.
    private var slotSize: CGSize {
        let isPortrait = choices.first?.isPortrait ?? false
        let canvas = Layout.canvasSize(isPortrait: isPortrait)
        let aspect = canvas.width / canvas.height
        let widest = (width - gap * CGFloat(GuestLayoutChoices.maxOptions - 1)) / CGFloat(GuestLayoutChoices.maxOptions)
        let height = min(widest / aspect, m.scaled(150))
        return CGSize(width: height * aspect, height: height)
    }

    private func slot(_ layout: Layout, index: Int) -> some View {
        let isCurrent = layout.id == flow.currentLayout.id
        let thumbnail = thumbnails[layout.id]
        let corner = m.scaled(9)
        return Button {
            // The current Layout stays enabled so it doesn't look unavailable; tapping it does nothing.
            guard !isCurrent else { return }
            picked = layout.id
            flow.switchLayout(to: layout)
        } label: {
            ZStack {
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle()
                        .fill(theme.ink.opacity(0.08))
                        .overlay { Image(systemName: "photo").font(.system(size: m.type(28))).foregroundStyle(theme.ink.opacity(0.4)) }
                }
                if picked == layout.id && flow.isSwitchingLayout {
                    Rectangle().fill(.black.opacity(0.35))
                    ProgressView().tint(.white)
                }
            }
            .frame(width: slotSize.width, height: slotSize.height)
            .clipShape(RoundedRectangle(cornerRadius: corner))
            .overlay {
                RoundedRectangle(cornerRadius: corner)
                    .strokeBorder(isCurrent ? theme.accent : theme.ink.opacity(0.38),
                                  lineWidth: isCurrent ? m.pick(4, compact: 3) : m.pick(2, compact: 1.5))
            }
            .shadow(color: isCurrent ? theme.glow.opacity(0.6) : .clear, radius: m.scaled(10))
            .contentShape(RoundedRectangle(cornerRadius: corner))
        }
        .buttonStyle(.plain)
        .disabled(thumbnail == nil || flow.isSwitchingLayout)
        .accessibilityLabel("Layout \(index + 1) of \(choices.count), \(layout.displayName)")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("reviewLayout\(index + 1)")
    }

    /// Re-render when the choices or the Session's Shots change (a Retake brings new Shots).
    private var renderKey: [String] {
        choices.map(\.id) + flow.shotThumbnails.map { "\(ObjectIdentifier($0).hashValue)" }
    }

    /// One Layout at a time, off the main actor, from the Shots' thumbnails (already in memory and
    /// far smaller than the camera's JPEGs). Each slot fills in as soon as its render is done.
    private func renderThumbnails() async {
        thumbnails = [:]
        let shots = UncheckedBox(flow.shotThumbnails)
        guard !shots.value.isEmpty else { return }
        // Cropped as the Session's Composite is (its Shots' focuses); a missing thumbnail centres them all.
        let focuses = flow.shots.count == shots.value.count ? flow.shots.map(\.focus) : []
        let renderer = flow.renderer
        for layout in choices {
            let recipe = flow.compositeRecipe(for: layout, event: flow.event)
            let image = await Task.detached(priority: .userInitiated) {
                UncheckedBox(recipe.render(shots: shots.value, focuses: focuses, renderer: renderer, scale: Self.thumbnailScale))
            }.value.value
            guard !Task.isCancelled else { return }
            thumbnails[layout.id] = image
        }
    }
}
