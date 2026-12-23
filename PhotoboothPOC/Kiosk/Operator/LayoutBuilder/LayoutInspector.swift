import SwiftUI

enum LayoutImageSource { case photos, files }

/// The builder's right-hand panel: controls for the selected element, or for the whole Layout
/// (background and default photo style) when nothing is selected.
struct LayoutInspector: View {
    let editor: LayoutEditor
    var chooseBackground: (LayoutImageSource) -> Void

    @FocusState private var textFocused: Bool

    var body: some View {
        Form {
            switch editor.selection {
            case .slot(let id): slotSection(id)
            case .text(let id): textSection(id)
            case .sticker(let id): stickerSection(id)
            case nil: layoutSection
            }
        }
        .formStyle(.grouped)
        .operatorIdleHold(textFocused)
        .accessibilityIdentifier("builderInspector")
    }

    // MARK: Layout-wide

    private var layoutSection: some View {
        Group {
            Section {
                ColorPicker("Colour", selection: colorBinding(key: "background", get: { editor.layout.background.colorHex }) { hex, layout in
                    layout.background.colorHex = hex
                })
                if editor.layout.background.imageFileName == nil {
                    Menu {
                        Button { chooseBackground(.photos) } label: { Label("From Photos…", systemImage: "photo") }
                        Button { chooseBackground(.files) } label: { Label("From Files…", systemImage: "folder") }
                    } label: {
                        Label("Choose image…", systemImage: "photo.badge.plus")
                    }
                    .accessibilityIdentifier("chooseBackgroundImage")
                } else {
                    Button(role: .destructive) {
                        editor.mutate { $0.background.imageFileName = nil }
                    } label: {
                        Label("Remove image", systemImage: "xmark.circle")
                    }
                }
            } header: {
                Text("Background")
            } footer: {
                Text("An image is scaled to fill the print.")
            }

            Section {
                styleControls(styleBinding)
            } header: {
                Text("Photo style (all photos)")
            } footer: {
                Text("Tap a photo to give it its own style. Tap a photo, caption or sticker to edit it; drag to move, drag the corner dots to resize.")
            }
        }
    }

    // MARK: Photo slot

    private func slotSection(_ id: UUID) -> some View {
        let slot = editor.layout.slots.first { $0.id == id }
        return Group {
            Section {
                header("Photo", detail: slot.map { "Shows Shot \($0.shot + 1)" } ?? "")
                Toggle("Own style for this photo", isOn: Binding(
                    get: { slot?.style != nil },
                    set: { custom in
                        editor.mutate {
                            guard let i = $0.slots.firstIndex(where: { $0.id == id }) else { return }
                            $0.slots[i].style = custom ? $0.slotStyle : nil
                        }
                    }))
                .accessibilityIdentifier("slotOwnStyle")
            }
            if slot?.style != nil {
                Section("Style") { styleControls(styleBinding) }
            }
            deleteSection
        }
    }

    // MARK: Text

    private func textSection(_ id: UUID) -> some View {
        let text = editor.layout.texts.first { $0.id == id }
        return Group {
            Section {
                header("Caption", detail: "Drag the corner dots to size the box")
                Picker("Shows", selection: Binding(
                    get: { text?.text == nil },
                    set: { eventName in
                        editor.mutate { layout in
                            guard let i = layout.texts.firstIndex(where: { $0.id == id }) else { return }
                            layout.texts[i].text = eventName ? nil : (layout.texts[i].text ?? "Your text")
                        }
                    })) {
                    Text("Event name").tag(true)
                    Text("Custom text").tag(false)
                }
                .pickerStyle(.segmented)
                if let custom = text?.text {
                    TextField("Text", text: Binding(
                        get: { custom },
                        set: { value in editor.mutate("text") { layout in
                            if let i = layout.texts.firstIndex(where: { $0.id == id }) { layout.texts[i].text = String(value.prefix(60)) }
                        } }))
                    .focused($textFocused)
                    .accessibilityIdentifier("customText")
                }
                Toggle("Show date", isOn: textBinding(id, \.showDate))
                Picker("Font", selection: textBinding(id, \.font)) {
                    ForEach(LayoutFont.allCases) { font in
                        Text(font.displayName).font(Font(font.uiFont(size: 17))).tag(font)
                    }
                }
                VStack(alignment: .leading) {
                    LabeledContent("Size", value: "\(Int(text?.size ?? 0))")
                    Slider(value: textBinding(id, \.size), in: 24...200)
                }
                ColorPicker("Colour", selection: colorBinding(key: "textColour", get: { text?.colorHex ?? "#000000" }) { hex, layout in
                    if let i = layout.texts.firstIndex(where: { $0.id == id }) { layout.texts[i].colorHex = hex }
                })
            }
            deleteSection
        }
    }

    // MARK: Sticker

    private func stickerSection(_ id: UUID) -> some View {
        let sticker = editor.layout.stickers.first { $0.id == id }
        return Group {
            Section {
                header("Sticker", detail: "Drag the corner dots to resize, the round handle to rotate")
                VStack(alignment: .leading) {
                    LabeledContent("Rotation", value: "\(Int(sticker?.rotation ?? 0))°")
                    Slider(value: Binding(
                        get: { sticker?.rotation ?? 0 },
                        set: { value in editor.mutate("rotation") { layout in
                            if let i = layout.stickers.firstIndex(where: { $0.id == id }) { layout.stickers[i].rotation = value.rounded() }
                        } }), in: -180...180)
                }
                Button("Reset rotation") {
                    editor.mutate { layout in
                        if let i = layout.stickers.firstIndex(where: { $0.id == id }) { layout.stickers[i].rotation = 0 }
                    }
                }
            }
            deleteSection
        }
    }

    // MARK: Pieces

    private func header(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
        }
    }

    private var deleteSection: some View {
        Section {
            Button(role: .destructive) {
                editor.removeSelection()
            } label: {
                Label("Delete", systemImage: "trash").frame(maxWidth: .infinity)
            }
            .disabled(!editor.canRemoveSelection)
            .accessibilityIdentifier("deleteElement")
        } footer: {
            if !editor.canRemoveSelection { Text("A Layout needs at least one photo.") }
        }
    }

    @ViewBuilder
    private func styleControls(_ style: Binding<SlotStyle>) -> some View {
        styleSlider("Corner radius", style, \.cornerRadius, 0...SlotStyle.maxCornerRadius, unit: "px")
        styleSlider("White border", style, \.borderWidth, 0...SlotStyle.maxBorderWidth, unit: "px")
        styleSlider("Bottom border", style, \.bottomBorder, 0...200, unit: "px")
        Toggle("Drop shadow", isOn: Binding(get: { style.wrappedValue.shadow }, set: { value in
            var s = style.wrappedValue
            s.shadow = value
            style.wrappedValue = s
        }))
        styleSlider("Tilt", style, \.tilt, -SlotStyle.maxTilt...SlotStyle.maxTilt, unit: "°")
    }

    private func styleSlider(_ title: String, _ style: Binding<SlotStyle>, _ keyPath: WritableKeyPath<SlotStyle, Double>,
                             _ range: ClosedRange<Double>, unit: String) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(title, value: "\(Int(style.wrappedValue[keyPath: keyPath].rounded())) \(unit)")
            Slider(value: Binding(get: { style.wrappedValue[keyPath: keyPath] }, set: { value in
                var s = style.wrappedValue
                s[keyPath: keyPath] = value.rounded()
                style.wrappedValue = s
            }), in: range)
        }
    }

    /// The style being edited: the selected photo's own, else the Layout's default.
    private var styleBinding: Binding<SlotStyle> {
        Binding(
            get: {
                if case .slot(let id) = editor.selection, let style = editor.layout.slots.first(where: { $0.id == id })?.style { return style }
                return editor.layout.slotStyle
            },
            set: { style in
                editor.mutate("style") { layout in
                    if case .slot(let id) = editor.selection, let i = layout.slots.firstIndex(where: { $0.id == id }), layout.slots[i].style != nil {
                        layout.slots[i].style = style
                    } else {
                        layout.slotStyle = style
                    }
                }
            })
    }

    private func textBinding<Value>(_ id: UUID, _ keyPath: WritableKeyPath<LayoutText, Value>) -> Binding<Value> {
        Binding(
            get: { editor.layout.texts.first { $0.id == id }![keyPath: keyPath] },
            set: { value in
                editor.mutate("text.\(keyPath.hashValue)") { layout in
                    if let i = layout.texts.firstIndex(where: { $0.id == id }) { layout.texts[i][keyPath: keyPath] = value }
                }
            })
    }

    private func colorBinding(key: String, get hex: @escaping () -> String, set: @escaping (String, inout Layout) -> Void) -> Binding<Color> {
        Binding(
            get: { Color(uiColor: LayoutColor.ui(hex())) },
            set: { color in
                let value = LayoutColor.hex(UIColor(color))
                editor.mutate(key) { set(value, &$0) }
            })
    }
}

extension SlotStyle {
    /// `bottomBorderWidth` as a plain number for a slider: it follows `borderWidth` until set.
    var bottomBorder: Double {
        get { bottomBorderWidth ?? borderWidth }
        set { bottomBorderWidth = newValue == borderWidth ? nil : newValue }
    }
}
