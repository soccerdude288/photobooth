import SwiftUI

/// Design with AI, opened from the Layout builder (Operator Mode only): the chat with the assistant
/// beside a live preview of the Layout it made (sample Shots, the Event's name as caption). Nothing is
/// saved until the Operator taps Save to Mine; Open in builder hands the Layout to the editor.
/// iPad: chat and preview side by side. iPhone: chat above the preview.
struct DesignWithAIView: View {
    @Bindable var chat: DesignChat
    let layouts: LayoutStore
    let eventName: String
    let onOpenInBuilder: (Layout) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// The Event whose Overlay `create_overlay` makes.
    @Environment(EventStore.self) private var eventStore

    @State private var preview: UIImage?
    @State private var previewTask: Task<Void, Never>?
    @State private var shots = LayoutThumbnails.sampleShots(width: 700)
    @State private var message: String?
    /// The pending image, decoded once.
    @State private var artPreview: UIImage?
    /// The pending Overlay over sample Shots on the Event's Collage Layout.
    @State private var overlayPreview: UIImage?
    @State private var overlayPreviewTask: Task<Void, Never>?
    @State private var confirmingOverlay = false
    @FocusState private var inputFocused: Bool

    var body: some View {
        NavigationStack {
            Group {
                if horizontalSizeClass == .compact {
                    GeometryReader { proxy in
                        VStack(spacing: 0) {
                            chatColumn
                            Divider()
                            previewPanel
                                .frame(height: chat.layout == nil && chat.problems.isEmpty && chat.pendingImage == nil
                                    && chat.pendingOverlay == nil ? 130 : proxy.size.height * 0.48)
                        }
                    }
                } else {
                    HStack(spacing: 0) {
                        chatColumn
                            .frame(width: 440)
                        Divider()
                        previewPanel
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Design with AI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        chat.stop()
                        dismiss()
                    }
                    .accessibilityIdentifier("designAI.close")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Label("\(chat.turnCount) \(chat.turnCount == 1 ? "turn" : "turns")", systemImage: "gauge.with.dots.needle.33percent")
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Turns used")
                        .accessibilityValue("\(chat.turnCount)")
                        .accessibilityIdentifier("designAI.turns")
                }
            }
        }
        .tint(SnapSpotBrand.flashCoral)
        .interactiveDismissDisabled()
        .onChange(of: chat.layout) { _, _ in schedulePreview() }
        .onChange(of: chat.pendingImage?.id) { _, _ in artPreview = chat.pendingImage.flatMap { UIImage(data: $0.data) } }
        .onChange(of: chat.pendingOverlay?.id) { _, _ in scheduleOverlayPreview() }
        .onChange(of: eventStore.collageLayout) { _, _ in updateOverlayTarget() }
        .task {
            updateOverlayTarget()
            schedulePreview()
            artPreview = chat.pendingImage.flatMap { UIImage(data: $0.data) }
            scheduleOverlayPreview()
        }
        .alert("Couldn't save", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
        .confirmationDialog("Replace the Overlay for \(eventDisplayName)?", isPresented: $confirmingOverlay, titleVisibility: .visible) {
            Button("Replace \(currentOverlayName)", role: .destructive, action: applyOverlay)
                .accessibilityIdentifier("designAI.overlay.replace")
            Button("Keep the current one", role: .cancel) {}
        } message: {
            Text("The current Overlay, \(currentOverlayDescription), is deleted and not kept. The new one prints on every Collage.")
        }
        .accessibilityIdentifier("screen.DesignWithAI")
    }

    // MARK: Chat

    private var chatColumn: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(chat.lines) { line in bubble(line) }
                        if chat.isGenerating, !chat.streamingText.isEmpty {
                            bubble(DesignChat.Line(role: .assistant, text: chat.streamingText))
                                .accessibilityIdentifier("designAI.streaming")
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(16)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: chat.lines.count) { _, _ in withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: chat.streamingText) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            if chat.isGenerating {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Generating…")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("designAI.generating")
                    Spacer()
                    Button("Stop", role: .destructive) { chat.stop() }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("designAI.stop")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            if let reason = chat.availability.reason {
                Label(reason, systemImage: chat.availability == .noKey ? "key.slash" : "wifi.slash")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("designAI.unavailable")
            }
            composer
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Describe the Event or a change…", text: $chat.draft, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .focused($inputFocused)
                .disabled(chat.availability != .ready)
                .accessibilityIdentifier("designAI.input")
            Button {
                // The keyboard goes, so a phone shows the preview when the reply lands.
                inputFocused = false
                chat.send()
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title)
            }
            .disabled(!chat.canSend)
            .accessibilityLabel("Send")
            .accessibilityIdentifier("designAI.send")
        }
        .padding(12)
        .background(.bar)
    }

    @ViewBuilder
    private func bubble(_ line: DesignChat.Line) -> some View {
        switch line.role {
        case .operatorText:
            Text(line.text)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 16).fill(SnapSpotBrand.electricViolet.opacity(0.24)))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 40)
                .accessibilityIdentifier("designAI.operatorLine")
        case .assistant:
            Text(line.text)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color(.secondarySystemGroupedBackground)))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 40)
                .accessibilityIdentifier("designAI.assistantLine")
        case .notice:
            Text(line.text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("designAI.notice")
        }
    }

    // MARK: Preview

    /// The preview scrolls; Save to Mine and Open in builder stay pinned below it, or Use this,
    /// Regenerate and Discard while a generated image waits.
    private var previewPanel: some View {
        VStack(spacing: 0) {
            previewDetails
            if chat.pendingOverlay != nil {
                Divider()
                overlayActions
                    .padding(12)
                    .frame(maxWidth: .infinity)
            } else if chat.pendingImage != nil {
                Divider()
                artActions
                    .padding(12)
                    .frame(maxWidth: .infinity)
            } else if let layout = chat.layout {
                Divider()
                actions(layout)
                    .padding(12)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var previewDetails: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let overlay = chat.pendingOverlay {
                    overlayCard(overlay)
                }
                if let image = chat.pendingImage {
                    artCard(image)
                }
                if let layout = chat.layout {
                    previewImage(layout)
                    TextField("Layout name", text: Binding(get: { layout.name }, set: { chat.rename($0) }))
                        .font(.headline)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("designAI.name")
                    Text("\(layout.shotCount) \(layout.shotCount == 1 ? "Shot" : "Shots"), \(layout.isPortrait ? "portrait" : "landscape")")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if !chat.warnings.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(chat.warnings, id: \.self) { warning in
                                Label(warning.message, systemImage: "exclamationmark.triangle")
                                    .font(.subheadline)
                                    .foregroundStyle(.orange)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("designAI.warnings")
                    }
                } else if chat.problems.isEmpty, chat.pendingImage == nil, chat.pendingOverlay == nil {
                    placeholder
                }
                if chat.imageCount > 0 {
                    Label("\(chat.imageCount) of \(chat.imageLimit) images used", systemImage: "photo.stack")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("designAI.imageCount")
                }
                if !chat.problems.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("The last attempt had problems:").font(.subheadline.weight(.semibold))
                        ForEach(chat.problems, id: \.self) { problem in
                            Label(problem, systemImage: "xmark.octagon").font(.subheadline)
                        }
                    }
                    .foregroundStyle(.red)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("designAI.problems")
                }
            }
            .padding(16)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("designAI.previewPanel")
    }

    private func previewImage(_ layout: Layout) -> some View {
        let size = layout.canvasSize
        return ZStack {
            Color(white: 0.12)
            if let preview {
                Image(uiImage: preview).resizable().scaledToFit().padding(8)
            } else {
                ProgressView()
            }
        }
        .aspectRatio(size.width / size.height, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview")
        .accessibilityValue(layout.name)
        .accessibilityIdentifier("designAI.preview")
    }

    private func actions(_ layout: Layout) -> some View {
        HStack(spacing: 12) {
            Button {
                save(layout)
            } label: {
                Label(chat.isSaved ? "Saved to Mine" : "Save to Mine", systemImage: chat.isSaved ? "checkmark" : "square.and.arrow.down")
            }
            .buttonStyle(.borderedProminent)
            .disabled(chat.isSaved)
            .accessibilityIdentifier("designAI.save")
            Button {
                chat.stop()
                onOpenInBuilder(layout)
                dismiss()
            } label: {
                Label("Open in builder", systemImage: "slider.horizontal.3")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("designAI.openInBuilder")
        }
        .controlSize(.large)
    }

    // MARK: Generated image

    /// The image the assistant made, with its print notes above it. Nothing is kept until Use this.
    private func artCard(_ image: GeneratedImage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("New \(image.request.kind.title.lowercased())").font(.headline)
                Spacer()
                Text("Image \(chat.imageCount) of \(chat.imageLimit)")
                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityIdentifier("designAI.art.count")
            }
            // The notes come first, so a phone shows them without scrolling.
            ForEach(image.check.notes, id: \.self) { note in
                Label(note.text, systemImage: note.isWarning ? "exclamationmark.triangle" : "arrow.up.left.and.arrow.down.right")
                    .font(.subheadline)
                    .foregroundStyle(note.isWarning ? Color.orange : Color.secondary)
                    .accessibilityIdentifier("designAI.art.note")
            }
            ZStack {
                if image.request.kind == .sticker || image.request.transparent { Checkerboard() }
                if let artPreview {
                    Image(uiImage: artPreview).resizable().scaledToFit()
                } else {
                    ProgressView()
                }
            }
            .aspectRatio(CGFloat(image.check.pixelWidth) / CGFloat(max(1, image.check.pixelHeight)), contentMode: .fit)
            .frame(maxHeight: 360)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Generated \(image.request.kind.title.lowercased())")
            .accessibilityValue("\(image.check.pixelWidth)×\(image.check.pixelHeight)")
            .accessibilityIdentifier("designAI.art.image")
            Text("Not kept until you tap Use this.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemGroupedBackground)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("designAI.art")
    }

    private var artActions: some View {
        ViewThatFits(in: .horizontal) {
            artButtons.labelStyle(.titleAndIcon)
            artButtons.labelStyle(.titleOnly)
        }
        .controlSize(.large)
        .disabled(chat.isGenerating)
    }

    private var artButtons: some View {
        HStack(spacing: 12) {
            Button(action: useImage) { Label("Use this", systemImage: "checkmark.circle") }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("designAI.art.use")
            Button { chat.regenerate() } label: { Label("Regenerate", systemImage: "arrow.clockwise") }
                .buttonStyle(.bordered)
                .disabled(!chat.canRegenerate)
                .accessibilityIdentifier("designAI.art.regenerate")
            Button(role: .destructive) { chat.discardImage() } label: { Label("Discard", systemImage: "trash") }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("designAI.art.discard")
        }
    }

    private func useImage() {
        do {
            try chat.useImage(in: layouts)
        } catch {
            message = "The image couldn't be kept: \(error.localizedDescription)"
        }
    }

    // MARK: Generated Overlay

    /// The Overlay over sample Shots on the Event's Collage Layout, with its notes above it. Nothing
    /// is written until Use as Overlay.
    private func overlayCard(_ overlay: GeneratedOverlay) -> some View {
        let layout = overlay.layout
        let size = layout.canvasSize
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("New Overlay").font(.headline)
                Spacer()
                Text("Image \(chat.imageCount) of \(chat.imageLimit)")
                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityIdentifier("designAI.overlay.count")
            }
            Text("For \(layout.name), the Event's Collage Layout: \(Int(size.width)) × \(Int(size.height)) px, photos cut out.")
                .font(.subheadline).foregroundStyle(.secondary)
                .accessibilityIdentifier("designAI.overlay.target")
            ForEach(overlay.notes, id: \.self) { note in
                Label(note.text, systemImage: note.isWarning ? "exclamationmark.triangle" : "arrow.up.left.and.arrow.down.right")
                    .font(.subheadline)
                    .foregroundStyle(note.isWarning ? Color.orange : Color.secondary)
                    .accessibilityIdentifier("designAI.overlay.note")
            }
            ZStack {
                Color(white: 0.12)
                if let overlayPreview {
                    Image(uiImage: overlayPreview).resizable().scaledToFit().padding(8)
                } else {
                    ProgressView()
                }
            }
            .aspectRatio(size.width / size.height, contentMode: .fit)
            .frame(maxHeight: 420)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Overlay preview with sample photos")
            .accessibilityValue(layout.name)
            .accessibilityIdentifier("designAI.overlay.preview")
            Text(eventStore.event.overlayFileName == nil
                 ? "Not used until you tap Use as Overlay."
                 : "Not used until you tap Use as Overlay. It replaces the Event's current Overlay.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemGroupedBackground)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("designAI.overlay")
    }

    private var overlayActions: some View {
        ViewThatFits(in: .horizontal) {
            overlayButtons.labelStyle(.titleAndIcon)
            overlayButtons.labelStyle(.titleOnly)
        }
        .controlSize(.large)
        .disabled(chat.isGenerating)
    }

    private var overlayButtons: some View {
        HStack(spacing: 12) {
            Button {
                // Replacing an Overlay asks first; the old one is not kept.
                if eventStore.event.overlayFileName != nil { confirmingOverlay = true } else { applyOverlay() }
            } label: { Label("Use as Overlay", systemImage: "checkmark.circle") }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("designAI.overlay.use")
            Button { chat.regenerate() } label: { Label("Regenerate", systemImage: "arrow.clockwise") }
                .buttonStyle(.bordered)
                .disabled(!chat.canRegenerate)
                .accessibilityIdentifier("designAI.overlay.regenerate")
            Button(role: .destructive) { chat.discardOverlay() } label: { Label("Discard", systemImage: "trash") }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("designAI.overlay.discard")
        }
    }

    private func applyOverlay() {
        do {
            try chat.useOverlay(in: eventStore)
        } catch {
            message = "The Overlay wasn't used: \(error.localizedDescription)"
        }
    }

    private var eventDisplayName: String {
        let name = eventStore.event.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "this Event" : name
    }

    /// The Overlay a replace would delete, by its file name.
    private var currentOverlayName: String { eventStore.event.overlayFileName ?? "the Overlay" }

    private var currentOverlayDescription: String {
        guard let size = eventStore.overlayPixelSize else { return currentOverlayName }
        return "\(currentOverlayName) (\(Int(size.width)) × \(Int(size.height)) px)"
    }

    /// The Overlay is always made for the Event's Collage Layout, the one Sessions lay it over.
    private func updateOverlayTarget() {
        chat.overlayTarget = OverlayTarget(layout: eventStore.collageLayout, eventName: eventName)
    }

    private func scheduleOverlayPreview() {
        overlayPreviewTask?.cancel()
        guard let overlay = chat.pendingOverlay else { overlayPreview = nil; return }
        overlayPreview = nil
        let images = layouts.images
        let sample = UncheckedBox(shots)
        let caption = FooterCaption(eventName: eventName.isEmpty ? "Your party" : eventName)
        overlayPreviewTask = Task {
            let rendered = await Task.detached(priority: .userInitiated) {
                UncheckedBox(CompositeRenderer().render(shots: sample.value, layout: overlay.layout, overlay: UIImage(data: overlay.png),
                                                        caption: caption, images: images, scale: 0.6))
            }.value
            if !Task.isCancelled { overlayPreview = rendered.value }
        }
    }

    private var placeholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "sparkles.rectangle.stack").font(.largeTitle).foregroundStyle(.secondary)
            Text("The Layout appears here once the assistant has what it needs.")
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    /// Renders the newest Layout off the main actor; only the newest request is shown.
    private func schedulePreview() {
        previewTask?.cancel()
        guard let layout = chat.layout else { preview = nil; return }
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

    // MARK: Save

    private func save(_ layout: Layout) {
        var layout = layout
        layout.name = layout.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if layout.name.isEmpty { layout.name = "AI Layout" }
        do {
            try layouts.save(layout)
            chat.markSaved(layout)
            chat.forgetMissingArtwork(in: layouts)
        } catch {
            message = "The Layout couldn't be saved: \(error.localizedDescription)"
        }
    }
}

/// The grey-and-white squares behind a transparent image.
private struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let square: CGFloat = 12
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.96)))
            for row in 0..<Int((size.height / square).rounded(.up)) {
                for column in 0..<Int((size.width / square).rounded(.up)) where (row + column).isMultiple(of: 2) {
                    context.fill(Path(CGRect(x: CGFloat(column) * square, y: CGFloat(row) * square, width: square, height: square)),
                                 with: .color(Color(white: 0.84)))
                }
            }
        }
    }
}
