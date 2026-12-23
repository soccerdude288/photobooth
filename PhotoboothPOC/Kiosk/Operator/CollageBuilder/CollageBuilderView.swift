import SwiftUI

/// Gallery → Make a collage: a new Composite from the Event's Original Shots, from any of its
/// Sessions, in any Layout (`CollageBuilderModel`, `CollageBuilder`). The preview sits beside the
/// controls on a regular-width screen and above them on a phone.
struct CollageBuilderView: View {
    @Environment(EventStore.self) private var store
    @Environment(KioskRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var widthClass

    @State var model: CollageBuilderModel
    /// Closes the builder; with an outcome when a collage was saved.
    let finish: (CollageBuilderModel.Outcome?) -> Void

    /// The Shot index whose picker is open.
    @State private var picking: Int?
    /// The multi-select picker is open.
    @State private var pickingSeveral = false
    /// The full-size preview is open.
    @State private var showingFullSize = false
    @State private var thumbnails = LayoutThumbnails.shared
    @State private var layoutTab: String?

    var body: some View {
        NavigationStack {
            ProtectedContentGate { content }
                .navigationTitle("Make a collage")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { finish(nil) }
                            .disabled(model.isSaving)
                            .accessibilityIdentifier("cancelCollage")
                    }
                }
                .navigationDestination(item: $picking) { index in
                    OriginalShotPicker(model: model, index: index) { picking = nil }
                }
                .navigationDestination(isPresented: $pickingSeveral) {
                    SeveralShotsPicker(model: model) { pickingSeveral = false }
                }
                .fullScreenCover(isPresented: $showingFullSize) {
                    FullSizePreviewView(model: model, placeholder: model.preview) { showingFullSize = false }
                }
        }
        .task(id: store.vaultState) {
            await model.load()
            if KioskLaunch.screen == .collageBuilder { await model.pickSamplesForPreview() }
        }
        .onAppear { thumbnails.prepare(layouts: store.layouts) }
        .alert("Couldn't make the collage", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK", role: .cancel) { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
        .gesture(TouchActivity { router.noteActivity() })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.CollageBuilder")
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView("Finding original Shots…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .locked:
            ContentUnavailableView("The Event is locked", systemImage: "lock.fill",
                                   description: Text("Unlock it from the Gallery to use its original Shots."))
        case .empty(let reason):
            emptyState(reason)
        case .ready:
            builder
        }
    }

    // MARK: - Empty

    private func emptyState(_ reason: OriginalShotCatalog.EmptyReason) -> some View {
        ContentUnavailableView {
            Label(reason == .keepOriginalsOff ? "No original Shots" : "No original Shots yet", systemImage: "photo.stack")
        } description: {
            Text(reason == .keepOriginalsOff
                 ? "A collage is made from the Shots each Session keeps, and this Event doesn't keep them. Turn on Keep original Shots and the Sessions from then on keep theirs."
                 : "Keep original Shots is on, but no Session has kept any yet. Sessions from before it was turned on, and Test Sessions, keep none.")
                .accessibilityIdentifier("collageEmptyMessage")
        } actions: {
            Button {
                router.noteActivity()
                finish(nil)
                router.operatorSection = .printing
            } label: {
                Label("Printing & saving → Keep original Shots", systemImage: "gearshape")
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("collageOpenKeepOriginals")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("collageEmpty")
    }

    // MARK: - Builder

    @ViewBuilder
    private var builder: some View {
        if widthClass == .regular {
            HStack(alignment: .top, spacing: 0) {
                previewPane
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                ScrollView { controls.padding(24) }
                    .frame(width: 440)
            }
            .background(Color(.systemGroupedBackground))
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    previewPane.frame(height: 300)
                    controls
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
        }
    }

    private var previewPane: some View {
        VStack(spacing: 12) {
            CollagePreviewView(model: model) { showingFullSize = true }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("collagePreview")
            if model.overlayLeftOff {
                Label("The Overlay is left off: this Layout is the other way up", systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("collageOverlayLeftOff")
            }
        }
        .task(id: model.previewKey) { await model.renderPreview(debounce: .milliseconds(150)) }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 24) {
            layoutSection
            shotsSection
            saveSection
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.headline)
    }

    // MARK: Layout

    private var layoutSection: some View {
        let tabs = LayoutPickerTabs.tabs(for: store.layouts.all)
        let tabID = tabs.contains { $0.id == layoutTab } ? layoutTab
            : LayoutPickerTabs.initialTabID(in: tabs, selectedLayoutID: model.layout.id, lookID: store.event.themeID.rawValue)
        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Layout")
            if tabs.count > 1 {
                LayoutTabBar(tabs: tabs, selection: Binding(get: { tabID }, set: { layoutTab = $0 }), role: "collageBuilder")
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(tabs.first { $0.id == tabID }?.layouts ?? []) { layout in
                            layoutCard(layout).id(layout.id)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .accessibilityIdentifier("collageLayouts")
                // Opens on the chosen Layout, which may be far along a long tab.
                .onAppear { proxy.scrollTo(model.layout.id, anchor: .center) }
            }
        }
    }

    private func layoutCard(_ layout: Layout) -> some View {
        let selected = layout.id == model.layout.id
        return Button {
            router.noteActivity()
            model.choose(layout)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    Color(white: 0.12)
                    if let image = thumbnails.images[layout.id] {
                        Image(uiImage: image).resizable().scaledToFit().padding(4)
                    } else {
                        ProgressView()
                    }
                }
                .frame(width: 132, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                Text(layout.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(layout.shotCount) \(layout.shotCount == 1 ? "photo" : "photos")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 132, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemGroupedBackground)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? SnapSpotBrand.electricViolet : .clear, lineWidth: 3))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("collageLayout.\(layout.id)")
    }

    // MARK: Shots

    private var shotsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Photos")
            Text("Choose all the photos in one go, or tap a photo to choose or replace just that one. Shots can come from different Sessions.")
                .font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button {
                    router.noteActivity()
                    pickingSeveral = true
                } label: {
                    Label("Choose photos", systemImage: "checklist").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
                .accessibilityIdentifier("pickSeveral")
                Button(role: .destructive) {
                    router.noteActivity()
                    model.clearAll()
                } label: {
                    Label("Clear all", systemImage: "xmark.circle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(model.picks.isEmpty)
                .accessibilityIdentifier("clearAllPicks")
            }
            .controlSize(.large)
            VStack(spacing: 0) {
                ForEach(Array(model.shotIndices), id: \.self) { index in
                    slotRow(index)
                    if index != model.shotIndices.last { Divider().padding(.leading, 104) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemGroupedBackground)))
        }
    }

    private func slotRow(_ index: Int) -> some View {
        let shot = model.picks[index]
        let places = model.slotCount(for: index)
        return slotButton(index, shot: shot, places: places)
            .modifier(SwapActions(index: index, enabled: shot != nil, model: model, noteActivity: router.noteActivity))
    }

    private func slotButton(_ index: Int, shot: OriginalShot?, places: Int) -> some View {
        Button {
            router.noteActivity()
            picking = index
        } label: {
            HStack(spacing: 12) {
                Group {
                    if let shot {
                        OriginalShotThumbnail(shot: shot)
                    } else {
                        ZStack {
                            Color(.tertiarySystemFill)
                            Image(systemName: "plus").font(.title3).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 80, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Photo \(index + 1)").font(.body.weight(.semibold))
                    Group {
                        if let shot, let group = model.group(of: shot) {
                            Text("Shot \(shot.position), Session at \(group.date.formatted(date: .omitted, time: .shortened))")
                        } else {
                            Text("Choose a Shot")
                        }
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                    if places > 1 {
                        Text("Shown in \(places) places in this Layout").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("collageSlot.\(index)")
        .accessibilityValue(shot == nil ? "Empty" : "Chosen")
    }

    // MARK: Save

    private var saveSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Stepper(value: $model.copies, in: 1...4) {
                LabeledContent("Copies to print", value: "\(model.copies)")
            }
            .accessibilityIdentifier("collageCopies")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { saveButtons }
                VStack(spacing: 12) { saveButtons }
            }
            if model.isSaving {
                ProgressView("Saving the collage…").frame(maxWidth: .infinity)
            } else if !model.isComplete {
                Text("Choose a Shot for every photo to save.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemGroupedBackground)))
    }

    @ViewBuilder
    private var saveButtons: some View {
        Button { save(print: false) } label: {
            Label("Save to Gallery", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(!model.isComplete || model.isSaving)
        .accessibilityIdentifier("saveCollage")
        Button { save(print: true) } label: {
            Label("Save and print", systemImage: "printer.fill").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .foregroundStyle(.black)
        .disabled(!model.isComplete || model.isSaving)
        .accessibilityIdentifier("saveAndPrintCollage")
    }

    private func save(print: Bool) {
        router.noteActivity()
        Task {
            if let outcome = await model.save(print: print) { finish(outcome) }
        }
    }
}

/// The Event's Sessions newest first, each a grid of its Original Shots under the Session's time;
/// `cell` draws one Shot, given its accessibility identifier.
private struct ShotGroupsGrid<Cell: View>: View {
    let groups: [OriginalShotGroup]
    @ViewBuilder let cell: (OriginalShot, String) -> Cell

    private let columns = [GridItem(.adaptive(minimum: 140, maximum: 220), spacing: 10)]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 24, pinnedViews: []) {
            ForEach(Array(groups.enumerated()), id: \.element.id) { groupIndex, group in
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.date.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                        Text("\(group.shots.count) \(group.shots.count == 1 ? "Shot" : "Shots")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("shotGroup.\(groupIndex)")
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(Array(group.shots.enumerated()), id: \.element.id) { shotIndex, shot in
                            cell(shot, "originalShot.\(groupIndex).\(shotIndex)")
                        }
                    }
                }
            }
        }
    }
}

/// One Shot index's picker: the Event's Sessions newest first, each a grid of its Original Shots
/// under the Session's time. A Shot already filling another photo can't be chosen again.
private struct OriginalShotPicker: View {
    @Environment(KioskRouter.self) private var router
    let model: CollageBuilderModel
    let index: Int
    let done: () -> Void

    var body: some View {
        ScrollView {
            ShotGroupsGrid(groups: model.groups) { shot, id in shotButton(shot, id: id) }
                .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Photo \(index + 1)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.picks[index] != nil {
                ToolbarItem(placement: .destructiveAction) {
                    Button("Clear") {
                        model.clear(index)
                        done()
                    }
                    .accessibilityIdentifier("clearCollageSlot")
                }
            }
        }
    }

    private func shotButton(_ shot: OriginalShot, id: String) -> some View {
        let chosen = model.picks[index]?.id == shot.id
        let elsewhere = model.index(using: shot, otherThan: index)
        return Button {
            router.noteActivity()
            Task { await model.pick(shot, for: index) }
            done()
        } label: {
            OriginalShotThumbnail(shot: shot)
                .aspectRatio(3 / 2, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(chosen ? SnapSpotBrand.electricViolet : .clear, lineWidth: 3))
                .overlay(alignment: .bottomLeading) {
                    if let elsewhere {
                        Text("Photo \(elsewhere + 1)")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Capsule().fill(.black.opacity(0.7)))
                            .foregroundStyle(.white)
                            .padding(6)
                    }
                }
                .opacity(elsewhere == nil ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(elsewhere != nil)
        .accessibilityLabel("Shot \(shot.position)")
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

/// Every photo at once: tap Shots in order and they fill photos 1, 2, 3… as numbered, tap a picked
/// Shot to take it out (the later ones move up), and one more than the Layout takes is refused.
private struct SeveralShotsPicker: View {
    @Environment(KioskRouter.self) private var router
    let model: CollageBuilderModel
    let done: () -> Void

    @State private var note: String?

    var body: some View {
        ScrollView {
            ShotGroupsGrid(groups: model.groups) { shot, id in shotButton(shot, id: id) }
                .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 6) {
                Text("\(model.picks.count) of \(model.shotIndices.count) chosen. Tap Shots in the order they go in.")
                    .font(.subheadline)
                    .accessibilityIdentifier("pickSeveralCount")
                if let note {
                    Text(note)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("pickSeveralNote")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .navigationTitle("Choose photos")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: done).accessibilityIdentifier("pickSeveralDone")
            }
            ToolbarItem(placement: .destructiveAction) {
                Button("Clear all") {
                    router.noteActivity()
                    model.clearAll()
                    note = nil
                }
                .disabled(model.picks.isEmpty)
                .accessibilityIdentifier("pickSeveralClear")
            }
        }
    }

    private func shotButton(_ shot: OriginalShot, id: String) -> some View {
        let order = model.picks.first { $0.value.id == shot.id }?.key
        return Button {
            router.noteActivity()
            Task {
                let result = await model.tap(shot)
                if result == .full {
                    let count = model.shotIndices.count
                    let message = "This Layout takes \(count) \(count == 1 ? "photo" : "photos"). Tap a chosen Shot to take it out first."
                    note = message
                    AccessibilityNotification.Announcement(message).post()
                } else {
                    note = nil
                }
            }
        } label: {
            OriginalShotThumbnail(shot: shot)
                .aspectRatio(3 / 2, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(order != nil ? SnapSpotBrand.electricViolet : .clear, lineWidth: 3))
                .overlay(alignment: .topTrailing) {
                    if let order {
                        Text("\(order + 1)")
                            .font(.callout.weight(.bold))
                            .foregroundStyle(.black)
                            .frame(minWidth: 28, minHeight: 28)
                            .background(Circle().fill(SnapSpotBrand.flashCoral))
                            .padding(6)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Shot \(shot.position)")
        .accessibilityValue(order.map { "Photo \($0 + 1)" } ?? "Not chosen")
        .accessibilityAddTraits(order != nil ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

/// An Original Shot's thumbnail, read off the main actor (`EventStore.originalShotThumbnail`).
struct OriginalShotThumbnail: View {
    @Environment(EventStore.self) private var store
    let shot: OriginalShot
    @State private var image: UIImage?

    var body: some View {
        // The fill is sized by the frame it's given; the photo fills it and is cut to it.
        Color(.tertiarySystemFill)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ProgressView()
                }
            }
            .clipped()
        .task(id: shot.id) { image = await store.originalShotThumbnail(shot, maxPixel: 400) }
    }
}

/// The alternative to dragging a photo on the preview, for VoiceOver: "Swap with Photo n" actions on a
/// filled photo's row. An empty photo is a choice too, and the photo moves there.
/// There is no visible button for this.
private struct SwapActions: ViewModifier {
    let index: Int
    let enabled: Bool
    let model: CollageBuilderModel
    let noteActivity: @MainActor () -> Void

    func body(content: Content) -> some View {
        if enabled, model.shotIndices.count > 1 {
            content.accessibilityActions {
                ForEach(model.shotIndices.filter { $0 != index }, id: \.self) { other in
                    Button(model.picks[other] == nil ? "Move to Photo \(other + 1)" : "Swap with Photo \(other + 1)") {
                        noteActivity()
                        model.swap(index, other)
                    }
                }
            }
        } else {
            content
        }
    }
}
