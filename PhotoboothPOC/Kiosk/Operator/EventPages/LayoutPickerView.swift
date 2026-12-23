import SwiftUI

/// This Event → Layouts & Overlay → one Preset's Layout: its Look tabs over a grid of Layouts.
struct LayoutPickerView: View {
    @Environment(EventStore.self) private var store
    let role: LayoutRole
    @State private var overlayMessage: String?

    @State private var thumbnails = LayoutThumbnails.shared
    @State private var editingLayout: Layout?
    @State private var layoutToDelete: Layout?
    /// The tab the Operator picked. Nil follows the selected Layout's tab.
    @State private var chosenTab: String?

    private var layouts: [Layout] { store.layouts.all.filter(role.includes) }

    var body: some View {
        let tabs = LayoutPickerTabs.tabs(for: layouts)
        let tabID = tabs.contains { $0.id == chosenTab } ? chosenTab
            : LayoutPickerTabs.initialTabID(in: tabs, selectedLayoutID: store.layout(for: role).id, lookID: store.event.themeID.rawValue)
        Form {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    if tabs.count > 1 {
                        LayoutTabBar(tabs: tabs, selection: Binding(get: { tabID }, set: { chosenTab = $0 }), role: role.rawValue)
                    }
                    layoutGrid(tabs.first { $0.id == tabID }?.layouts ?? [], selectedID: store.layout(for: role).id)
                }
                .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            } footer: {
                Text(role.explanation)
            }
            if role == .collage, let overlayMessage {
                Section { Label(overlayMessage, systemImage: "info.circle").font(.subheadline).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(role.title)
        .task { thumbnails.prepare(layouts: store.layouts) }
        .onChange(of: store.layouts.revision) { _, _ in thumbnails.prepare(layouts: store.layouts) }
        .layoutBuilder($editingLayout) { saved in choose(saved, for: LayoutRole(for: saved)) }
        .confirmationDialog("Delete this Layout?", isPresented: Binding(get: { layoutToDelete != nil },
                                                                       set: { if !$0 { layoutToDelete = nil } }),
                            titleVisibility: .visible, presenting: layoutToDelete) { layout in
            Button("Delete \(layout.name)", role: .destructive) {
                store.layouts.delete(id: layout.id)
                layoutToDelete = nil
            }
        } message: { _ in
            Text("Events using it fall back to a built-in Layout. Composites already made keep their look.")
        }
    }

    /// The tab follows the new selection again (the builder picks from outside the grid).
    private func choose(_ layout: Layout, for role: LayoutRole) {
        chosenTab = nil
        let message = store.use(layout, for: role)
        if role == .collage { overlayMessage = message }
    }

    private func layoutGrid(_ layouts: [Layout], selectedID: String) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12, alignment: .top)], spacing: 12) {
            ForEach(layouts) { layout in
                let selected = layout.id == selectedID
                Button {
                    choose(layout, for: role)
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        ZStack {
                            Color(white: 0.12)
                            if let image = thumbnails.images[layout.id] {
                                Image(uiImage: image).resizable().scaledToFit().padding(6)
                            } else {
                                ProgressView()
                            }
                        }
                        .frame(height: 150)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        HStack {
                            Text(layout.name).font(.headline).lineLimit(1)
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(SnapSpotBrand.flashCoral)
                                    .accessibilityLabel("Selected")
                            }
                        }
                        Text("\(layout.shotCount) \(layout.shotCount == 1 ? "Shot" : "Shots"), \(layout.isPortrait ? "portrait" : "landscape")")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemGroupedBackground)))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? SnapSpotBrand.electricViolet : .clear, lineWidth: 3))
                    .contentShape(RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("layout.\(layout.id)")
                .overlay(alignment: .topTrailing) { layoutMenu(for: layout) }
            }
        }
    }

    private func layoutMenu(for layout: Layout) -> some View {
        Menu {
            if layout.isBuiltIn {
                Button { editingLayout = layout.copy(named: "\(layout.name) copy") } label: {
                    Label("Duplicate and edit…", systemImage: "square.on.square")
                }
            } else {
                Button { editingLayout = layout } label: { Label("Edit…", systemImage: "slider.horizontal.3") }
                Button { _ = try? store.layouts.duplicate(layout) } label: { Label("Duplicate", systemImage: "square.on.square") }
                Button(role: .destructive) { layoutToDelete = layout } label: { Label("Delete…", systemImage: "trash") }
            }
        } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(.title2)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .black.opacity(0.55))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .padding(10)
        .accessibilityLabel("\(layout.name) options")
    }
}

extension View {
    /// Opens the Layout builder on `layout`; `saved` gets the Layout it saves.
    func layoutBuilder(_ layout: Binding<Layout?>, saved: @escaping (Layout) -> Void) -> some View {
        modifier(LayoutBuilderPresentation(layout: layout, saved: saved))
    }
}

private struct LayoutBuilderPresentation: ViewModifier {
    @Environment(EventStore.self) private var store
    @Binding var layout: Layout?
    let saved: (Layout) -> Void

    func body(content: Content) -> some View {
        content
            .operatorIdleHold(layout != nil)
            .fullScreenCover(item: $layout) { layout in
                LayoutBuilderView(layout: layout, layouts: store.layouts, eventName: store.event.name, onSave: saved)
            }
    }
}

/// The tab bar over a Layout picker. It scrolls sideways, so the nine tabs of a long Look list fit an iPhone.
struct LayoutTabBar: View {
    let tabs: [LayoutPickerTab]
    @Binding var selection: String?
    let role: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(tabs) { tab in
                        let selected = tab.id == selection
                        Button { selection = tab.id } label: {
                            Text(tab.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 44)
                                .foregroundStyle(selected ? Color.black : Color.primary)
                                .background(Capsule().fill(selected ? SnapSpotBrand.flashCoral : Color(.tertiarySystemFill)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .id(tab.id)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("layoutTab.\(role).\(tab.id)")
                    }
                }
                .padding(.horizontal, 2)
            }
            // Once it has a width, and again when that changes (Operator Mode turns a phone upright).
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in proxy.scrollTo(selection, anchor: .center) }
            .onChange(of: selection) { _, id in withAnimation { proxy.scrollTo(id, anchor: .center) } }
        }
    }
}
