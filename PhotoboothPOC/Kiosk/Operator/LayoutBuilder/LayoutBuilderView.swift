import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Operator Mode's Layout builder: a scaled 4×6 canvas with the live preview (sample party Shots),
/// a tool strip above it and an inspector beside it. Saves into the shared `LayoutStore`.
/// On a short or narrow screen (an iPhone in landscape) the same pieces are rearranged: a slim tool
/// rail, the canvas, and the inspector as a trailing panel the Operator shows and hides. On a narrow,
/// tall screen (an iPhone in portrait) the canvas sits above the inspector.
/// Design with AI (first in the tools) opens `DesignWithAIView`; it is off, with the reason beside
/// it, without an API key or a network connection. The builder only opens from Operator Mode's
/// Event setup, so the assistant is never on the guest path.
struct LayoutBuilderView: View {
    let layouts: LayoutStore
    let eventName: String
    let onSave: (Layout) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(KioskRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var editor: LayoutEditor
    @State private var preview: UIImage?
    @State private var previewTask: Task<Void, Never>?
    @State private var shots = LayoutThumbnails.sampleShots(width: 700)

    private enum PickTarget { case background, sticker }
    @State private var pickTarget = PickTarget.sticker
    @State private var pickingPhoto = false
    @State private var pickingFile = false
    @State private var photoItem: PhotosPickerItem?
    @State private var confirmingDiscard = false
    @State private var message: String?
    @State private var showingInspector = true
    @FocusState private var nameFocused: Bool
    /// Design with AI's conversation, kept while the builder is open so the Operator can return to it.
    @State private var designChat: DesignChat?
    @State private var showingDesignChat = false
    @State private var assistantKeySaved = AssistantServices.key.isSaved
    /// Holds the images imported while the builder is open (here or in Design with AI), so a save from
    /// Design with AI never deletes them. Begun once on appear, not in `init` (SwiftUI re-runs it), and
    /// ended when the builder goes away, which cleans up whatever wasn't saved. Not ended on disappear:
    /// Design with AI's full-screen cover can make the builder disappear while it is still open.
    @State private var imageSession: LayoutStore.EditingSession?
    private var connectivity: AssistantConnectivity { AssistantServices.connectivity }

    init(layout: Layout, layouts: LayoutStore, eventName: String, onSave: @escaping (Layout) -> Void) {
        self.layouts = layouts
        self.eventName = eventName
        self.onSave = onSave
        _editor = State(initialValue: LayoutEditor(layout: layout))
    }

    var body: some View {
        let shell = Self.shell(horizontal: horizontalSizeClass, vertical: verticalSizeClass)
        let compact = shell != .regular
        NavigationStack {
            Group {
                switch shell {
                case .regular: regularShell
                case .compact: compactShell
                case .portrait: portraitShell
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if editor.hasChanges || designChat?.hasUnsavedLayout == true { confirmingDiscard = true } else { dismiss() }
                    }
                    .accessibilityIdentifier("builderCancel")
                }
                ToolbarItem(placement: .principal) {
                    TextField("Layout name", text: Binding(
                        get: { editor.layout.name },
                        set: { value in editor.mutate("name") { $0.name = value } }))
                    .multilineTextAlignment(.center)
                    .font(.headline)
                    .frame(width: compact ? 220 : 320)
                    .focused($nameFocused)
                    .accessibilityIdentifier("layoutName")
                }
                if shell == .compact {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            withAnimation(.snappy) { showingInspector.toggle() }
                        } label: {
                            Label(showingInspector ? "Hide inspector" : "Show inspector", systemImage: "sidebar.trailing")
                        }
                        .accessibilityIdentifier("builderInspectorToggle")
                    }
                }
                ToolbarItemGroup(placement: .confirmationAction) {
                    Button { editor.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                        .disabled(!editor.canUndo)
                        .accessibilityIdentifier("builderUndo")
                    Button("Save", action: save)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("builderSave")
                }
            }
        }
        .tint(SnapSpotBrand.flashCoral)
        .interactiveDismissDisabled()
        .onChange(of: editor.layout) { _, _ in schedulePreview() }
        .task { schedulePreview() }
        .photosPicker(isPresented: $pickingPhoto, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) { importImage(data) }
                photoItem = nil
            }
        }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.image]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                importImage(try Data(contentsOf: url))
            } catch {
                message = error.localizedDescription
            }
        }
        .confirmationDialog("Discard your changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { dismiss() }
        } message: {
            if designChat?.hasUnsavedLayout == true {
                Text("The Layout from Design with AI isn't saved either.")
            }
        }
        .fullScreenCover(isPresented: $showingDesignChat) {
            if let designChat {
                DesignWithAIView(chat: designChat, layouts: layouts, eventName: eventName) { generated in
                    editor.selection = nil
                    editor.mutate { $0 = generated }
                }
            }
        }
        .onAppear {
            assistantKeySaved = AssistantServices.key.isSaved
            if imageSession == nil { imageSession = layouts.beginEditing() }
        }
        .onChange(of: showingDesignChat) { _, showing in
            // Closing the chat however it closes stops a request in flight: it costs money.
            if !showing { designChat?.stop() }
        }
        .onChange(of: connectivity.isOnline) { _, online in designChat?.isOnline = online }
        .alert("Couldn't do that", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
        .operatorIdleHold(pickingPhoto)
        .operatorIdleHold(pickingFile)
        .operatorIdleHold(confirmingDiscard)
        .operatorIdleHold(message != nil)
        .operatorIdleHold(nameFocused)
        .accessibilityIdentifier("screen.LayoutBuilder")
    }

    enum Shell { case regular, compact, portrait }

    /// The compact shell suits a short screen: an iPhone in landscape is compact in height (and, below
    /// the Pro Max, compact in width too). A narrow but tall screen (an iPhone in portrait) stacks the
    /// canvas above the inspector, since side by side would leave the canvas no width.
    static func shell(horizontal: UserInterfaceSizeClass?, vertical: UserInterfaceSizeClass?) -> Shell {
        if vertical == .compact { return .compact }
        return horizontal == .compact ? .portrait : .regular
    }

    // MARK: Shells

    /// Tool strip above the canvas, inspector always beside it.
    private var regularShell: some View {
        HStack(spacing: 0) {
            VStack(spacing: 12) {
                toolStrip
                canvas
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
            }
            .padding(.top, 8)
            .frame(maxWidth: .infinity)
            Divider()
            inspector
                .frame(width: 340)
        }
    }

    /// Height is scarce, so the canvas gets all of it: tools in a rail on the leading side, the inspector
    /// in a trailing panel the Operator can hide for a bigger canvas. The keyboard doesn't shrink the canvas.
    private var compactShell: some View {
        HStack(spacing: 0) {
            toolRail
                .ignoresSafeArea(.keyboard)
            canvas
                .padding(12)
                .frame(maxWidth: .infinity)
                .ignoresSafeArea(.keyboard)
            if showingInspector {
                Divider()
                inspector
                    .frame(width: 300)
                    .transition(.move(edge: .trailing))
            }
        }
    }

    /// Width is scarce, so the canvas spans it: tool strip on top, canvas, then the inspector below in
    /// the lower part of the screen. The keyboard doesn't shrink the canvas.
    private var portraitShell: some View {
        GeometryReader { proxy in
            VStack(spacing: 8) {
                toolStrip
                canvas
                    .padding(.horizontal, 12)
                    .frame(maxHeight: .infinity)
                    .ignoresSafeArea(.keyboard)
                Divider()
                inspector
                    .frame(height: proxy.size.height * 0.45)
            }
            .padding(.top, 8)
        }
    }

    private var canvas: some View {
        LayoutCanvasView(editor: editor, preview: preview) { router.noteActivity() }
    }

    private var inspector: some View {
        LayoutInspector(editor: editor) { source in
            pickTarget = .background
            choose(source)
        }
    }

    // MARK: Tools

    private var toolStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                designWithAIButton
                if let reason = assistantUnavailableReason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(width: 170, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("designWithAI.reason")
                }
                tools
            }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .padding(.horizontal, 20)
        }
    }

    private var toolRail: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 2) {
                designWithAIButton
                tools
            }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .padding(.vertical, 8)
                .padding(.leading, 4)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: Design with AI

    /// Why Design with AI is off, in a few words for the tool strip; nil when it can be used.
    private var assistantUnavailableReason: String? {
        if !assistantKeySaved { return "Needs an API key: add one in AI assistant" }
        if !connectivity.isOnline { return "No internet connection" }
        return nil
    }

    /// Opens the chat. Off without a key or a connection, with the reason beside it (or as the hint
    /// in the icon-only rail).
    private var designWithAIButton: some View {
        Button(action: openDesignChat) { Label("Design with AI", systemImage: "sparkles") }
            .disabled(assistantUnavailableReason != nil)
            .accessibilityHint(assistantUnavailableReason ?? "Chat with the assistant to design a Layout")
            .accessibilityIdentifier("designWithAI")
    }

    private func openDesignChat() {
        router.noteActivity()
        assistantKeySaved = AssistantServices.key.isSaved
        if designChat == nil {
            do {
                let chat = DesignChat(designer: try LayoutDesigner.bundled(provider: AssistantServices.provider),
                                      hasKey: assistantKeySaved, isOnline: connectivity.isOnline)
                chat.onActivity = { [router] in router.noteActivity() }
                designChat = chat
            } catch {
                message = "Design with AI couldn't start: its instructions are missing from the app."
                return
            }
        }
        designChat?.hasKey = assistantKeySaved
        designChat?.isOnline = connectivity.isOnline
        showingDesignChat = true
    }

    /// The add and whole-Layout tools, laid out by the strip or the rail.
    @ViewBuilder
    private var tools: some View {
        Button { editor.addSlot() } label: { Label("Add photo", systemImage: "photo.badge.plus") }
            .disabled(!editor.canAddSlot)
            .accessibilityIdentifier("addSlot")
        Button { editor.addText() } label: { Label("Add text", systemImage: "textformat") }
            .accessibilityIdentifier("addText")
        Menu {
            Button { pickTarget = .sticker; choose(.photos) } label: { Label("From Photos…", systemImage: "photo") }
            Button { pickTarget = .sticker; choose(.files) } label: { Label("From Files…", systemImage: "folder") }
        } label: {
            Label("Add sticker", systemImage: "seal")
        }
        .accessibilityIdentifier("addSticker")
        Button { editor.selection = nil; showingInspector = true } label: { Label("Background", systemImage: "rectangle.fill.on.rectangle.angled.fill") }
            .accessibilityIdentifier("backgroundTool")
        Button { editor.setPortrait(!editor.layout.isPortrait) } label: {
            Label(editor.layout.isPortrait ? "Portrait" : "Landscape",
                  systemImage: editor.layout.isPortrait ? "rectangle.portrait" : "rectangle")
        }
        .accessibilityIdentifier("orientation")
        Menu {
            ForEach(layouts.all) { template in
                Button(template.name) { editor.applyTemplate(template) }
            }
        } label: {
            Label("Start from…", systemImage: "square.on.square.dashed")
        }
        .accessibilityIdentifier("startFrom")
    }

    // MARK: Preview

    /// Re-renders the preview off the main actor; only the newest request is shown.
    private func schedulePreview() {
        previewTask?.cancel()
        let layout = editor.layout
        let images = layouts.images
        let sample = UncheckedBox(shots)
        let caption = FooterCaption(eventName: eventName.isEmpty ? "Your party" : eventName)
        previewTask = Task {
            let rendered = await Task.detached(priority: .userInitiated) {
                UncheckedBox(CompositeRenderer().render(shots: sample.value, layout: layout, overlay: nil,
                                                        caption: caption, images: images, scale: 0.6))
            }.value
            if !Task.isCancelled { preview = rendered.value }
        }
    }

    // MARK: Images

    private func choose(_ source: LayoutImageSource) {
        switch source {
        case .photos: pickingPhoto = true
        case .files: pickingFile = true
        }
    }

    private func importImage(_ data: Data) {
        do {
            switch pickTarget {
            case .background:
                let name = try layouts.importImage(data: data, kind: .background)
                editor.mutate { $0.background.imageFileName = name }
            case .sticker:
                let name = try layouts.importImage(data: data, kind: .sticker)
                editor.addSticker(imageFileName: name, imageSize: layouts.imageSize(named: name) ?? CGSize(width: 1, height: 1))
            }
        } catch {
            message = error.localizedDescription
        }
    }

    // MARK: Save

    private func save() {
        var layout = editor.layout
        layout.name = layout.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if layout.name.isEmpty { layout.name = "Untitled Layout" }
        do {
            try layouts.save(layout)
            onSave(layout)
            dismiss()
        } catch {
            message = "The Layout couldn't be saved: \(error.localizedDescription)"
        }
    }
}
