import SwiftUI
import UniformTypeIdentifiers

/// The Preset a Layout is picked for. Each has its own Layout on the Event.
enum LayoutRole: String, CaseIterable, Identifiable {
    case strip, collage, single

    var id: Self { self }

    var title: String {
        switch self {
        case .strip: return "Photo strip Layout"
        case .collage: return "Collage Layout"
        case .single: return "Single Layout"
        }
    }

    var explanation: String {
        switch self {
        case .strip: return "Printed as two identical 2×6 strips, cut apart by the printer."
        case .collage: return "Guests take one Shot for each photo in the Layout."
        case .single: return "Single uses a Layout with one photo. Design your own with New Layout… or by editing a copy of any Layout."
        }
    }

    func includes(_ layout: Layout) -> Bool {
        switch self {
        case .single: layout.slotCount == 1
        case .strip: layout.printsAsStrips
        case .collage: layout.slotCount > 1 && !layout.printsAsStrips
        }
    }

    /// The role a Layout's photo count suits.
    init(for layout: Layout) {
        self = layout.slotCount == 1 ? .single : layout.printsAsStrips ? .strip : .collage
    }
}

extension EventStore {
    func layout(for role: LayoutRole) -> Layout {
        switch role {
        case .strip: stripLayout
        case .collage: collageLayout
        case .single: singleLayout
        }
    }

    /// Makes `layout` the Event's in a role. The note to show when that removed an Overlay that no longer fits.
    @discardableResult
    func use(_ layout: Layout, for role: LayoutRole) -> String? {
        switch role {
        case .single: event.singleLayoutID = layout.id
        case .strip: event.stripLayoutID = layout.id
        case .collage:
            if changeLayout(to: layout) {
                return "The Overlay was removed because it doesn't fit the \(layout.name) Layout."
            }
        }
        return nil
    }
}

/// This Event → Layouts & Overlay: each Preset's Layout, the Overlay, and how Layouts are chosen and cropped.
struct LayoutsView: View {
    @Environment(EventStore.self) private var store

    @State private var thumbnails = LayoutThumbnails.shared
    /// The Layout open in the builder, if any.
    @State private var editingLayout: Layout?
    @State private var importing = false
    @State private var exportingTemplate = false
    @State private var templateDocument = OverlayPNGDocument(data: Data())
    @State private var overlayMessage: String?
    @State private var overlayImportError: String?

    private var roles: [LayoutRole] {
        LayoutRole.allCases.filter { role in
            switch role {
            case .strip: store.event.settingsVisibility.stripLayout
            case .collage: true
            case .single: store.event.settingsVisibility.singleLayout
            }
        }
    }

    var body: some View {
        Form {
            Section {
                ForEach(roles) { role in
                    NavigationLink(value: OperatorRoute.layoutPicker(role)) { layoutRow(role) }
                        .accessibilityIdentifier("layoutRole.\(role.rawValue)")
                }
                Button {
                    editingLayout = BuiltInLayouts.heroAndTwo.copy(named: "New Layout")
                } label: {
                    Label("New Layout…", systemImage: "plus.rectangle.on.rectangle")
                }
                .accessibilityIdentifier("newLayout")
            } header: {
                Text("Layouts")
            } footer: {
                Text(layoutsFooter)
            }
            overlaySection
            if store.event.settingsVisibility.layoutCycle { layoutCycleSection }
            guestLayoutSection
            smartCropSection
            if store.event.settingsVisibility.stripLayout { stripColourSection }
            EventSaveErrorSection()
        }
        .guestPreview(.print)
        .navigationTitle("Layouts & Overlay")
        .operatorIdleHold(importing)
        .operatorIdleHold(exportingTemplate)
        .operatorIdleHold(overlayImportError != nil)
        .task {
            thumbnails.prepare(layouts: store.layouts)
            if KioskLaunch.screen == .layoutBuilder, editingLayout == nil { editingLayout = Self.builderPreviewLayout }
        }
        .onChange(of: store.layouts.revision) { _, _ in thumbnails.prepare(layouts: store.layouts) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.png]) { result in
            importOverlay(result)
        }
        .fileExporter(isPresented: $exportingTemplate, document: templateDocument, contentType: .png,
                      defaultFilename: "\(store.event.name) \(store.collageLayout.name) overlay") { _ in }
        .layoutBuilder($editingLayout) { saved in overlayMessage = store.use(saved, for: LayoutRole(for: saved)) }
        .alert("Couldn't use that Overlay", isPresented: Binding(get: { overlayImportError != nil },
                                                               set: { if !$0 { overlayImportError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(overlayImportError ?? "")
        }
    }

    // MARK: Layouts

    /// What `-screen layoutBuilder` opens: Hero and two with the new photo styling applied.
    private static var builderPreviewLayout: Layout {
        var layout = BuiltInLayouts.heroAndTwo.copy(named: "Jess's 30th")
        layout.slotStyle = SlotStyle(cornerRadius: 24, borderWidth: 14, shadow: true, tilt: 0)
        layout.slots[1].style = SlotStyle(cornerRadius: 24, borderWidth: 14, shadow: true, tilt: 3)
        layout.slots[2].style = SlotStyle(cornerRadius: 24, borderWidth: 14, shadow: true, tilt: -3)
        layout.background.colorHex = "#F2D9C4"
        return layout
    }

    private func layoutRow(_ role: LayoutRole) -> some View {
        let layout = store.layout(for: role)
        return HStack(spacing: 12) {
            LayoutRowThumbnail(layoutID: layout.id)
            VStack(alignment: .leading, spacing: 2) {
                Text(role.title).foregroundStyle(Color.primary)
                Text(layout.name).font(.subheadline).foregroundStyle(Color.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    private var layoutsFooter: String {
        var lines: [String] = []
        if !store.event.offeredPresets.contains(.collage) {
            lines.append("Collage isn't offered, but the Overlay is sized to its Layout.")
        }
        let hidden = [store.event.settingsVisibility.stripLayout ? nil : "Photo strip", store.event.settingsVisibility.singleLayout ? nil : "Single"].compactMap { $0 }
        if !hidden.isEmpty {
            lines.append("\(hidden.joined(separator: " and ")): the Layout appears here when guests are offered \(hidden.count == 1 ? "it" : "them") (Start screen).")
        }
        lines.append("Your own Layouts are kept on this device for every Event.")
        return lines.joined(separator: " ")
    }

    // MARK: Cycle the Layout

    /// On while at least one Layout is ticked. Turning it on ticks the Event's Collage Layout first.
    private var cycleLayouts: Binding<Bool> {
        Binding(get: { !store.event.layoutCycleIDs.isEmpty },
                set: { store.event.layoutCycleIDs = $0 ? [store.collageLayout.id] : [] })
    }

    /// Every Layout, the Event's Collage Layout first, for the cycle's checklist.
    private var cycleChoices: [Layout] {
        let current = store.collageLayout
        return [current] + store.layouts.all.filter { $0.id != current.id }
    }

    private var layoutCycleSection: some View {
        Section {
            Toggle("Cycle Layouts", isOn: cycleLayouts)
                .accessibilityIdentifier("layoutCycle")
            if !store.event.layoutCycleIDs.isEmpty {
                let ticked = LayoutCycleView.ticked(in: store)
                NavigationLink(value: OperatorRoute.layoutCycle) {
                    LabeledContent("Layouts in the cycle", value: "\(ticked)")
                }
                .accessibilityIdentifier("layoutCycleChoose")
                if ticked < 2 {
                    Text("Tick at least two Layouts to start cycling.").font(.subheadline).foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Cycle Layouts")
        } footer: {
            Text("Take turns with several Layouts, such as a strip, then a Polaroid, then a grid, instead of always using the Collage Layout.")
        }
    }

    // MARK: Guests change the Layout

    private var guestLayoutSection: some View {
        @Bindable var store = store
        return Section {
            Toggle("Guests can change the Layout on Review", isOn: $store.event.guestLayoutSwitch)
                .accessibilityIdentifier("guestLayoutSwitch")
            if store.event.guestLayoutSwitch {
                NavigationLink("Layouts guests can pick", value: OperatorRoute.guestLayouts)
                    .accessibilityIdentifier("guestLayoutChoose")
            }
        } header: {
            Text("Layout on Review")
        } footer: {
            Text("Only Layouts with the same number of Shots and the same orientation, so the Overlay still fits. A guest's pick lasts for their Session.")
        }
    }

    private var smartCropSection: some View {
        @Bindable var store = store
        return Section {
            Toggle("Smart crop", isOn: $store.event.smartCrop)
                .accessibilityIdentifier("smartCrop")
        } footer: {
            Text("Keeps people in frame when a photo is cropped to fit a slot.")
        }
    }

    private var stripColourSection: some View {
        @Bindable var store = store
        return Section {
            Toggle("One strip in black & white", isOn: $store.event.oneStripBlackAndWhite)
                .accessibilityIdentifier("oneStripBlackAndWhite")
        } header: {
            Text("Photo strip")
        } footer: {
            Text("Each Photo strip prints its left strip in colour and its right strip in black and white, whichever strip Layout it uses.")
        }
    }

    // MARK: Overlay

    private var overlaySection: some View {
        let event = store.event
        return Section {
            HStack(spacing: 12) {
                overlayThumbnail
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.overlayFileName ?? "No Overlay").font(.headline)
                    Text(overlayDetail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if event.overlayFileName != nil {
                    Button("Remove", role: .destructive) {
                        store.removeOverlay()
                        overlayMessage = nil
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("removeOverlay")
                }
                Button(event.overlayFileName == nil ? "Choose…" : "Replace…") { importing = true }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("replaceOverlay")
            }
            if let overlayMessage {
                Label(overlayMessage, systemImage: "info.circle").font(.subheadline).foregroundStyle(.secondary)
            }
            Button("Save Overlay template for this Layout…") {
                templateDocument = OverlayPNGDocument(data: OverlayTemplate.png(for: store.collageLayout, eventName: event.name))
                exportingTemplate = true
            }
            .accessibilityIdentifier("saveOverlayTemplate")
        } header: {
            Text("Overlay")
        } footer: {
            let size = store.collageLayout.canvasSize
            Text("A PNG exactly \(Int(size.width)) × \(Int(size.height)) px, with transparent slots where the Shots go.")
        }
    }

    private var overlayDetail: String {
        let canvas = store.collageLayout.canvasSize
        guard store.event.overlayFileName != nil else {
            return "\(Int(canvas.width)) × \(Int(canvas.height)) px, transparent slots match the Layout"
        }
        let size = store.overlayPixelSize ?? canvas
        return "\(Int(size.width)) × \(Int(size.height)) px"
    }

    private var overlayThumbnail: some View {
        let canvas = store.collageLayout.canvasSize
        let image = store.overlayImage()
        return ZStack {
            Color(red: 244 / 255, green: 239 / 255, blue: 230 / 255)
            if let image { Image(uiImage: image).resizable().scaledToFit() }
        }
        .frame(width: 72, height: 72 * canvas.height / canvas.width)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }

    private func importOverlay(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try store.importOverlay(pngData: try Data(contentsOf: url))
            overlayMessage = nil
        } catch {
            overlayImportError = error.localizedDescription
        }
    }
}

/// This Event → Layouts & Overlay → Cycle Layouts: the Layouts the Event's Collage Sessions take turns with.
struct LayoutCycleView: View {
    @Environment(EventStore.self) private var store
    @State private var thumbnails = LayoutThumbnails.shared

    static func ticked(in store: EventStore) -> Int {
        Set(store.event.layoutCycleIDs.filter { store.layouts.layout(id: $0) != nil }).count
    }

    /// Every Layout, the Event's Collage Layout first.
    private var choices: [Layout] {
        let current = store.collageLayout
        return [current] + store.layouts.all.filter { $0.id != current.id }
    }

    var body: some View {
        Form {
            Section {
                Text("Each photo Session uses the next Layout, shuffled. Layouts the other way up from your Overlay print without it.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("layoutCycleExplanation")
                let ticked = Self.ticked(in: store)
                Text(ticked < 2 ? "Tick at least two Layouts to start cycling." : "\(ticked) Layouts ticked.")
                    .font(.headline)
                    .accessibilityIdentifier("layoutCycleCount")
                ForEach(choices) { layout in cycleRow(layout) }
            }
        }
        .navigationTitle("Cycle Layouts")
        .task { thumbnails.prepare(layouts: store.layouts) }
    }

    private func cycleRow(_ layout: Layout) -> some View {
        let ticked = store.event.layoutCycleIDs.contains(layout.id)
        let carriesOverlay = CompositeRecipe.overlayFits(layout, eventCollageLayout: store.collageLayout)
        return Button {
            setCycle(layout.id, ticked: !ticked)
        } label: {
            HStack(spacing: 12) {
                LayoutRowThumbnail(layoutID: layout.id)
                VStack(alignment: .leading, spacing: 2) {
                    Text(layout.name).lineLimit(1)
                    Text("\(layout.shotCount) \(layout.shotCount == 1 ? "Shot" : "Shots"), \(layout.isPortrait ? "portrait" : "landscape")")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if !carriesOverlay {
                        Text("Other way up: prints without the Overlay")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer()
                Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(ticked ? SnapSpotBrand.flashCoral : Color.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(ticked ? .isSelected : [])
        .accessibilityIdentifier("cycleLayout.\(layout.id)")
    }

    /// Ticking adds the Layout to the cycle. The last tick stays: the toggle is what turns cycling off.
    private func setCycle(_ id: String, ticked: Bool) {
        var ids = store.event.layoutCycleIDs.filter { $0 != id }
        if ticked { ids.append(id) }
        guard !ids.isEmpty else { return }
        store.event.layoutCycleIDs = ids
    }
}

/// This Event → Layouts & Overlay → Layout on Review: which Layouts a guest can switch to.
struct GuestLayoutsView: View {
    @Environment(EventStore.self) private var store
    @State private var thumbnails = LayoutThumbnails.shared

    /// The photo Presets this Event offers, each with the Layout its Sessions start with.
    private var guestLayoutStarts: [(preset: SessionPreset, layout: Layout)] {
        let offered = [store.event.primarySession] + store.event.extraSessions
        var starts: [(preset: SessionPreset, layout: Layout)] = []
        if offered.contains(.strip) { starts.append((.strip, store.stripLayout)) }
        if offered.contains(.collage) { starts.append((.collage, store.collageLayout)) }
        if offered.contains(.single) { starts.append((.single, store.singleLayout)) }
        return starts
    }

    var body: some View {
        Form {
            Section {
                Text("Guests see up to 3: this Layout and the first two ticked below.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("guestLayoutExplanation")
                if guestLayoutStarts.isEmpty {
                    Text("This Event has no photo Sessions.").foregroundStyle(.secondary)
                }
                ForEach(guestLayoutStarts, id: \.preset) { start in
                    guestLayoutChecklist(for: start.layout, preset: start.preset)
                }
            }
        }
        .navigationTitle("Layout on Review")
        .task { thumbnails.prepare(layouts: store.layouts) }
    }

    /// The Layouts a guest could switch to from `current`; a tick offers one, untick hides it.
    @ViewBuilder
    private func guestLayoutChecklist(for current: Layout, preset: SessionPreset) -> some View {
        let others = GuestLayoutChoices.qualifying(current: current, all: store.layouts.all)
        Text("\(preset.displayName): \(current.name)")
            .font(.headline)
            .accessibilityIdentifier("guestLayoutCurrent.\(preset.rawValue)")
        if others.isEmpty {
            let shots = "\(current.shotCount) \(current.shotCount == 1 ? "Shot" : "Shots")"
            Text("No other Layout takes \(shots) in \(current.isPortrait ? "portrait" : "landscape"), so guests won't see a choice.")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("guestLayoutNone.\(preset.rawValue)")
        } else {
            ForEach(others) { layout in guestLayoutRow(layout) }
        }
    }

    private func guestLayoutRow(_ layout: Layout) -> some View {
        let ticked = !store.event.guestLayoutExcludedIDs.contains(layout.id)
        return Button {
            setGuestLayout(layout.id, offered: !ticked)
        } label: {
            HStack(spacing: 12) {
                LayoutRowThumbnail(layoutID: layout.id)
                Text(layout.name).lineLimit(1)
                Spacer()
                Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(ticked ? SnapSpotBrand.flashCoral : Color.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(ticked ? .isSelected : [])
        .accessibilityIdentifier("guestLayout.\(layout.id)")
    }

    /// Unticking writes the id to `guestLayoutExcludedIDs`, so Layouts added later are offered.
    private func setGuestLayout(_ id: String, offered: Bool) {
        var excluded = store.event.guestLayoutExcludedIDs.filter { $0 != id }
        if !offered { excluded.append(id) }
        store.event.guestLayoutExcludedIDs = excluded
    }
}

/// A Layout's small sample picture in a row.
struct LayoutRowThumbnail: View {
    let layoutID: String
    @State private var thumbnails = LayoutThumbnails.shared

    var body: some View {
        ZStack {
            Color(white: 0.12)
            if let image = thumbnails.images[layoutID] {
                Image(uiImage: image).resizable().scaledToFit().padding(3)
            } else {
                ProgressView()
            }
        }
        .frame(width: 84, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// A PNG handed to `.fileExporter` (the Overlay template).
struct OverlayPNGDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.png] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
