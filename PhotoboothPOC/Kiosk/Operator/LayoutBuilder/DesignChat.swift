import Foundation
import Observation

/// Design with AI's conversation: the chat lines, the "generating…" state, the spend
/// counter and the latest Layout the assistant made. Wraps `LayoutDesigner`; saves nothing itself
/// (the screen saves to Mine only when the Operator asks). Operator Mode only, online only.
@Observable
@MainActor
final class DesignChat {
    struct Line: Identifiable, Hashable {
        enum Role: Hashable { case operatorText, assistant, notice }

        let id = UUID()
        var role: Role
        var text: String
    }

    /// Whether a request may be sent, and if not, why.
    enum Availability: Hashable {
        case ready, noKey, offline

        /// The reason shown when the assistant can't be used.
        var reason: String? {
            switch self {
            case .ready: return nil
            case .noKey: return AssistantError.noKey.message
            case .offline: return AssistantError.offline.message
            }
        }
    }

    /// Shown first, without a request: the system prompt makes the assistant ask the same things.
    static let greeting = "Tell me about the Event: the occasion or theme, its colours, how many photos each print should have (1 to 4), and landscape or portrait."
    static let stoppedNotice = "Stopped. Nothing from that request was kept, and your message is back in the box."

    @ObservationIgnored let designer: LayoutDesigner
    /// Called on every send and streamed delta, so Operator Mode doesn't time out mid-conversation.
    @ObservationIgnored var onActivity: () -> Void = {}

    private(set) var lines: [Line] = [Line(role: .assistant, text: DesignChat.greeting)]
    /// The reply as it streams in; empty between requests.
    private(set) var streamingText = ""
    private(set) var isGenerating = false
    /// The latest valid Layout. Each new one replaces it.
    private(set) var layout: Layout?
    private(set) var warnings: [LayoutProblem] = []
    /// The problems left when the assistant gave up on a Layout.
    private(set) var problems: [String] = []
    /// Provider requests so far (repairs included): what the Operator is paying for.
    private(set) var turnCount = 0
    /// The Layout as last saved to Mine, to tell whether the preview is saved.
    private(set) var savedLayout: Layout?
    /// The generated image waiting for Use this or Discard. In memory only: nothing is
    /// on disk until Use this, so a discarded or replaced one leaves no file.
    private(set) var pendingImage: GeneratedImage?
    /// Images generated so far, Regenerate included.
    private(set) var imageCount = 0
    /// The generated Overlay waiting for Use as Overlay or Discard. In memory only:
    /// nothing is written until the Operator approves it.
    private(set) var pendingOverlay: GeneratedOverlay?
    var draft = ""
    var hasKey: Bool
    var isOnline: Bool

    @ObservationIgnored private var task: Task<Void, Never>?

    init(designer: LayoutDesigner, hasKey: Bool, isOnline: Bool) {
        self.designer = designer
        self.hasKey = hasKey
        self.isOnline = isOnline
    }

    var availability: Availability {
        if !hasKey { return .noKey }
        if !isOnline { return .offline }
        return .ready
    }

    var canSend: Bool {
        availability == .ready && !isGenerating && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var imageLimit: Int { designer.limits.maxImages }

    var canRegenerate: Bool {
        (pendingImage != nil || pendingOverlay != nil) && availability == .ready && !isGenerating && imageCount < imageLimit
    }

    /// What `create_overlay` makes an Overlay for: the Event's Collage Layout and name.
    var overlayTarget: OverlayTarget? {
        get { designer.overlayTarget }
        set { designer.overlayTarget = newValue }
    }

    var isSaved: Bool { layout != nil && layout == savedLayout }
    var hasUnsavedLayout: Bool { layout != nil && !isSaved }

    /// Sends the draft. Returns the request's task (tests await it), or nil when nothing was sent:
    /// no key, offline, already generating or an empty draft. Nothing reaches the provider then.
    @discardableResult
    func send() -> Task<Void, Never>? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard availability == .ready, !isGenerating, !text.isEmpty else { return nil }
        draft = ""
        let line = Line(role: .operatorText, text: text)
        lines.append(line)
        problems = []
        streamingText = ""
        isGenerating = true
        onActivity()
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let reply = try await designer.send(text) { delta in
                    self.streamingText += delta
                    self.turnCount = self.designer.turnCount
                    self.onActivity()
                }
                finish(reply)
            } catch {
                fail(error, line: line, text: text)
            }
            turnCount = designer.turnCount
            imageCount = designer.imageCount
            streamingText = ""
            isGenerating = false
            self.task = nil
        }
        self.task = task
        return task
    }

    // MARK: Generated images

    /// Asks again for the pending image, without a chat turn. Returns the task (tests await it), or nil
    /// when nothing was asked: no pending image, not ready, already generating or at the image cap.
    /// A failed or stopped request keeps the image the Operator already had. A pending Overlay is
    /// asked again the same way.
    @discardableResult
    func regenerate() -> Task<Void, Never>? {
        guard canRegenerate else { return nil }
        let image = pendingImage, overlay = pendingOverlay
        isGenerating = true
        onActivity()
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                if let overlay {
                    if let fresh = try await designer.regenerate(overlay) {
                        pendingOverlay = fresh
                        lines.append(Line(role: .notice, text: "New Overlay to review (image \(designer.imageCount) of \(imageLimit))."))
                    }
                } else if let image, let fresh = try await designer.regenerate(image) {
                    pendingImage = fresh
                    lines.append(Line(role: .notice, text: "New \(fresh.request.kind.title.lowercased()) to review (image \(designer.imageCount) of \(imageLimit))."))
                }
            } catch {
                let message = error is CancellationError ? "Stopped. You still have the previous image." : (error as? AssistantError ?? .badResponse).message
                lines.append(Line(role: .notice, text: message))
            }
            imageCount = designer.imageCount
            isGenerating = false
            self.task = nil
        }
        self.task = task
        return task
    }

    /// Drops the pending image. It was never written, so nothing is left behind.
    func discardImage() {
        guard let image = pendingImage else { return }
        pendingImage = nil
        lines.append(Line(role: .notice, text: "\(image.request.kind.title) discarded."))
    }

    /// Keeps the pending image: stores it through `LayoutStore.importImage` and puts it in the Layout.
    /// A background goes into this and every later Layout; a sticker is placed in the current Layout
    /// (top right, inside the safe area) and offered to the assistant by name.
    func useImage(in store: LayoutStore) throws {
        guard let image = pendingImage else { return }
        let kind = image.request.kind
        let name = try store.importImage(data: image.data, kind: kind == .background ? .background : .sticker)
        pendingImage = nil
        switch kind {
        case .background:
            designer.backgroundImage = name
            layout?.background.imageFileName = name
        case .sticker:
            if !designer.artwork.contains(name) { designer.artwork.append(name) }
            if var current = layout {
                let rect = ArtworkPlacement.stickerRect(pixelWidth: image.check.pixelWidth, pixelHeight: image.check.pixelHeight,
                                                        isPortrait: current.isPortrait)
                current.stickers.append(LayoutSticker(imageFileName: name, rect: rect))
                layout = current
            }
        }
        if let layout { warnings = LayoutValidator.validate(layout).filter { $0.severity == .warning } }
        let placed: String
        switch (kind, layout != nil) {
        case (_, true): placed = "it's in the preview."
        case (.background, false): placed = "it goes into the next Layout."
        case (.sticker, false): placed = "ask the assistant to add it to a Layout."
        }
        lines.append(Line(role: .notice, text: "\(kind.title) kept: \(placed)"))
    }

    // MARK: The Event's Overlay

    /// Why a generated Overlay can't be used, beyond `OverlayTemplate`'s own checks.
    enum OverlayUseError: LocalizedError, Equatable {
        /// Same canvas size, other slots: the holes would be in the wrong places.
        case layoutChanged(String)

        var errorDescription: String? {
            switch self {
            case let .layoutChanged(name):
                return "This Overlay was cut for another Layout. The Event now uses \(name): ask for the Overlay again."
            }
        }
    }

    /// Drops the pending Overlay. It was never written, so nothing is left behind.
    func discardOverlay() {
        guard pendingOverlay != nil else { return }
        pendingOverlay = nil
        lines.append(Line(role: .notice, text: "Overlay discarded."))
    }

    /// Makes the pending Overlay the Event's, through `EventStore.importOverlay`: the check a manually
    /// imported Overlay passes (a PNG exactly the Collage Layout's canvas size). It replaces the
    /// Event's current Overlay, which is not kept; the screen asks first. On a refusal nothing is
    /// written and the Overlay stays pending, so the Operator can discard it.
    func useOverlay(in store: EventStore) throws {
        guard let overlay = pendingOverlay else { return }
        let current = store.collageLayout
        // The size check first, with the message a manual import gets.
        try OverlayTemplate.validate(pngData: overlay.png, canvas: current.canvasSize)
        guard overlay.layout.id == current.id, overlay.layout.slots == current.slots,
              overlay.layout.slotStyle == current.slotStyle else {
            throw OverlayUseError.layoutChanged(current.name)
        }
        try store.importOverlay(pngData: overlay.png)
        pendingOverlay = nil
        lines.append(Line(role: .notice, text: "Overlay set for the Event: every Collage and Test Session prints with it."))
    }

    /// Forgets kept artwork whose file is gone. Inside the Layout builder its editing session holds
    /// every import, so this only drops anything when `LayoutStore` cleaned up with no editor open.
    func forgetMissingArtwork(in store: LayoutStore) {
        let exists = { (name: String) in FileManager.default.fileExists(atPath: store.imagesDirectory.appendingPathComponent(name).path) }
        designer.artwork.removeAll { !exists($0) }
        if let name = designer.backgroundImage, !exists(name) { designer.backgroundImage = nil }
    }

    /// Cancels the request in flight. The designer rolls its conversation back, and so does the chat.
    func stop() {
        task?.cancel()
    }

    func rename(_ name: String) {
        layout?.name = name
    }

    func markSaved(_ layout: Layout) {
        self.layout = layout
        savedLayout = layout
    }

    private func finish(_ reply: LayoutDesigner.Reply) {
        let said = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !said.isEmpty { lines.append(Line(role: .assistant, text: said)) }
        switch reply.outcome {
        case .message:
            break
        case let .layout(layout, warnings):
            self.layout = layout
            self.warnings = warnings
            lines.append(Line(role: .notice, text: "New preview: \(layout.name)"))
        case let .image(image):
            // A newer image replaces one still waiting; the older one was never written.
            pendingImage = image
            pendingOverlay = nil
            lines.append(Line(role: .notice, text: "New \(image.request.kind.title.lowercased()) to review (image \(designer.imageCount) of \(imageLimit))."))
        case let .overlay(overlay):
            pendingOverlay = overlay
            pendingImage = nil
            lines.append(Line(role: .notice, text: "New Overlay to review (image \(designer.imageCount) of \(imageLimit))."))
        case let .stopped(reason, problems):
            self.problems = problems
            lines.append(Line(role: .notice, text: reason.message))
        }
    }

    /// The request left nothing behind in the designer, so the chat drops the Operator's line too and
    /// puts the text back to send again.
    private func fail(_ error: Error, line: Line, text: String) {
        lines.removeAll { $0.id == line.id }
        if draft.isEmpty { draft = text }
        let message: String
        if error is CancellationError {
            message = Self.stoppedNotice
        } else {
            message = (error as? AssistantError ?? .badResponse).message
        }
        lines.append(Line(role: .notice, text: message))
    }
}
