import Foundation

/// OpenAI over plain `URLSession`, no SDK. Checked against OpenAI's docs on 2026-10-14:
/// - chat: `POST /v1/responses` with `stream: true` (server-sent events); function tools are
///   `{type: "function", name, description, parameters, strict}`, a call arrives as a
///   `function_call` output item and is answered with a `function_call_output` input item.
/// - images: `POST /v1/images/generations`, `data[0].b64_json`; `background: "transparent"` with
///   `output_format: "png"`.
/// - key test: `GET /v1/models/{chat model}` then `/{image model}`, which cost nothing and prove the
///   key and both names.
/// - model list: `GET /v1/models`, `data[].id` and `data[].created` (Unix seconds).
/// - image input, checked on 2026-12-15 against the Images and vision guide and the
///   Responses API reference (developers.openai.com, via Context7): a user message's `content` is a list
///   of `{type: "input_text", text}` and `{type: "input_image", image_url, detail}` items; `image_url`
///   takes a base64 data URL (`data:image/png;base64,…`); `detail` is `low`, `high`, `original` or
///   `auto` (the default). Strict function tools need `additionalProperties: false` and every property
///   in `required` (optional ones as `["type", "null"]`); `pattern` is supported on strings.
/// Model names come from `AssistantSettings` at request time, never from here.
struct OpenAIProvider: AssistantProvider {
    var key: AssistantKey
    var models: @Sendable () async -> AssistantModels
    var session: URLSession = .shared
    var baseURL = URL(string: "https://api.openai.com/v1/")!
    var chatTimeout: TimeInterval = 60
    var imageTimeout: TimeInterval = 180

    // MARK: Chat

    func send(_ conversation: AssistantConversation, tools: [AssistantTool]) -> AsyncThrowingStream<AssistantEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let model = await models().chat
                    var request = try authorized("responses", method: "POST", timeout: chatTimeout)
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    request.httpBody = try JSONEncoder().encode(Self.responsesBody(conversation, tools: tools, model: model))
                    let (bytes, response) = try await session.bytes(for: request)
                    try await Self.check(response, bytes: bytes, model: model, images: conversation.hasImages)
                    var parser = ResponsesStreamParser(model: model)
                    for try await line in bytes.lines {
                        for event in try parser.consume(line: line) { continuation.yield(event) }
                        if parser.finished { break }
                    }
                    guard parser.finished else { throw AssistantError.badResponse }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.mapped(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The `/v1/responses` request body. Nothing is stored on OpenAI's side (`store: false`).
    static func responsesBody(_ conversation: AssistantConversation, tools: [AssistantTool], model: String) -> JSONValue {
        let input: [JSONValue] = conversation.messages.map { message in
            switch message {
            case let .user(text): return .object(["role": .string("user"), "content": .string(text)])
            case let .userContent(parts):
                return .object(["role": .string("user"), "content": .array(parts.map(Self.contentItem))])
            case let .assistant(text): return .object(["role": .string("assistant"), "content": .string(text)])
            case let .toolCall(call):
                return .object(["type": .string("function_call"), "call_id": .string(call.id),
                                "name": .string(call.name), "arguments": .string(call.arguments)])
            case let .toolResult(callID, output):
                return .object(["type": .string("function_call_output"), "call_id": .string(callID), "output": .string(output)])
            }
        }
        var body: [String: JSONValue] = [
            "model": .string(model),
            "instructions": .string(conversation.systemPrompt),
            "input": .array(input),
            "stream": .bool(true),
            "store": .bool(false),
        ]
        if !tools.isEmpty {
            body["tools"] = .array(tools.map { tool in
                .object(["type": .string("function"), "name": .string(tool.name), "description": .string(tool.description),
                         "parameters": tool.parameters, "strict": .bool(tool.strict)])
            })
        }
        return .object(body)
    }

    /// The detail asked for every image: `auto` lets the model pick. The app has already downscaled
    /// each image (`LogoCritiquePayload`), which is what keeps the cost down.
    static let imageDetail = "auto"

    /// One part of a user message with images: `input_text`, or `input_image` with a base64 data URL.
    static func contentItem(_ part: AssistantContentPart) -> JSONValue {
        switch part {
        case let .text(text):
            return .object(["type": .string("input_text"), "text": .string(text)])
        case let .image(image):
            return .object(["type": .string("input_image"),
                            "image_url": .string("data:\(image.mimeType);base64,\(image.data.base64EncodedString())"),
                            "detail": .string(imageDetail)])
        }
    }

    // MARK: Images

    func generateImage(prompt: String, size: AssistantImageSize, transparent: Bool) async throws -> Data {
        do {
            let model = await models().image
            var request = try authorized("images/generations", method: "POST", timeout: imageTimeout)
            let body: JSONValue = .object([
                "model": .string(model), "prompt": .string(prompt), "n": .number(1),
                "size": .string("\(size.width)x\(size.height)"),
                "background": .string(transparent ? "transparent" : "opaque"),
                "output_format": .string("png"),
            ])
            request.httpBody = try JSONEncoder().encode(body)
            let (data, response) = try await session.data(for: request)
            try Self.check(response, body: data, model: model)
            guard let first = try? JSONDecoder().decode(JSONValue.self, from: data)["data"],
                  case let .array(images) = first, let b64 = images.first?["b64_json"]?.string,
                  let png = Data(base64Encoded: b64) else { throw AssistantError.badResponse }
            return png
        } catch {
            throw Self.mapped(error)
        }
    }

    // MARK: Key test

    func checkKey() async throws {
        do {
            let names = await models()
            // Chat first: a refused key fails here, before the image model is asked about.
            for model in [names.chat, names.image] {
                let encoded = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? model
                let request = try authorized("models/\(encoded)", method: "GET", timeout: chatTimeout)
                let (data, response) = try await session.data(for: request)
                try Self.check(response, body: data, model: model)
            }
        } catch {
            throw Self.mapped(error)
        }
    }

    // MARK: Model list

    func listModels() async throws -> [AssistantModelInfo] {
        do {
            let request = try authorized("models", method: "GET", timeout: chatTimeout)
            let (data, response) = try await session.data(for: request)
            try Self.check(response, body: data, model: "")
            return try Self.decodeModelList(data)
        } catch {
            throw Self.mapped(error)
        }
    }

    static func decodeModelList(_ data: Data) throws -> [AssistantModelInfo] {
        guard let list = try? JSONDecoder().decode(JSONValue.self, from: data)["data"],
              case let .array(items) = list else { throw AssistantError.badResponse }
        return items.compactMap { item in
            guard let id = item["id"]?.string else { return nil }
            var created: Date?
            if case let .number(seconds) = item["created"] { created = Date(timeIntervalSince1970: seconds) }
            return AssistantModelInfo(id: id, created: created)
        }
    }

    // MARK: Plumbing

    /// A request carrying the key in the Authorization header, and nowhere else.
    private func authorized(_ path: String, method: String, timeout: TimeInterval) throws -> URLRequest {
        guard let secret = key.value else { throw AssistantError.noKey }
        guard let url = URL(string: path, relativeTo: baseURL) else { throw AssistantError.badResponse }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        if method == "POST" { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return request
    }

    private static func check(_ response: URLResponse, bytes: URLSession.AsyncBytes, model: String, images: Bool = false) async throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        var body = Data()
        for try await byte in bytes {
            body.append(byte)
            if body.count > 64_000 { break }
        }
        try check(response, body: body, model: model, images: images)
    }

    private static func check(_ response: URLResponse, body: Data, model: String, images: Bool = false) throws {
        guard let http = response as? HTTPURLResponse else { throw AssistantError.badResponse }
        guard !(200..<300).contains(http.statusCode) else { return }
        let error = (try? JSONDecoder().decode(JSONValue.self, from: body))?["error"]
        let code = error?["code"]?.string
        if images, http.statusCode == 400, refusesImages(error) { throw AssistantError.imagesUnsupported(model) }
        throw Self.error(status: http.statusCode, code: code, model: model)
    }

    /// Whether a 400 to a request with images is about the images: a model that can't see them answers
    /// with an error whose code, param or message names images. The message is only read, never shown.
    static func refusesImages(_ error: JSONValue?) -> Bool {
        let fields = [error?["code"]?.string, error?["param"]?.string, error?["message"]?.string].compactMap { $0?.lowercased() }
        return fields.contains { $0.contains("image") }
    }

    /// An HTTP failure (or a streamed `error` event) as a plain error. The server's message is dropped.
    static func error(status: Int?, code: String?, model: String) -> AssistantError {
        if code == "model_not_found" || status == 404 { return .invalidModel(model) }
        if code == "invalid_api_key" || status == 401 || status == 403 { return .unauthorized }
        if code == "insufficient_quota" { return .rateLimited(outOfCredit: true) }
        if code == "rate_limit_exceeded" || status == 429 { return .rateLimited(outOfCredit: false) }
        if let status, status >= 500 { return .server(status: status) }
        return status.map { .server(status: $0) } ?? .badResponse
    }

    static func mapped(_ error: Error) -> Error {
        if let error = error as? AssistantError { return error }
        if error is CancellationError { return error }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut: return AssistantError.timeout
            case .cancelled: return CancellationError()
            // Not connected, host not found, connection lost, …: on the travel router, all of these.
            default: return AssistantError.offline
            }
        }
        return AssistantError.badResponse
    }
}

/// Turns the `/v1/responses` event stream into `AssistantEvent`s. Each SSE `data:` line is one JSON
/// event with a `type`; the `event:` lines repeat it and are ignored.
struct ResponsesStreamParser {
    /// The chat model asked for, named in an "invalid model" error.
    var model: String
    private(set) var finished = false

    mutating func consume(line: String) throws -> [AssistantEvent] {
        guard line.hasPrefix("data:") else { return [] }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, payload != "[DONE]" else { return [] }
        guard let event = try? JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8)),
              let type = event["type"]?.string else { throw AssistantError.badResponse }
        switch type {
        case "response.output_text.delta":
            guard let delta = event["delta"]?.string else { return [] }
            return [.textDelta(delta)]
        case "response.output_item.done":
            guard let item = event["item"], item["type"]?.string == "function_call",
                  let id = item["call_id"]?.string, let name = item["name"]?.string else { return [] }
            return [.toolCall(AssistantToolCall(id: id, name: name, arguments: item["arguments"]?.string ?? ""))]
        case "response.completed", "response.incomplete":
            finished = true
            return [.done]
        case "response.failed":
            let error = event["response"]?["error"]
            throw OpenAIProvider.error(status: nil, code: error?["code"]?.string, model: model)
        case "error":
            let code = event["code"]?.string ?? event["error"]?["code"]?.string
            throw OpenAIProvider.error(status: nil, code: code, model: model)
        default:
            return []
        }
    }
}
