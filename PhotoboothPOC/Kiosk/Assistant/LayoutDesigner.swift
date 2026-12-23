import Foundation

/// Turns a conversation with the assistant into a valid `Layout` (the screen is `DesignWithAIView`).
///
/// Each `send` adds the Operator's text and asks the provider for a reply. A `create_layout` call is
/// checked against the tool's schema, then by `LayoutValidator`; on errors the problems go back to
/// the model as the tool result and it tries again, at most `Limits.maxRepairs` times per request.
/// Warnings come back with the Layout and are not looped on. Nothing is saved here.
/// Operator-only and online-only; only the Operator's typed text is sent.
@MainActor
final class LayoutDesigner {
    /// Cost control: every reply and every tool call costs money on the Operator's own key.
    struct Limits: Hashable, Sendable {
        /// Repair turns after a rejected `create_layout`, per Operator request.
        var maxRepairs = 3
        /// Tool calls in the whole conversation.
        var maxToolCalls = 20
        /// Messages in the whole conversation (Operator, assistant, tool calls and results).
        var maxMessages = 80
        /// Images generated in the whole conversation, Regenerate included.
        var maxImages = 4

        static let standard = Limits()
    }

    enum StopReason: Hashable, Sendable {
        /// The model didn't fix the Layout within `maxRepairs` repairs.
        case repairsExhausted
        case toolCallLimit
        case messageLimit
        /// The conversation has used every image it may generate.
        case imageLimit

        var message: String {
            switch self {
            case .repairsExhausted:
                return "The assistant couldn't fix these problems. Describe the change you want, or adjust the Layout in the builder."
            case .toolCallLimit, .messageLimit:
                return "This conversation has reached its length limit, to keep the cost down. Start a new conversation to keep designing."
            case .imageLimit:
                return "This conversation has used all its images, to keep the cost down. Keep or discard what you have, or start a new conversation for more artwork."
            }
        }
    }

    /// What one Operator request produced.
    struct Reply: Hashable, Sendable {
        enum Outcome: Hashable, Sendable {
            /// A chat reply only, such as a question about the Event.
            case message
            /// A new, valid Layout (never built-in, fresh ids, unsaved) and the warnings the
            /// Operator should see.
            case layout(Layout, warnings: [LayoutProblem])
            /// A generated image for the Operator to keep (Use this) or discard. Not stored yet.
            case image(GeneratedImage)
            /// A generated Overlay for the Event, to use or discard. Not stored yet.
            case overlay(GeneratedOverlay)
            /// Stopped without a valid Layout; `problems` are the last ones found, if any.
            case stopped(StopReason, problems: [String])
        }

        /// Everything the assistant wrote in this request, repairs included.
        var text: String
        var outcome: Outcome
    }

    let provider: any AssistantProvider
    let limits: Limits
    /// Sticker images the Operator kept in this conversation, by file name. They are
    /// the only stickers `create_layout` may use.
    var artwork: [String]
    /// The background image the Operator kept, by file name. Every Layout made afterwards gets it,
    /// since `create_layout` only sets a colour.
    var backgroundImage: String?
    /// The Event's Collage Layout and name, which `create_overlay` makes an Overlay for.
    /// Nil where there is no Event: the tool then refuses.
    var overlayTarget: OverlayTarget?
    /// Images generated so far (Regenerate included): what the Operator is paying for.
    private(set) var imageCount = 0
    /// The orientation of the latest Layout, so a background is asked in the canvas's aspect.
    private(set) var isPortrait = false
    private(set) var conversation: AssistantConversation
    private(set) var toolCallCount = 0
    /// Provider requests made in this conversation (the Operator's spend).
    private(set) var turnCount = 0

    init(provider: any AssistantProvider, systemPrompt: String, artwork: [String] = [], limits: Limits = .standard) {
        self.provider = provider
        self.limits = limits
        self.artwork = artwork
        conversation = AssistantConversation(systemPrompt: systemPrompt)
    }

    /// A designer with the bundled system prompt.
    static func bundled(provider: any AssistantProvider, artwork: [String] = [], limits: Limits = .standard) throws -> LayoutDesigner {
        LayoutDesigner(provider: provider, systemPrompt: try systemPrompt(), artwork: artwork, limits: limits)
    }

    static let promptResource = "LayoutDesignerPrompt"

    /// The strict system prompt, a plain-text file in the app bundle so it can be read and versioned.
    nonisolated static func systemPrompt(in bundle: Bundle = .main) throws -> String {
        guard let url = bundle.url(forResource: promptResource, withExtension: "txt") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Sends the Operator's `text` and runs the reply (and any repairs) to an outcome. `onText` gets
    /// the assistant's text as it streams. Throws an `AssistantError` from the provider, or
    /// `CancellationError` when the task is cancelled (Stop); either way the conversation is left as
    /// it was before this request.
    func send(_ text: String, onText: (String) -> Void = { _ in }) async throws -> Reply {
        // The Operator's message must leave room for at least one request.
        if let limit = limitReached(adding: 1) { return Reply(text: "", outcome: .stopped(limit, problems: [])) }
        let before = conversation
        do {
            conversation.messages.append(.user(text))
            return try await run(onText: onText)
        } catch {
            conversation = before
            throw error
        }
    }

    private func run(onText: (String) -> Void) async throws -> Reply {
        var written = ""
        var repairs = 0
        var lastProblems: [String] = []
        while true {
            if let limit = limitReached() { return Reply(text: written, outcome: .stopped(limit, problems: lastProblems)) }
            try Task.checkCancellation()

            turnCount += 1
            var replyText = ""
            var calls: [AssistantToolCall] = []
            for try await event in provider.send(conversation, tools: tools) {
                switch event {
                case let .textDelta(delta):
                    replyText += delta
                    onText(delta)
                case let .toolCall(call):
                    calls.append(call)
                case .done:
                    break
                }
            }
            try Task.checkCancellation()

            written += replyText
            if !replyText.isEmpty { conversation.messages.append(.assistant(replyText)) }
            guard !calls.isEmpty else { return Reply(text: written, outcome: .message) }
            toolCallCount += calls.count

            // Every call gets a result, so the history stays valid for the next request.
            let result = try await evaluate(calls[0])
            for (index, call) in calls.enumerated() {
                conversation.messages.append(.toolCall(call))
                let output = index == 0
                    ? result.output(repair: repairs + 1, of: limits)
                    : "Ignored: send one tool call per reply."
                conversation.messages.append(.toolResult(callID: call.id, output: output))
            }

            switch result {
            case let .accepted(layout, warnings):
                isPortrait = layout.isPortrait
                return Reply(text: written, outcome: .layout(layout, warnings: warnings))
            case let .generated(image, _):
                return Reply(text: written, outcome: .image(image))
            case let .overlay(overlay, _):
                return Reply(text: written, outcome: .overlay(overlay))
            case .imageLimit:
                return Reply(text: written, outcome: .stopped(.imageLimit, problems: []))
            case let .rejected(problems):
                lastProblems = problems
                guard repairs < limits.maxRepairs else {
                    return Reply(text: written, outcome: .stopped(.repairsExhausted, problems: problems))
                }
                repairs += 1
            }
        }
    }

    /// The tools offered in every request: the Layout, its artwork and the Event's Overlay.
    var tools: [AssistantTool] {
        [LayoutTool.definition(artwork: artwork), ImageTool.definition, OverlayTool.definition(target: overlayTarget)]
    }

    /// Which cap stops the next provider request, after `adding` more messages.
    private func limitReached(adding: Int = 0) -> StopReason? {
        if toolCallCount >= limits.maxToolCalls { return .toolCallLimit }
        if conversation.messages.count + adding >= limits.maxMessages { return .messageLimit }
        return nil
    }

    // MARK: One tool call

    private enum Evaluation {
        case accepted(Layout, warnings: [LayoutProblem])
        case rejected([String])
        /// An image is waiting for the Operator; `count` images used so far.
        case generated(GeneratedImage, count: Int)
        /// An Overlay is waiting for the Operator; `count` images used so far.
        case overlay(GeneratedOverlay, count: Int)
        case imageLimit

        /// The tool result the model reads.
        func output(repair: Int, of limits: Limits) -> String {
            let maxRepairs = limits.maxRepairs
            switch self {
            case let .generated(image, count):
                let check = image.check
                var lines = ["Generated a \(check.pixelWidth)×\(check.pixelHeight) \(image.request.kind.rawValue) (image \(count) of \(limits.maxImages) in this conversation). "
                    + "The Operator sees it now and chooses Use this or Discard; wait for their next message."]
                switch image.request.kind {
                case .background:
                    lines.append("If they use it, the app adds it to the current Layout and every later one.")
                case .sticker:
                    lines.append("If they use it, the app lists it in \(LayoutTool.name)'s stickers and places it in the current Layout, if there is one.")
                }
                lines += check.notes.map { "- \($0.text)" }
                return lines.joined(separator: "\n")
            case let .overlay(overlay, count):
                let check = overlay.check
                let canvas = overlay.layout.canvasSize
                var lines = ["Made the Event's Overlay from a \(check.pixelWidth)×\(check.pixelHeight) image (image \(count) of \(limits.maxImages) in this conversation): "
                    + "scaled to \(Int(canvas.width))×\(Int(canvas.height)) px with every photo slot cut out. "
                    + "The Operator previews it over sample photos and chooses Use as Overlay or Discard; wait for their next message."]
                if !overlay.layout.texts.contains(where: { $0.text == nil }) {
                    lines.append("The Event's Layout has no caption band, so no names were drawn.")
                } else if let names = overlay.request.names {
                    lines.append("The caption bands say \"\(names)\".")
                } else {
                    lines.append("The caption bands show the Event's name.")
                }
                lines += overlay.notes.map { "- \($0.text)" }
                return lines.joined(separator: "\n")
            case .imageLimit:
                return "Not generated: this conversation has used all \(limits.maxImages) of its images. Tell the Operator when they next write."
            case let .accepted(layout, warnings):
                var lines = ["Accepted: the Operator now sees \"\(layout.name)\" as a preview. Call \(LayoutTool.name) again only when the Operator asks for a change."]
                if !warnings.isEmpty {
                    lines.append("Warnings shown to the Operator (allowed, but fix them if the Operator asks):")
                    lines += warnings.map { "- \($0.message)" }
                }
                return lines.joined(separator: "\n")
            case let .rejected(problems):
                let header = repair <= maxRepairs
                    ? "Rejected: the Layout was not shown. Fix every problem below and call \(LayoutTool.name) again with the whole Layout. "
                        + "This is repair \(repair) of \(maxRepairs)."
                    : "Rejected: the Layout was not shown and no repairs are left; the Operator sees these problems. "
                        + "Wait for the Operator's next message."
                return ([header] + problems.map { "- \($0)" }).joined(separator: "\n")
            }
        }
    }

    private func evaluate(_ call: AssistantToolCall) async throws -> Evaluation {
        if call.name == ImageTool.name { return try await evaluateImage(call) }
        if call.name == OverlayTool.name { return try await evaluateOverlay(call) }
        guard call.name == LayoutTool.name else {
            return .rejected(["There is no tool named \"\(call.name)\"; the tools are \(LayoutTool.name), \(ImageTool.name) and \(OverlayTool.name)."])
        }
        switch LayoutTool.decode(call.arguments, artwork: artwork) {
        case let .rejected(problems):
            return .rejected(problems)
        case var .layout(layout):
            if let backgroundImage { layout.background.imageFileName = backgroundImage }
            let problems = LayoutValidator.validate(layout)
            let errors = problems.filter { $0.severity == .error }
            guard errors.isEmpty else { return .rejected(errors.map(\.message)) }
            return .accepted(layout, warnings: problems.filter { $0.severity == .warning })
        }
    }

    // MARK: Images

    /// Whether another image may be generated in this conversation.
    var canGenerateImage: Bool { imageCount < limits.maxImages }

    private func evaluateImage(_ call: AssistantToolCall) async throws -> Evaluation {
        switch ImageTool.decode(call.arguments) {
        case let .rejected(problems):
            return .rejected(problems)
        case let .request(kind, prompt, transparent):
            guard canGenerateImage else { return .imageLimit }
            let request = ImageRequest(kind: kind, prompt: prompt, transparent: transparent, isPortrait: isPortrait)
            return .generated(try await generate(request), count: imageCount)
        }
    }

    /// Asks again for the same image, without a chat turn (Regenerate). Nil, with no request made,
    /// when the conversation has used all its images. Throws an `AssistantError` or `CancellationError`.
    func regenerate(_ image: GeneratedImage) async throws -> GeneratedImage? {
        guard canGenerateImage else { return nil }
        return try await generate(image.request)
    }

    private func generate(_ request: ImageRequest) async throws -> GeneratedImage {
        let data = try await generateImage(prompt: ImageTool.printPrompt(for: request), size: ImageTool.size(for: request),
                                           transparent: request.transparent)
        guard let image = GeneratedImage(request: request, data: data) else { throw AssistantError.badResponse }
        return image
    }

    /// One provider image, counted against `maxImages`: backgrounds, stickers and Overlays alike.
    private func generateImage(prompt: String, size: AssistantImageSize, transparent: Bool) async throws -> Data {
        try Task.checkCancellation()
        let data = try await provider.generateImage(prompt: prompt, size: size, transparent: transparent)
        // Counted once the provider answers: that is when it costs money.
        imageCount += 1
        try Task.checkCancellation()
        return data
    }

    // MARK: The Event's Overlay

    private func evaluateOverlay(_ call: AssistantToolCall) async throws -> Evaluation {
        guard let overlayTarget else {
            return .rejected(["There is no Event here to make an Overlay for; don't call \(OverlayTool.name) again."])
        }
        switch OverlayTool.decode(call.arguments) {
        case let .rejected(problems):
            return .rejected(problems)
        case let .request(prompt, names):
            guard canGenerateImage else { return .imageLimit }
            let request = OverlayRequest(prompt: prompt, names: names, target: overlayTarget)
            return .overlay(try await generate(request), count: imageCount)
        }
    }

    /// Asks again for the same Overlay, without a chat turn (Regenerate). Nil, with no request made,
    /// when the conversation has used all its images. Throws an `AssistantError` or `CancellationError`.
    func regenerate(_ overlay: GeneratedOverlay) async throws -> GeneratedOverlay? {
        guard canGenerateImage else { return nil }
        return try await generate(overlay.request)
    }

    /// Transparent artwork in the canvas's aspect, composed into the Overlay on the device.
    private func generate(_ request: OverlayRequest) async throws -> GeneratedOverlay {
        let art = try await generateImage(prompt: OverlayTool.printPrompt(for: request), size: OverlayTool.size(for: request),
                                          transparent: true)
        guard let overlay = GeneratedOverlay(request: request, art: art) else { throw AssistantError.badResponse }
        return overlay
    }
}
