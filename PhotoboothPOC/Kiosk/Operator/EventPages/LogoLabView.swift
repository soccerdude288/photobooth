import PhotosUI
import SwiftUI

/// This Event → Name & Look → Logo → Logo lab. The original and what
/// the lab sees in it; the four places the logo is drawn, each with the version it uses drawn for real
/// over what's behind it, its verdict, and other versions to pick; the backdrops the lab checks against.
/// Every change saves to the Event at once.
struct LogoLabView: View {
    @Environment(EventStore.self) private var store
    @Environment(AppEnvironment.self) private var env
    @State private var model: LogoLabModel?
    @State private var width: CGFloat = 0

    var body: some View {
        Group {
            if let model {
                LogoLabContent(model: model, wide: width >= 600)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(.systemGroupedBackground))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .navigationTitle("Logo lab")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard model == nil else { return }
            let made = LogoLabModel(store: store, camera: env.camera, assistant: AssistantServices.provider)
            model = made
            await made.start()
        }
        .onDisappear { model?.stop() }
    }
}

private struct LogoLabContent: View {
    @Environment(EventStore.self) private var store
    let model: LogoLabModel
    let wide: Bool
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var assistantKeySaved = AssistantServices.key.isSaved
    private var connectivity: AssistantConnectivity { AssistantServices.connectivity }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                Text("Where the logo goes")
                    .font(.title3.weight(.semibold))
                    .padding(.top, 4)
                ForEach(LogoPlace.allCases, id: \.self) { place in
                    PlaceRow(model: model, place: place, wide: wide)
                }
                backdropsCard
            }
            .padding(wide ? 24 : 16)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task(id: model.inputs) { await model.rescoreIfNeeded() }
        .onChange(of: store.event.logoVariants) { _, _ in model.refreshPreviews() }
        .onChange(of: store.vaultState) { _, _ in Task { await model.reloadBackdrops() } }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                var picked: [Data] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self) { picked.append(data) }
                }
                photoItems = []
                await model.addFromPhotos(picked)
            }
        }
        .operatorIdleHold(model.venueShot != nil || model.isAsking)
        .onAppear { assistantKeySaved = AssistantServices.key.isSaved }
        .sheet(isPresented: Binding(get: { model.askPayload != nil }, set: { if !$0 { model.askPayload = nil } })) {
            if let payload = model.askPayload {
                AskAssistantSheet(payload: payload, onSend: { model.sendAsk() }, onCancel: { model.cancelAsk() })
            }
        }
        .alert(model.message ?? "", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        }
    }

    // MARK: Header: the original, what the lab sees, the suggestion

    private var header: some View {
        LabCard {
            VStack(alignment: .leading, spacing: 18) {
                if wide {
                    HStack(alignment: .top, spacing: 24) { original; findings }
                } else {
                    VStack(alignment: .leading, spacing: 16) { original; findings }
                }
                Divider()
                suggestionArea
            }
        }
    }

    private var original: some View {
        VStack(spacing: 6) {
            ZStack {
                Checkerboard()
                if let image = model.original {
                    Image(uiImage: image).resizable().scaledToFit().padding(12)
                }
            }
            .frame(width: 170, height: 170)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary) }
            .accessibilityLabel("The logo as imported")
            .accessibilityIdentifier("logoLab.original")
            Text("As imported").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var findings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What the lab sees").font(.headline)
            if let shape = model.shape {
                ForEach(LogoLabWording.analysis(shape), id: \.self) { finding in
                    Label(finding.text, systemImage: finding.systemImage)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Label {
                    Text("Main colour")
                } icon: {
                    Circle().fill(Color(shape.dominantColour)).frame(width: 16, height: 16)
                        .overlay { Circle().strokeBorder(.secondary.opacity(0.5)) }
                }
                .font(.subheadline)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("logoLab.findings")
    }

    private var suggestionArea: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.isComputing || model.suggestion == nil && model.original != nil {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Working out suggestions. You can keep picking versions meanwhile.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("logoLab.computing")
            } else if let suggestion = model.suggestion {
                Text(LogoLabWording.summary(suggestion))
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("logoLab.summary")
            }
            if wide {
                HStack(spacing: 12) {
                    useSuggestionsButton
                    askButton
                    defaultMenu
                    Spacer(minLength: 12)
                    backToOriginalButton
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    useSuggestionsButton
                    askButton
                    defaultMenu
                    backToOriginalButton
                }
            }
            assistantStatus
            if let suggestion = model.suggestion, let reason = LogoLabWording.defaultReason(model.variants, suggestion: suggestion) {
                Text("The default is what every place uses unless it has its own version. \(reason)")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("logoLab.defaultReason")
            }
        }
    }

    private var useSuggestionsButton: some View {
        Button {
            model.useSuggestions()
        } label: {
            Label(model.suggestionsInUse ? "Suggestions in use" : "Use suggestions",
                  systemImage: model.suggestionsInUse ? "checkmark" : "wand.and.stars")
        }
        .buttonStyle(.borderedProminent)
        .foregroundStyle(.black)
        .disabled(model.suggestion == nil || model.suggestionsInUse)
        .accessibilityIdentifier("logoLab.useSuggestions")
    }

    // MARK: Ask the assistant

    private var askAvailability: LogoLabModel.AskAvailability {
        model.askAvailability(keySaved: assistantKeySaved, online: connectivity.isOnline)
    }

    @ViewBuilder
    private var askButton: some View {
        let availability = askAvailability
        if availability != .hidden {
            VStack(alignment: .leading, spacing: 2) {
                Button {
                    Task { await model.prepareAsk() }
                } label: {
                    HStack(spacing: 6) {
                        Label("Ask the assistant", systemImage: "sparkles").lineLimit(1)
                        if model.isPreparingAsk { ProgressView().controlSize(.small) }
                    }
                }
                .buttonStyle(.bordered)
                .disabled(availability != .ready)
                .accessibilityHint(Self.reason(availability) ?? "Shows what would be sent before anything goes")
                .accessibilityIdentifier("logoLab.ask")
                if case .disabled(let reason) = availability, !model.isAsking {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("logoLab.askUnavailable")
                }
            }
        }
    }

    static func reason(_ availability: LogoLabModel.AskAvailability) -> String? {
        if case .disabled(let reason) = availability { return reason }
        return nil
    }

    /// The request in flight, a failure, or the assistant's pick.
    @ViewBuilder
    private var assistantStatus: some View {
        if model.isAsking {
            HStack(spacing: 10) {
                ProgressView()
                Text("Asking the assistant…").font(.subheadline).foregroundStyle(.secondary)
                Button("Cancel") { model.cancelAsk() }
                    .buttonStyle(.bordered).controlSize(.small)
                    .accessibilityIdentifier("logoLab.askCancel")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("logoLab.asking")
        } else if let message = model.assistantMessage {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("logoLab.assistantError")
        }
        if let pick = model.assistantPick {
            let name = LogoLabWording.name(pick.defaultChoice.treatment)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Label {
                    Text("\(Text("Assistant's pick:").fontWeight(.semibold)) \(name) as the default. \(Text(pick.defaultChoice.reason).foregroundStyle(.secondary))")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "sparkles")
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("logoLab.assistantPick")
                Spacer(minLength: 0)
                if model.variants.defaultTreatment != pick.defaultChoice.treatment {
                    Button("Make default") { model.makeDefault(pick.defaultChoice.treatment) }
                        .buttonStyle(.bordered).controlSize(.small)
                        .accessibilityIdentifier("logoLab.assistantMakeDefault")
                }
            }
        }
    }

    private var defaultMenu: some View {
        Menu {
            ForEach(Array(model.candidates.enumerated()), id: \.offset) { index, treatment in
                Button {
                    model.makeDefault(treatment)
                } label: {
                    if treatment == model.variants.defaultTreatment {
                        Label(LogoLabWording.name(treatment), systemImage: "checkmark")
                    } else {
                        Text(LogoLabWording.name(treatment))
                    }
                }
                .accessibilityIdentifier("logoLab.makeDefault.\(index)")
            }
        } label: {
            Label("Default: \(LogoLabWording.name(model.variants.defaultTreatment))", systemImage: "star")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("logoLab.defaultMenu")
    }

    private var backToOriginalButton: some View {
        Button(role: .destructive) {
            model.backToOriginal()
        } label: {
            Label("Back to original", systemImage: "arrow.uturn.backward")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .disabled(model.isOriginal)
        .accessibilityIdentifier("logoLab.backToOriginal")
    }

    // MARK: Backdrops

    private var backdropsCard: some View {
        LabCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("Backdrops").font(.title3.weight(.semibold))
                    if model.isLoadingBackdrops { ProgressView() }
                }
                Text("The corner and the thank-you screen are checked against these photos, and the hardest one counts: this Event's latest Shots and photos you add. The built-in hard cases count only until there's a real photo.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        PhotosPicker(selection: $photoItems, maxSelectionCount: 6, matching: .images) {
                            ActionTile(title: "Add from Photos", systemImage: "photo.badge.plus")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("logoLab.addFromPhotos")
                        venueTile
                        ForEach(model.backdrops) { backdrop in
                            backdropTile(backdrop)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    @ViewBuilder
    private var venueTile: some View {
        if let shot = model.venueShot {
            VStack(spacing: 8) {
                Text(Self.phaseText(shot.test.phase))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                Button("Cancel") { model.cancelVenueShot() }
                    .buttonStyle(.bordered).controlSize(.small)
            }
            .frame(width: ActionTile.size.width, height: ActionTile.size.height)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("logoLab.venueCountdown")
        } else {
            Button { Task { await model.takeVenueShot() } } label: {
                ActionTile(title: "Take a venue test shot", systemImage: "camera")
            }
            .buttonStyle(.plain)
            .disabled(!model.canTakeVenueShot)
            .accessibilityIdentifier("logoLab.venueShot")
        }
    }

    static func phaseText(_ phase: ShutterTestShot.Phase) -> String {
        switch phase {
        case .countdown(let n): "\(n)"
        case .flash: "Smile"
        case .developing: "…"
        case .idle, .done, .failed: ""
        }
    }

    private func backdropTile(_ backdrop: LogoBackdrop) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let thumb = model.thumbnails[backdrop.id] {
                    Image(uiImage: thumb).resizable().scaledToFill()
                } else {
                    Color(.tertiarySystemFill)
                }
            }
            .frame(width: ActionTile.size.width, height: ActionTile.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .topTrailing) {
                if backdrop.isRemovable {
                    Button {
                        Task { await model.remove(backdrop) }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title2)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.6))
                            .padding(6)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(backdrop.name)")
                    .accessibilityIdentifier("logoLab.removeBackdrop")
                }
            }
            Text(backdrop.name).font(.caption.weight(.semibold)).lineLimit(1)
            Text(Self.sourceName(backdrop.source)).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(width: ActionTile.size.width, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("logoLab.backdrop")
    }

    static func sourceName(_ source: LogoBackdrop.Source) -> String {
        switch source {
        case .eventShot: "This Event"
        case .fromPhotos: "Added from Photos"
        case .venueTestShot: "Venue test shot"
        case .sample: "Built-in"
        }
    }
}

// MARK: - A place

private struct PlaceRow: View {
    @Environment(EventStore.self) private var store
    let model: LogoLabModel
    let place: LogoPlace
    let wide: Bool

    private var used: Bool { model.uses(place) }
    private var current: LogoTreatment { model.variants.treatment(for: place) }
    private var advice: LogoSuggestion.PlaceAdvice? { model.suggestion?.places[place] }
    private var assistantChoice: LogoAssistantPick.Choice? { model.assistantChoice(place) }

    var body: some View {
        LabCard {
            VStack(alignment: .leading, spacing: 12) {
                titleLine
                Text(LogoLabWording.behind(place, look: model.look, scored: used,
                                           worstBackdrop: model.backdropName(model.worstBackdrop(place, current)),
                                           backdropCount: model.scoredBackdrops.count))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if used {
                    showing
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 12) { previews }
                    }
                    .scrollIndicators(.hidden)
                    candidates
                }
            }
        }
        .opacity(used ? 1 : 0.75)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("logoLab.place.\(place.rawValue)")
    }

    private var titleLine: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(LogoLabWording.title(place)).font(.headline)
            if used {
                if model.variants.isOverridden(place) {
                    Badge(text: "Own version", prominent: true)
                        .accessibilityIdentifier("logoLab.status.\(place.rawValue)")
                } else {
                    Badge(text: "Default", prominent: false)
                        .accessibilityIdentifier("logoLab.status.\(place.rawValue)")
                }
            } else {
                Badge(text: "Not used by this Layout", prominent: false)
                    .accessibilityIdentifier("logoLab.status.\(place.rawValue)")
            }
            Spacer(minLength: 8)
            if used {
                if let score = model.score(place, current) {
                    VerdictLabel(verdict: score.verdict)
                        .accessibilityIdentifier("logoLab.verdict.\(place.rawValue)")
                } else if model.isComputing {
                    Text("Checking…").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var showing: some View {
        let why = current == assistantChoice?.treatment
            ? "The assistant's pick: \(assistantChoice?.reason ?? "")"
            : LogoLabWording.why(place, variants: model.variants, suggestion: model.suggestion)
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            (Text("Shows: ").foregroundStyle(.secondary) + Text(LogoLabWording.name(current)).fontWeight(.semibold)
                + Text(why.map { ". \($0)" } ?? ""))
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("logoLab.why.\(place.rawValue)")
            Spacer(minLength: 0)
            if model.variants.isOverridden(place) {
                Button("Use default") { model.useDefault(for: place) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("logoLab.useDefault.\(place.rawValue)")
            }
        }
    }

    // MARK: Previews of the chosen version

    @ViewBuilder
    private var previews: some View {
        let image = model.variantImages[current]
        switch place {
        case .corner:
            let ids = model.rowBackdrops(.corner)
            let worst = model.worstBackdrop(.corner, current)
            ForEach(ids, id: \.self) { id in
                PreviewTile(image: model.previews[.init(place: .corner, treatment: current, backdrop: id)],
                            size: CGSize(width: wide ? 170 : 140, height: wide ? 150 : 124),
                            caption: model.backdropName(id), hardest: id == worst && ids.count > 1)
            }
        case .paper:
            PreviewTile(image: model.previews[.init(place: .paper, treatment: current, backdrop: nil)],
                        size: CGSize(width: wide ? 260 : 220, height: wide ? 150 : 124), caption: "Paper panel", hardest: false)
        case .start:
            ScreenTile(caption: "Start screen", hardest: false, width: wide ? 260 : 220) {
                StartScreenMini(look: model.look, eventName: store.event.name, logo: image, backing: current.backing, width: wide ? 260 : 220)
            }
        case .thankYou:
            let ids = model.rowBackdrops(.thankYou)
            let worst = model.worstBackdrop(.thankYou, current)
            if ids.isEmpty {
                ScreenTile(caption: "Thank-you screen", hardest: false, width: 220) {
                    ThankYouMini(look: model.look, photo: nil, logo: image, backing: current.backing, width: 220)
                }
            }
            ForEach(ids, id: \.self) { id in
                ScreenTile(caption: model.backdropName(id), hardest: id == worst && ids.count > 1, width: wide ? 220 : 190) {
                    ThankYouMini(look: model.look, photo: model.thumbnails[id], logo: image, backing: current.backing,
                                 width: wide ? 220 : 190)
                }
            }
        }
    }

    // MARK: Other versions

    @ViewBuilder
    private var candidates: some View {
        if let advice {
            VStack(alignment: .leading, spacing: 8) {
                Text("Versions to pick from").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(Array(model.candidates(for: place).enumerated()), id: \.offset) { index, treatment in
                            candidate(treatment, index: index, score: advice.score(for: treatment) ?? model.score(place, treatment))
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
                if let assistantChoice {
                    Label {
                        Text("\(Text("Assistant's pick:").fontWeight(.semibold)) \(LogoLabWording.name(assistantChoice.treatment)). \(Text(assistantChoice.reason).foregroundStyle(.secondary))")
                    } icon: {
                        Image(systemName: "sparkles")
                    }
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("logoLab.assistantReason.\(place.rawValue)")
                }
            }
        }
    }

    private func candidate(_ treatment: LogoTreatment, index: Int, score: LogoSuggestion.Score?) -> some View {
        let selected = treatment == current
        let isDefault = treatment == model.variants.defaultTreatment
        let isAssistantPick = treatment == assistantChoice?.treatment
        let size = CGSize(width: 132, height: 92)
        return Button {
            model.choose(treatment, for: place)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                candidatePreview(treatment, size: size)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: selected ? 3 : 1)
                    }
                    .overlay(alignment: .topLeading) {
                        if isDefault { Badge(text: "Default", prominent: false, small: true).padding(4) }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if isAssistantPick { Badge(text: "Assistant's pick", prominent: true, small: true).padding(4) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.black, Color.accentColor)
                                .font(.title3)
                                .padding(4)
                        }
                    }
                Text(LogoLabWording.name(treatment))
                    .font(.caption.weight(.semibold))
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                if let score {
                    VerdictLabel(verdict: score.verdict, score: score.score, small: true)
                }
            }
            .frame(width: size.width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { model.makeDefault(treatment) } label: { Label("Make this the default", systemImage: "star") }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(LogoLabWording.name(treatment))\(isDefault ? ", default" : "")\(isAssistantPick ? ", Assistant's pick" : "")\(score.map { ", \($0.verdict.title)" } ?? "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("logoLab.candidate.\(place.rawValue).\(index)")
    }

    @ViewBuilder
    private func candidatePreview(_ treatment: LogoTreatment, size: CGSize) -> some View {
        let image = model.variantImages[treatment]
        switch place {
        case .corner:
            let id = model.candidateBackdrop(.corner, treatment)
            PreviewImage(image: model.previews[.init(place: .corner, treatment: treatment, backdrop: id)])
        case .paper:
            PreviewImage(image: model.previews[.init(place: .paper, treatment: treatment, backdrop: nil)])
        case .start:
            ZoomedOnLogo(size: size, logoY: 0.22) { width in
                StartScreenMini(look: model.look, eventName: store.event.name, logo: image, backing: treatment.backing, width: width)
            }
        case .thankYou:
            let id = model.candidateBackdrop(.thankYou, treatment)
            ZoomedOnLogo(size: size, logoY: 0.28) { width in
                ThankYouMini(look: model.look, photo: id.flatMap { model.thumbnails[$0] }, logo: image, backing: treatment.backing,
                             width: width)
            }
        }
    }
}

/// A screen miniature drawn larger than its tile and cut to the part around the logo, so a candidate's
/// tile shows the mark big enough to judge. `logoY`: the logo's centre, as a share of the screen's height.
private struct ZoomedOnLogo<Content: View>: View {
    let size: CGSize
    let logoY: CGFloat
    var zoom: CGFloat = 2.4
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        let width = size.width * zoom
        let height = width * GuestMetrics.designSize.height / GuestMetrics.designSize.width
        let top = min(max(logoY * height - size.height / 2, 0), height - size.height)
        content(width)
            .offset(x: -(width - size.width) / 2, y: -top)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
    }
}

// MARK: - Pieces

/// A grouped card, like a Form section.
private struct LabCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct Badge: View {
    let text: String
    let prominent: Bool
    var small = false

    var body: some View {
        Text(text)
            .font(small ? .caption2.weight(.semibold) : .caption.weight(.semibold))
            .padding(.horizontal, small ? 6 : 8)
            .padding(.vertical, small ? 2 : 3)
            .foregroundStyle(prominent ? Color.black : Color.primary)
            .background(prominent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.regularMaterial), in: Capsule())
            .accessibilityLabel(text)
    }
}

private struct VerdictLabel: View {
    let verdict: LogoSuggestion.Verdict
    var score: Double?
    var small = false

    private var symbol: String {
        switch verdict {
        case .readsWell: "checkmark.circle.fill"
        case .borderline: "exclamationmark.triangle.fill"
        case .getsLost: "eye.slash.fill"
        }
    }

    private var colour: Color {
        switch verdict {
        case .readsWell: .green
        case .borderline: .orange
        case .getsLost: .red
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(colour)
            Text(verdict.title)
        }
        .font(small ? .caption2.weight(.medium) : .subheadline.weight(.semibold))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(verdict.title)
    }
}

private struct PreviewImage: View {
    let image: UIImage?

    var body: some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            ZStack {
                Color(.tertiarySystemFill)
                ProgressView()
            }
        }
    }
}

private struct PreviewTile: View {
    let image: UIImage?
    let size: CGSize
    let caption: String?
    let hardest: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PreviewImage(image: image)
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            TileCaption(caption: caption, hardest: hardest)
        }
        .frame(width: size.width, alignment: .leading)
    }
}

private struct ScreenTile<Content: View>: View {
    let caption: String?
    let hardest: Bool
    let width: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            content
            TileCaption(caption: caption, hardest: hardest)
        }
        .frame(width: width, alignment: .leading)
    }
}

private struct TileCaption: View {
    let caption: String?
    let hardest: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if hardest {
                Label("Hardest", systemImage: "exclamationmark.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
            }
            Text(caption ?? "").lineLimit(1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct ActionTile: View {
    static let size = CGSize(width: 150, height: 100)
    let title: String
    let systemImage: String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage).font(.title2)
            Text(title).font(.caption.weight(.semibold)).multilineTextAlignment(.center)
        }
        .foregroundStyle(isEnabled ? Color.accentColor : Color.secondary)
        .padding(8)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4])).foregroundStyle(.secondary.opacity(0.5)) }
    }
}

/// Grey and white squares: where the logo is clear.
private struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let side: CGFloat = 12
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.92)))
            for row in 0..<Int(ceil(size.height / side)) {
                for column in 0..<Int(ceil(size.width / side)) where (row + column).isMultiple(of: 2) {
                    context.fill(Path(CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side, width: side, height: side)),
                                 with: .color(Color(white: 0.78)))
                }
            }
        }
    }
}

/// The start screen in small, its logo drawn as the start screen draws this variant.
private struct StartScreenMini: View {
    let look: BoothLook
    let eventName: String
    let logo: UIImage?
    let backing: LogoTreatment.Backing
    let width: CGFloat

    var body: some View {
        LookPosterPreview(look: look, eventName: eventName.isEmpty ? "Your party" : eventName, logo: logo, width: width,
                          logoBacking: backing)
    }
}

/// The thank-you screen in small: the camera view (a backdrop) blurred and dimmed as `ThankYouScreen` does,
/// the logo as it draws this variant, the check and "Thank you!".
private struct ThankYouMini: View {
    let look: BoothLook
    let photo: UIImage?
    let logo: UIImage?
    let backing: LogoTreatment.Backing
    let width: CGFloat

    private let designSize = GuestMetrics.designSize

    var body: some View {
        ZStack {
            if let photo {
                PhotoBlurredBackdrop(radius: 40, dim: 0.35) {
                    Image(uiImage: photo).resizable().scaledToFill()
                        .frame(width: designSize.width, height: designSize.height)
                        .clipped()
                }
            } else {
                LookGroundView(look: look)
            }
            VStack(spacing: 28) {
                if let logo { HostLogoImage(image: logo, backing: backing, height: 130) }
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 150))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(look.accentInk, look.accent)
                Text("Thank you!")
                    .font(look.display(136))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .padding(48)
        }
        .frame(width: designSize.width, height: designSize.height)
        .environment(\.boothLook, look)
        .scaleEffect(width / designSize.width, anchor: .topLeading)
        .frame(width: width, height: width * designSize.height / designSize.width, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }
}

// MARK: - Ask the assistant: what will be sent

/// Lists exactly what Ask the assistant sends (the payload's own items), before anything goes.
private struct AskAssistantSheet: View {
    let payload: LogoCritiquePayload
    let onSend: () -> Void
    let onCancel: () -> Void
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.adaptive(minimum: 120, maximum: 160), spacing: 12, alignment: .top)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("This goes to the AI assistant with your API key, for a second opinion on the logo's versions. It only picks settings; the app redraws nothing from it.")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(summary)
                        .font(.headline)
                        .accessibilityIdentifier("logoLab.askSummary")
                    if let logo = payload.logo { section("The logo", [logo]) }
                    if !payload.versions.isEmpty { section("\(count(payload.versions.count, "version")) the lab drew", payload.versions) }
                    if !payload.backdrops.isEmpty { section(count(payload.backdrops.count, "photo"), payload.backdrops) }
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Your guests' photos are never sent.").fontWeight(.semibold)
                            if payload.withheldShots > 0 {
                                Text("\(count(payload.withheldShots, "Shot")) from this Event stay on this iPad.")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "lock.shield")
                    }
                    .font(.subheadline)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("logoLab.askGuestsNote")
                }
                .padding(20)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Ask the assistant")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onCancel(); dismiss() }
                        .accessibilityIdentifier("logoLab.askSheetCancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { onSend(); dismiss() }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("logoLab.askSend")
                }
            }
        }
    }

    private var summary: String {
        var parts = ["the logo"]
        if !payload.versions.isEmpty { parts.append(count(payload.versions.count, "version")) }
        if !payload.backdrops.isEmpty { parts.append(count(payload.backdrops.count, "photo")) }
        let list = parts.count > 1 ? parts.dropLast().joined(separator: ", ") + " and " + parts.last! : parts[0]
        return "Sends \(list)."
    }

    private func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    private func section(_ title: String, _ items: [LogoCritiquePayload.Item]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.weight(.semibold))
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        ZStack {
                            if case .backdrop = item.kind {
                                Image(uiImage: item.preview).resizable().scaledToFill()
                            } else {
                                Checkerboard()
                                Image(uiImage: item.preview).resizable().scaledToFit().padding(8)
                            }
                        }
                        .frame(height: 96)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        Text(item.title).font(.caption.weight(.semibold)).lineLimit(2)
                        Text(item.origin).font(.caption2).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("logoLab.askItem")
                }
            }
        }
    }
}
