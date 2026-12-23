import Foundation
import Testing
@testable import PhotoboothPOC

// No test here reaches the network: every OpenAIProvider runs on a session whose only protocol is
// `StubURLProtocol`, and keys live in `InMemorySecretStore`.

/// Answers every request with a scripted response and records the request (body included).
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Stub: Sendable {
        var status = 200
        var chunks: [Data] = []
        var error: URLError?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stub = Stub()
    nonisolated(unsafe) private static var requests: [URLRequest] = []

    /// A session answered by `stub` alone. Tests using it run one at a time (`.serialized`).
    static func session(_ stub: Stub) -> URLSession {
        lock.withLock { self.stub = stub; requests = [] }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    static var recorded: [URLRequest] { lock.withLock { requests } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var recorded = request
        if recorded.httpBody == nil, let stream = request.httpBodyStream { recorded.httpBody = Self.read(stream) }
        let stub: Stub = Self.lock.withLock {
            Self.requests.append(recorded)
            return Self.stub
        }
        if let error = stub.error { client?.urlProtocol(self, didFailWithError: error); return }
        let response = HTTPURLResponse(url: request.url!, statusCode: stub.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in stub.chunks { client?.urlProtocol(self, didLoad: chunk) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            guard n > 0 else { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

private let testKey = "sk-test-not-a-real-key-123"

private func sse(_ events: [String]) -> [Data] {
    events.map { Data("event: x\ndata: \($0)\n\n".utf8) }
}

private func provider(_ stub: StubURLProtocol.Stub, key: String? = testKey,
                      models: AssistantModels = AssistantModels(chat: "chat-model-from-settings", image: "image-model-from-settings"))
    -> OpenAIProvider {
    let store = InMemorySecretStore()
    let assistantKey = AssistantKey(store: store)
    if let key { assistantKey.save(key) }
    return OpenAIProvider(key: assistantKey, models: { models }, session: StubURLProtocol.session(stub))
}

private func collect(_ stream: AsyncThrowingStream<AssistantEvent, Error>) async throws -> [AssistantEvent] {
    var events: [AssistantEvent] = []
    for try await event in stream { events.append(event) }
    return events
}

private func failure(of stream: AsyncThrowingStream<AssistantEvent, Error>) async -> Error? {
    do { _ = try await collect(stream); return nil } catch { return error }
}

private let conversation = AssistantConversation(systemPrompt: "Be a Layout designer.", messages: [
    .user("A 30th birthday, gold and black."),
    .assistant("How many Shots?"),
    .user("Three."),
    .toolCall(AssistantToolCall(id: "call_1", name: "create_layout", arguments: "{\"slots\":[]}")),
    .toolResult(callID: "call_1", output: "Slot 1 is too small"),
])

private let layoutTool = AssistantTool(
    name: "create_layout", description: "Make a Layout.",
    parameters: .object(["type": .string("object"), "properties": .object(["name": .object(["type": .string("string")])])]),
    strict: true)

@Suite(.serialized)
struct OpenAIProviderTests {
    @Test func theRequestCarriesTheSettingsModelTheToolsAndTheKeyOnlyInTheHeader() async throws {
        let openAI = provider(.init(chunks: sse([#"{"type":"response.completed","response":{}}"#])))
        _ = try await collect(openAI.send(conversation, tools: [layoutTool]))

        let request = try #require(StubURLProtocol.recorded.first)
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(testKey)")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        let headersWithKey = (request.allHTTPHeaderFields ?? [:]).filter { $0.value.contains(testKey) }.map(\.key)
        #expect(headersWithKey == ["Authorization"])
        #expect(request.url?.absoluteString.contains(testKey) == false)

        let bodyData = try #require(request.httpBody)
        #expect(String(decoding: bodyData, as: UTF8.self).contains(testKey) == false)
        let body = try JSONDecoder().decode(JSONValue.self, from: bodyData)
        #expect(body["model"] == .string("chat-model-from-settings"))
        #expect(body["instructions"] == .string("Be a Layout designer."))
        #expect(body["stream"] == .bool(true))
        #expect(body["store"] == .bool(false))
        #expect(body["tools"] == .array([.object([
            "type": .string("function"), "name": .string("create_layout"), "description": .string("Make a Layout."),
            "parameters": layoutTool.parameters, "strict": .bool(true),
        ])]))
        guard case let .array(input) = body["input"] else { Issue.record("no input"); return }
        #expect(input.count == 5)
        #expect(input[0] == .object(["role": .string("user"), "content": .string("A 30th birthday, gold and black.")]))
        #expect(input[1]["role"] == .string("assistant"))
        #expect(input[3] == .object(["type": .string("function_call"), "call_id": .string("call_1"),
                                     "name": .string("create_layout"), "arguments": .string("{\"slots\":[]}")]))
        #expect(input[4] == .object(["type": .string("function_call_output"), "call_id": .string("call_1"),
                                     "output": .string("Slot 1 is too small")]))
    }

    @Test func streamedTextArrivesInOrder() async throws {
        let openAI = provider(.init(chunks: sse([
            #"{"type":"response.created","response":{}}"#,
            #"{"type":"response.output_text.delta","item_id":"m","output_index":0,"content_index":0,"delta":"How "}"#,
            #"{"type":"response.output_text.delta","item_id":"m","output_index":0,"content_index":0,"delta":"many "}"#,
            #"{"type":"response.output_text.delta","item_id":"m","output_index":0,"content_index":0,"delta":"Shots?"}"#,
            #"{"type":"response.output_text.done","item_id":"m","text":"How many Shots?"}"#,
            #"{"type":"response.completed","response":{}}"#,
        ])))
        let events = try await collect(openAI.send(conversation, tools: []))
        #expect(events == [.textDelta("How "), .textDelta("many "), .textDelta("Shots?"), .done])
    }

    @Test func aToolCallIsDecoded() async throws {
        // The arguments arrive in fragments; the finished item carries them whole.
        let openAI = provider(.init(chunks: sse([
            #"{"type":"response.output_item.added","output_index":0,"item":{"type":"function_call","id":"fc_1","call_id":"call_9","name":"create_layout","arguments":""}}"#,
            #"{"type":"response.function_call_arguments.delta","item_id":"fc_1","output_index":0,"delta":"{\"name\":"}"#,
            #"{"type":"response.function_call_arguments.delta","item_id":"fc_1","output_index":0,"delta":"\"Gold\"}"}"#,
            #"{"type":"response.output_item.done","output_index":0,"item":{"type":"function_call","id":"fc_1","call_id":"call_9","name":"create_layout","arguments":"{\"name\":\"Gold\"}"}}"#,
            #"{"type":"response.completed","response":{}}"#,
        ])))
        let events = try await collect(openAI.send(conversation, tools: [layoutTool]))
        let call = AssistantToolCall(id: "call_9", name: "create_layout", arguments: #"{"name":"Gold"}"#)
        #expect(events == [.toolCall(call), .done])
        struct Args: Decodable { var name: String }
        #expect(try call.decodeArguments(as: Args.self).name == "Gold")
    }

    @Test func aStreamThatStopsBeforeCompletingIsABadResponse() async {
        let openAI = provider(.init(chunks: sse([#"{"type":"response.output_text.delta","delta":"Hi"}"#])))
        #expect(await failure(of: openAI.send(conversation, tools: [])) as? AssistantError == .badResponse)
    }

    // MARK: Errors

    @Test func noKeyFailsBeforeAnyRequest() async {
        let openAI = provider(.init(), key: nil)
        #expect(await failure(of: openAI.send(conversation, tools: [])) as? AssistantError == .noKey)
        #expect(StubURLProtocol.recorded.isEmpty)
        await #expect(throws: AssistantError.noKey) { try await openAI.checkKey() }
    }

    static let httpCases: [(Int, String, AssistantError)] = [
        (401, #"{"error":{"message":"Incorrect API key provided: sk-test-n***123","type":"invalid_request_error","code":"invalid_api_key"}}"#,
         .unauthorized),
        (429, #"{"error":{"message":"Rate limit reached","type":"requests","code":"rate_limit_exceeded"}}"#,
         .rateLimited(outOfCredit: false)),
        (429, #"{"error":{"message":"You exceeded your current quota","type":"insufficient_quota","code":"insufficient_quota"}}"#,
         .rateLimited(outOfCredit: true)),
        (404, #"{"error":{"message":"The model `chat-model-from-settings` does not exist","type":"invalid_request_error","code":"model_not_found"}}"#,
         .invalidModel("chat-model-from-settings")),
        (400, #"{"error":{"message":"The model does not exist","type":"invalid_request_error","code":"model_not_found"}}"#,
         .invalidModel("chat-model-from-settings")),
        (503, #"{"error":{"message":"Overloaded","type":"server_error","code":null}}"#, .server(status: 503)),
    ]

    @Test(arguments: 0..<httpCases.count)
    func eachHTTPErrorBecomesAPlainMessage(index: Int) async {
        let (status, body, expected) = Self.httpCases[index]
        let openAI = provider(.init(status: status, chunks: [Data(body.utf8)]))
        let error = await failure(of: openAI.send(conversation, tools: []))
        #expect(error as? AssistantError == expected)
        // The server's own text (which can quote part of the key) never reaches the Operator.
        let shown = (error as? AssistantError)?.message ?? ""
        #expect(!shown.contains("sk-") && !shown.contains("Incorrect"))
        #expect(!String(describing: error as Any).contains(testKey))
    }

    @Test func plainMessagesForEveryError() {
        #expect(AssistantError.noKey.message.contains("API key"))
        #expect(AssistantError.offline.message.contains("No internet"))
        #expect(AssistantError.offline.message.contains("travel router"))
        #expect(AssistantError.unauthorized.message.contains("refused"))
        #expect(AssistantError.rateLimited(outOfCredit: false).message.contains("Too many requests"))
        #expect(AssistantError.rateLimited(outOfCredit: true).message.contains("out of credit"))
        #expect(AssistantError.invalidModel("gpt-nope").message.contains("\"gpt-nope\""))
        #expect(AssistantError.timeout.message.contains("too long"))
    }

    @Test(arguments: [URLError.Code.notConnectedToInternet, .cannotFindHost, .networkConnectionLost, .dnsLookupFailed])
    func noNetworkIsOffline(code: URLError.Code) async {
        let openAI = provider(.init(error: URLError(code)))
        #expect(await failure(of: openAI.send(conversation, tools: [])) as? AssistantError == .offline)
    }

    @Test func aTimeoutIsItsOwnMessage() async {
        let openAI = provider(.init(error: URLError(.timedOut)))
        #expect(await failure(of: openAI.send(conversation, tools: [])) as? AssistantError == .timeout)
        await #expect(throws: AssistantError.timeout) { try await openAI.checkKey() }
    }

    @Test func aStreamedFailureIsMapped() async {
        let openAI = provider(.init(chunks: sse([
            #"{"type":"response.failed","response":{"error":{"code":"model_not_found","message":"no such model"}}}"#,
        ])))
        #expect(await failure(of: openAI.send(conversation, tools: [])) as? AssistantError == .invalidModel("chat-model-from-settings"))
    }

    // MARK: Image input

    @Test func anImageInputIsSentAsAnInputImageWithABase64DataURL() async throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
        let jpeg = Data([0xFF, 0xD8, 0xFF, 4, 5, 6])
        let withImages = AssistantConversation(systemPrompt: "Advise on the logo.", messages: [
            .userContent([.text("The Event."), .text("Image 1: the logo."), .image(.png(png)), .text("Image 2: a photo."), .image(.jpeg(jpeg))]),
        ])
        let openAI = provider(.init(chunks: sse([#"{"type":"response.completed","response":{}}"#])))
        _ = try await collect(openAI.send(withImages, tools: [LogoTreatmentTool.definition]))

        let request = try #require(StubURLProtocol.recorded.first)
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(request.httpBody))
        guard case let .array(input) = body["input"] else { Issue.record("no input"); return }
        #expect(input.count == 1)
        #expect(input[0]["role"] == .string("user"))
        #expect(input[0]["content"] == .array([
            .object(["type": .string("input_text"), "text": .string("The Event.")]),
            .object(["type": .string("input_text"), "text": .string("Image 1: the logo.")]),
            .object(["type": .string("input_image"), "image_url": .string("data:image/png;base64,\(png.base64EncodedString())"),
                     "detail": .string("auto")]),
            .object(["type": .string("input_text"), "text": .string("Image 2: a photo.")]),
            .object(["type": .string("input_image"), "image_url": .string("data:image/jpeg;base64,\(jpeg.base64EncodedString())"),
                     "detail": .string("auto")]),
        ]))
        // The Logo lab's tool goes strict.
        guard case let .array(tools) = body["tools"] else { Issue.record("no tools"); return }
        #expect(tools.first?["name"] == .string("suggest_logo_treatment"))
        #expect(tools.first?["strict"] == .bool(true))
    }

    @Test func aModelThatCantSeeImagesGetsItsOwnMessage() async {
        let withImages = AssistantConversation(systemPrompt: "x", messages: [.userContent([.text("Look"), .image(.png(Data([1])))])])
        let body = #"{"error":{"message":"Invalid content type. image_url is only supported by certain models.","type":"invalid_request_error","param":"input","code":null}}"#
        let openAI = provider(.init(status: 400, chunks: [Data(body.utf8)]))
        let error = await failure(of: openAI.send(withImages, tools: []))
        #expect(error as? AssistantError == .imagesUnsupported("chat-model-from-settings"))
        #expect(AssistantError.imagesUnsupported("gpt-x").message.contains("can't see images"))
        // The same 400 to a request without images stays a plain server error.
        let textOnly = provider(.init(status: 400, chunks: [Data(body.utf8)]))
        #expect(await failure(of: textOnly.send(conversation, tools: [])) as? AssistantError == .server(status: 400))
    }

    // MARK: Key test and images

    @Test func testKeyAsksForTheChatModelThenTheImageModel() async throws {
        let openAI = provider(.init(chunks: [Data(#"{"id":"some-model","object":"model"}"#.utf8)]))
        try await openAI.checkKey()
        let requests = StubURLProtocol.recorded
        #expect(requests.map { $0.url?.absoluteString } == [
            "https://api.openai.com/v1/models/chat-model-from-settings",
            "https://api.openai.com/v1/models/image-model-from-settings",
        ])
        for request in requests {
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(testKey)")
        }
    }

    @Test func theModelListIsDecoded() async throws {
        let json = #"{"object":"list","data":[{"id":"gpt-6","object":"model","created":1770000000,"owned_by":"openai"},{"id":"gpt-image-2","object":"model"}]}"#
        let openAI = provider(.init(chunks: [Data(json.utf8)]))
        let models = try await openAI.listModels()
        #expect(models == [AssistantModelInfo(id: "gpt-6", created: Date(timeIntervalSince1970: 1_770_000_000)),
                           AssistantModelInfo(id: "gpt-image-2", created: nil)])
        let request = try #require(StubURLProtocol.recorded.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/models")
    }

    @Test func theModelListMapsErrors() async {
        let refused = provider(.init(status: 401, chunks: [Data(#"{"error":{"code":"invalid_api_key"}}"#.utf8)]))
        await #expect(throws: AssistantError.unauthorized) { _ = try await refused.listModels() }
        let offline = provider(.init(error: URLError(.notConnectedToInternet)))
        await #expect(throws: AssistantError.offline) { _ = try await offline.listModels() }
        let garbled = provider(.init(chunks: [Data("not json".utf8)]))
        await #expect(throws: AssistantError.badResponse) { _ = try await garbled.listModels() }
        let noKey = provider(.init(), key: nil)
        await #expect(throws: AssistantError.noKey) { _ = try await noKey.listModels() }
    }

    @Test func testKeyReportsAWrongModelName() async {
        let openAI = provider(.init(status: 404, chunks: [Data(#"{"error":{"code":"model_not_found","message":"x"}}"#.utf8)]))
        await #expect(throws: AssistantError.invalidModel("chat-model-from-settings")) { try await openAI.checkKey() }
    }

    @Test func anImageIsRequestedWithTheImageModelAndDecoded() async throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        let json = #"{"created":1,"data":[{"b64_json":"\#(png.base64EncodedString())"}]}"#
        let openAI = provider(.init(chunks: [Data(json.utf8)]))
        let image = try await openAI.generateImage(prompt: "Gold confetti", size: .portrait, transparent: true)
        #expect(image == png)

        let request = try #require(StubURLProtocol.recorded.first)
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/images/generations")
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(request.httpBody))
        #expect(body["model"] == .string("image-model-from-settings"))
        #expect(body["size"] == .string("1024x1536"))
        #expect(body["background"] == .string("transparent"))
        #expect(body["output_format"] == .string("png"))
        #expect(body["prompt"] == .string("Gold confetti"))
    }

    @Test func anImageErrorIsMapped() async {
        let openAI = provider(.init(status: 401, chunks: [Data(#"{"error":{"code":"invalid_api_key"}}"#.utf8)]))
        await #expect(throws: AssistantError.unauthorized) {
            _ = try await openAI.generateImage(prompt: "x", size: .square, transparent: false)
        }
    }
}

struct AssistantKeyTests {
    @Test func saveReplaceAndRemove() {
        let key = AssistantKey(store: InMemorySecretStore())
        #expect(!key.isSaved)
        #expect(key.save("  sk-first \n"))
        #expect(key.value == "sk-first")
        #expect(key.save("sk-second"))
        #expect(key.value == "sk-second")
        key.remove()
        #expect(key.value == nil)
        #expect(!key.isSaved)
    }

    @Test func aBlankKeyIsNotSaved() {
        let key = AssistantKey(store: InMemorySecretStore())
        #expect(!key.save("   "))
        #expect(!key.isSaved)
    }

    @Test func theKeychainItemIsTheAssistantsOwn() {
        // The booth's item; a test run uses the sandbox's (TestSandboxTests).
        #expect(BoothStorage.booth.keychainService("assistant") == "com.example.photobooth.assistant")
        #expect(AssistantKey.service == KioskLaunch.storage.keychainService("assistant"))
        #expect(KeychainSecretStore(service: AssistantKey.service).service != KeychainSecretStore().service)
    }

    @MainActor
    @Test func nothingLandsInUserDefaults() throws {
        let suite = "assistant-key-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AssistantSettings(defaults: defaults)
        let key = AssistantKey(store: InMemorySecretStore())
        key.save(testKey)
        settings.chatModel = "my-chat"
        settings.imageModel = "my-image"
        key.save("sk-replaced")
        key.remove()

        let everything = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("assistant") }
        #expect(Set(everything.keys) == ["assistant.chatModel", "assistant.imageModel"])
        let standard = UserDefaults.standard.dictionaryRepresentation()
        for (_, value) in everything.merging(standard, uniquingKeysWith: { a, _ in a }) {
            let text = "\(value)"
            #expect(!text.contains(testKey) && !text.contains("sk-replaced"))
        }
    }
}

@MainActor
struct AssistantSettingsTests {
    private func fresh() -> (AssistantSettings, UserDefaults) {
        let defaults = UserDefaults(suiteName: "assistant-settings-\(UUID().uuidString)")!
        return (AssistantSettings(defaults: defaults), defaults)
    }

    @Test func defaultsComeFromTheSettingsType() {
        let (settings, _) = fresh()
        #expect(settings.models == AssistantModels(chat: AssistantSettings.defaultChatModel, image: AssistantSettings.defaultImageModel))
        #expect(settings.isDefault)
    }

    @Test func changesPersistAndResetRestoresTheDefaults() {
        let (settings, defaults) = fresh()
        settings.chatModel = "other-chat"
        settings.imageModel = "  other-image "
        #expect(AssistantSettings(defaults: defaults).chatModel == "other-chat")
        #expect(settings.models.image == "other-image")
        settings.reset()
        #expect(settings.isDefault)
        #expect(defaults.string(forKey: "assistant.chatModel") == nil)
    }

    @Test func aBlankNameFallsBackToTheDefault() {
        let (settings, _) = fresh()
        settings.chatModel = "   "
        #expect(settings.models.chat == AssistantSettings.defaultChatModel)
    }
}

struct AssistantModelCatalogTests {
    private let account: [AssistantModelInfo] = [
        .init(id: "gpt-5", created: Date(timeIntervalSince1970: 100)),
        .init(id: "gpt-6", created: Date(timeIntervalSince1970: 300)),
        .init(id: "gpt-6-2026-08-01", created: Date(timeIntervalSince1970: 301)),
        .init(id: "o5-mini", created: Date(timeIntervalSince1970: 200)),
        .init(id: "gpt-image-2", created: Date(timeIntervalSince1970: 250)),
        .init(id: "chatgpt-image-latest", created: nil),
        .init(id: "dall-e-3", created: Date(timeIntervalSince1970: 50)),
        .init(id: "gpt-realtime", created: Date(timeIntervalSince1970: 400)),
        .init(id: "gpt-4o-mini-tts", created: Date(timeIntervalSince1970: 400)),
        .init(id: "gpt-4o-transcribe", created: Date(timeIntervalSince1970: 400)),
        .init(id: "text-embedding-3-large", created: Date(timeIntervalSince1970: 400)),
        .init(id: "omni-moderation-latest", created: Date(timeIntervalSince1970: 400)),
        .init(id: "whisper-1", created: Date(timeIntervalSince1970: 400)),
    ]

    @Test func chatOffersTheDefaultThenTextModelsNewestFirst() {
        #expect(AssistantModelCatalog.options(.chat, from: account, current: "")
            == [AssistantSettings.defaultChatModel, "gpt-6", "o5-mini", "gpt-5"])
    }

    @Test func imageOffersOnlyModelsThatTakeTheImageRequest() {
        #expect(AssistantModelCatalog.options(.image, from: account, current: "  ")
            == [AssistantSettings.defaultImageModel, "gpt-image-2", "chatgpt-image-latest"])
    }

    @Test func aSavedChoiceTheListLacksIsKept() {
        #expect(AssistantModelCatalog.options(.chat, from: [], current: " my-fine-tune ")
            == [AssistantSettings.defaultChatModel, "my-fine-tune"])
        #expect(AssistantModelCatalog.options(.chat, from: account, current: "gpt-5") .filter { $0 == "gpt-5" }.count == 1)
    }

    @Test func snapshotsAreLeftToCustom() {
        #expect(AssistantModelCatalog.isSnapshot("gpt-6-2026-08-01"))
        #expect(!AssistantModelCatalog.isSnapshot("gpt-6"))
    }
}

struct FakeAssistantProviderTests {
    @Test func playsItsScriptAndRecordsWhatWasSent() async throws {
        let fake = FakeAssistantProvider(replies: [
            .text("Hi ", "there"),
            .toolCall("create_layout", arguments: "{}", id: "call_1"),
            .failure(.rateLimited(outOfCredit: false)),
        ])
        #expect(try await collect(fake.send(conversation, tools: [])) == [.textDelta("Hi "), .textDelta("there"), .done])
        #expect(try await collect(fake.send(conversation, tools: [layoutTool]))
            == [.toolCall(AssistantToolCall(id: "call_1", name: "create_layout", arguments: "{}")), .done])
        #expect(await failure(of: fake.send(conversation, tools: [])) as? AssistantError == .rateLimited(outOfCredit: false))
        #expect(fake.sent.count == 3)
        #expect(fake.sent[1].tools == [layoutTool])
    }

    @Test func scriptsImagesAndTheKeyCheck() async throws {
        let fake = FakeAssistantProvider(images: [.success(Data([1])), .failure(.timeout)], keyCheck: .unauthorized)
        #expect(try await fake.generateImage(prompt: "a", size: .square, transparent: false) == Data([1]))
        await #expect(throws: AssistantError.timeout) { _ = try await fake.generateImage(prompt: "b", size: .square, transparent: true) }
        await #expect(throws: AssistantError.unauthorized) { try await fake.checkKey() }
        #expect(fake.imagePrompts.map(\.prompt) == ["a", "b"])
    }
}
