import Foundation

/// A scriptable provider for tests and `-screen` previews: each `send` plays the next scripted
/// reply (text, tool calls or an error) and records what it was sent. Never touches the network.
final class FakeAssistantProvider: AssistantProvider, @unchecked Sendable {
    enum Reply: Sendable {
        /// Events streamed in order; `.done` is added at the end.
        case events([AssistantEvent])
        case failure(AssistantError)

        static func text(_ chunks: String...) -> Reply { .events(chunks.map(AssistantEvent.textDelta)) }
        static func toolCall(_ name: String, arguments: String, id: String = "call_\(UUID().uuidString.prefix(8))") -> Reply {
            .events([.toolCall(AssistantToolCall(id: id, name: name, arguments: arguments))])
        }
    }

    private let lock = NSLock()
    private var replies: [Reply]
    private var images: [Result<Data, AssistantError>]
    private var keyCheck: AssistantError?
    private var _sent: [(conversation: AssistantConversation, tools: [AssistantTool])] = []
    private var _imagePrompts: [(prompt: String, size: AssistantImageSize, transparent: Bool)] = []

    /// When the script runs out, `send` answers with this.
    var fallback: Reply = .text("OK")
    /// Answers an image request ahead of the queue when it returns data (the demo's Overlay art, so
    /// it doesn't depend on how many background images a test used up). Set before use.
    var imageResponder: (@Sendable (_ prompt: String) -> Data?)?
    /// Answers a chat request ahead of the queue when it returns a reply (the demo's Logo lab answer,
    /// so it doesn't depend on how far the Layout script got). Set before use.
    var responder: (@Sendable (_ tools: [AssistantTool]) -> Reply?)?

    init(replies: [Reply] = [], images: [Result<Data, AssistantError>] = [], keyCheck: AssistantError? = nil) {
        self.replies = replies
        self.images = images
        self.keyCheck = keyCheck
    }

    func enqueue(_ reply: Reply) { locked { replies.append(reply) } }
    func enqueueImage(_ result: Result<Data, AssistantError>) { locked { images.append(result) } }
    func setKeyCheck(_ error: AssistantError?) { locked { keyCheck = error } }

    var sent: [(conversation: AssistantConversation, tools: [AssistantTool])] { locked { _sent } }
    var imagePrompts: [(prompt: String, size: AssistantImageSize, transparent: Bool)] { locked { _imagePrompts } }

    func send(_ conversation: AssistantConversation, tools: [AssistantTool]) -> AsyncThrowingStream<AssistantEvent, Error> {
        let reply: Reply = locked {
            _sent.append((conversation, tools))
            if let reply = responder?(tools) { return reply }
            return replies.isEmpty ? fallback : replies.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            switch reply {
            case let .events(events):
                for event in events { continuation.yield(event) }
                continuation.yield(.done)
                continuation.finish()
            case let .failure(error):
                continuation.finish(throwing: error)
            }
        }
    }

    func generateImage(prompt: String, size: AssistantImageSize, transparent: Bool) async throws -> Data {
        let result: Result<Data, AssistantError> = locked {
            _imagePrompts.append((prompt, size, transparent))
            if let data = imageResponder?(prompt) { return .success(data) }
            return images.isEmpty ? .success(Data()) : images.removeFirst()
        }
        return try result.get()
    }

    func checkKey() async throws {
        if let error = locked({ keyCheck }) { throw error }
    }

    /// What `listModels` answers: a short made-up account, newest first, with both defaults.
    var models: Result<[AssistantModelInfo], AssistantError> = .success([
        AssistantModelInfo(id: AssistantSettings.defaultChatModel, created: Date(timeIntervalSince1970: 1_790_000_000)),
        AssistantModelInfo(id: "gpt-6.1-sol-mini", created: Date(timeIntervalSince1970: 1_789_000_000)),
        AssistantModelInfo(id: "gpt-6", created: Date(timeIntervalSince1970: 1_770_000_000)),
        AssistantModelInfo(id: AssistantSettings.defaultImageModel, created: Date(timeIntervalSince1970: 1_788_000_000)),
        AssistantModelInfo(id: "gpt-image-2", created: Date(timeIntervalSince1970: 1_760_000_000)),
        AssistantModelInfo(id: "text-embedding-3-large", created: Date(timeIntervalSince1970: 1_700_000_000)),
    ])

    func listModels() async throws -> [AssistantModelInfo] {
        try models.get()
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
