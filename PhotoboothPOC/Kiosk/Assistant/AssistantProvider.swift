import Foundation

// The AI assistant's plumbing. Operator-only and online-only:
// nothing here is ever on a Session's path. Design with AI sends only the Operator's typed
// text; the Logo lab's Ask the assistant also sends images the Operator saw listed first.

/// A JSON value: tool parameter schemas and decoded tool arguments, without `Any`.
enum JSONValue: Hashable, Sendable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case let .bool(v): try c.encode(v)
        case let .number(v): try c.encode(v)
        case let .string(v): try c.encode(v)
        case let .array(v): try c.encode(v)
        case let .object(v): try c.encode(v)
        }
    }

    subscript(key: String) -> JSONValue? {
        if case let .object(fields) = self { return fields[key] }
        return nil
    }

    var string: String? {
        if case let .string(v) = self { return v }
        return nil
    }
}

/// A function the model may call. `parameters` is a JSON Schema object.
struct AssistantTool: Hashable, Sendable {
    var name: String
    var description: String
    var parameters: JSONValue
    /// Ask the provider to hold the model to the schema exactly, where it can.
    var strict = false
}

/// One call the model made: its arguments are the raw JSON text it produced.
struct AssistantToolCall: Hashable, Sendable {
    var id: String
    var name: String
    var arguments: String

    func decodeArguments<T: Decodable>(as type: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(arguments.utf8))
    }
}

/// An image sent to the model, already downscaled and encoded (PNG or JPEG).
struct AssistantImageInput: Hashable, Sendable {
    var data: Data
    /// `image/png` or `image/jpeg`.
    var mimeType: String

    static func png(_ data: Data) -> AssistantImageInput { AssistantImageInput(data: data, mimeType: "image/png") }
    static func jpeg(_ data: Data) -> AssistantImageInput { AssistantImageInput(data: data, mimeType: "image/jpeg") }
}

/// One part of a user message with images: text and images in the order the model reads them.
enum AssistantContentPart: Hashable, Sendable {
    case text(String)
    case image(AssistantImageInput)
}

enum AssistantMessage: Hashable, Sendable {
    case user(String)
    /// The Operator's message with images. Sent only from an explicit Send.
    case userContent([AssistantContentPart])
    case assistant(String)
    /// A call the model made earlier, replayed so the next turn can answer it.
    case toolCall(AssistantToolCall)
    /// The app's answer to a tool call (for a Layout: the validator's problems, or "saved").
    case toolResult(callID: String, output: String)
}

struct AssistantConversation: Hashable, Sendable {
    var systemPrompt: String
    var messages: [AssistantMessage] = []
}

/// What a streamed reply produces, in order.
enum AssistantEvent: Hashable, Sendable {
    case textDelta(String)
    case toolCall(AssistantToolCall)
    /// The reply finished.
    case done
}

/// The pixel size asked of an image model. The 4×6 canvas is 1800×1200 / 1200×1800, so these are
/// upscaled for print (the app says so to the Operator).
struct AssistantImageSize: Hashable, Sendable {
    var width: Int
    var height: Int

    static let square = AssistantImageSize(width: 1024, height: 1024)
    static let landscape = AssistantImageSize(width: 1536, height: 1024)
    static let portrait = AssistantImageSize(width: 1024, height: 1536)
}

/// Every failure, as a plain message the Operator can act on. Messages never repeat the provider's
/// own text, which can quote part of the key.
enum AssistantError: Error, Hashable, Sendable {
    case noKey
    /// No internet: the booth's travel router has none.
    case offline
    case unauthorized
    case rateLimited(outOfCredit: Bool)
    case invalidModel(String)
    case timeout
    case server(status: Int)
    case badResponse
    /// The chat model refused the images (it can't see them).
    case imagesUnsupported(String)

    var message: String {
        switch self {
        case .noKey: return "Add an API key in Operator Mode → AI assistant first."
        case .offline: return "No internet connection. The booth's travel router has none: use the assistant at home or on another network."
        case .unauthorized: return "The API key was refused. Check it, or paste a new one."
        case .rateLimited(outOfCredit: true): return "The API account is out of credit. Add credit to the account, then try again."
        case .rateLimited(outOfCredit: false): return "Too many requests right now. Wait a minute, then try again."
        case let .invalidModel(name): return "The model \"\(name)\" isn't available to this key. Check the name in AI assistant settings, or reset it."
        case .timeout: return "The assistant took too long to answer. Try again."
        case let .server(status): return "The assistant's service had a problem (\(status)). Try again shortly."
        case .badResponse: return "The assistant sent a reply the app couldn't read. Try again."
        case let .imagesUnsupported(name): return "The chat model \"\(name)\" can't see images. Pick a model that can in AI assistant settings, then try again."
        }
    }
}

extension AssistantConversation {
    /// Whether any message carries an image.
    var hasImages: Bool {
        messages.contains { message in
            guard case let .userContent(parts) = message else { return false }
            return parts.contains { if case .image = $0 { true } else { false } }
        }
    }
}

extension AssistantError: LocalizedError {
    var errorDescription: String? { message }
}

/// A chat-and-image provider. Nothing here names a vendor: OpenAI ships first, others may follow.
protocol AssistantProvider: Sendable {
    /// Streams one reply to `conversation`: text deltas and tool calls in order, then `.done`.
    /// Fails with an `AssistantError`.
    func send(_ conversation: AssistantConversation, tools: [AssistantTool]) -> AsyncThrowingStream<AssistantEvent, Error>

    /// One generated image, PNG data. `transparent` asks for a transparent background.
    func generateImage(prompt: String, size: AssistantImageSize, transparent: Bool) async throws -> Data

    /// Tiny requests that prove the key, the chat model and the image model work ("Test key").
    func checkKey() async throws

    /// The models this key may use, for the settings' model pickers. Costs nothing.
    func listModels() async throws -> [AssistantModelInfo]
}

/// One model the provider offers this key. `created` sorts the newest first, where it's known.
struct AssistantModelInfo: Hashable, Sendable {
    var id: String
    var created: Date?
}
