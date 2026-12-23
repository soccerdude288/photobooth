import Foundation
import Testing
@testable import PhotoboothPOC

// Design with AI's conversation. No test here reaches the network: providers are
// `FakeAssistantProvider`, a provider that waits to be cancelled, or an `OpenAIProvider` whose
// session only knows `RecordingURLProtocol`.

/// A provider whose reply never comes: it waits until the request is cancelled (Stop).
private final class WaitingProvider: AssistantProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests = 0
    var requests: Int { lock.withLock { _requests } }

    func send(_ conversation: AssistantConversation, tools: [AssistantTool]) -> AsyncThrowingStream<AssistantEvent, Error> {
        lock.withLock { _requests += 1 }
        return AsyncThrowingStream { continuation in
            continuation.yield(.textDelta("Thinking about "))
            // Never finishes on its own; cancelling the consuming task ends the stream.
        }
    }

    func generateImage(prompt: String, size: AssistantImageSize, transparent: Bool) async throws -> Data { Data() }
    func checkKey() async throws {}
    func listModels() async throws -> [AssistantModelInfo] { [] }
}

@MainActor
@Suite struct DesignChatTests {
    private func makeChat(_ provider: any AssistantProvider, hasKey: Bool = true, isOnline: Bool = true) -> DesignChat {
        DesignChat(designer: LayoutDesigner(provider: provider, systemPrompt: "Test prompt"), hasKey: hasKey, isOnline: isOnline)
    }

    private func say(_ chat: DesignChat, _ text: String) async {
        chat.draft = text
        guard let task = chat.send() else {
            Issue.record("\"\(text)\" wasn't sent")
            return
        }
        await task.value
    }

    @Test func theDemoScriptAsksThenMakesTwoValidLayouts() async throws {
        // `-fakeAssistant` drives the UI tests with this script, so every Layout in it must pass the
        // validator first time: a repair would eat the next scripted reply.
        let designer = LayoutDesigner(provider: FakeAssistantProvider.designDemo(), systemPrompt: "Test prompt")
        let question = try await designer.send("A garden party")
        #expect(question.outcome == .message)
        #expect(question.text.contains("How many photos"))
        let first = try await designer.send("Three photos, landscape")
        guard case let .layout(layout, _) = first.outcome else { Issue.record("no Layout: \(first.outcome)"); return }
        #expect(layout.name == "Garden party")
        #expect(layout.shotCount == 3)
        let bigger = try await designer.send("Make the photos bigger")
        guard case let .layout(refined, _) = bigger.outcome else { Issue.record("no refined Layout: \(bigger.outcome)"); return }
        #expect(refined.name == "Garden party, bigger photos")
        #expect(refined.slots[0].rect.width > layout.slots[0].rect.width)
        #expect(designer.turnCount == 3)
    }

    @Test func aReplyStreamsInAndALayoutBecomesThePreviewThenARefineReplacesIt() async {
        let chat = makeChat(FakeAssistantProvider.designDemo())
        #expect(chat.lines.map(\.role) == [.assistant])
        #expect(chat.turnCount == 0)

        await say(chat, "A garden party")
        #expect(chat.lines.map(\.role) == [.assistant, .operatorText, .assistant])
        #expect(chat.lines.last?.text.contains("How many photos") == true)
        #expect(chat.layout == nil)
        #expect(chat.turnCount == 1)
        #expect(!chat.isGenerating && chat.streamingText.isEmpty)

        await say(chat, "Three photos, landscape")
        #expect(chat.layout?.name == "Garden party")
        #expect(chat.layout?.isBuiltIn == false)
        #expect(chat.hasUnsavedLayout)
        let firstID = chat.layout?.id

        await say(chat, "Make the photos bigger")
        #expect(chat.layout?.name == "Garden party, bigger photos")
        #expect(chat.layout?.id != firstID)
        #expect(chat.turnCount == 3)
        #expect(chat.lines.contains { $0.role == .notice && $0.text == "New preview: Garden party, bigger photos" })
    }

    @Test func nothingIsSavedUntilTheOperatorSaves() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DesignChat-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LayoutStore(rootURL: root)
        let chat = makeChat(FakeAssistantProvider.designDemo())
        await say(chat, "A garden party")
        await say(chat, "Three photos, landscape")
        #expect(store.saved.isEmpty)
        #expect(!chat.isSaved)

        let layout = try #require(chat.layout)
        try store.save(layout)
        chat.markSaved(layout)
        #expect(chat.isSaved && !chat.hasUnsavedLayout)
        #expect(store.saved.map(\.name) == ["Garden party"])
        #expect(LayoutStore(rootURL: root).saved.map(\.id) == [layout.id])

        // A refine is a new, unsaved Layout; renaming the saved one makes it unsaved again.
        await say(chat, "Make the photos bigger")
        #expect(chat.hasUnsavedLayout)
        #expect(store.saved.count == 1)
    }

    @Test func renamingASavedLayoutMarksItUnsaved() async throws {
        let chat = makeChat(FakeAssistantProvider.designDemo())
        await say(chat, "A garden party")
        await say(chat, "Three photos, landscape")
        chat.markSaved(try #require(chat.layout))
        chat.rename("Jess's garden party")
        #expect(chat.layout?.name == "Jess's garden party")
        #expect(chat.hasUnsavedLayout)
    }

    @Test func withoutAKeyNothingIsSentAndTheReasonIsShown() {
        let fake = FakeAssistantProvider.designDemo()
        let chat = makeChat(fake, hasKey: false)
        #expect(chat.availability == .noKey)
        #expect(chat.availability.reason == AssistantError.noKey.message)
        chat.draft = "A garden party"
        #expect(!chat.canSend)
        #expect(chat.send() == nil)
        #expect(fake.sent.isEmpty)
        #expect(chat.draft == "A garden party")
    }

    @Test func offlineNothingIsSentAndTheReasonIsShown() {
        let fake = FakeAssistantProvider.designDemo()
        let chat = makeChat(fake, isOnline: false)
        #expect(chat.availability == .offline)
        #expect(chat.availability.reason == AssistantError.offline.message)
        chat.draft = "A garden party"
        #expect(chat.send() == nil)
        #expect(fake.sent.isEmpty)

        chat.isOnline = true
        #expect(chat.availability == .ready)
        #expect(chat.canSend)
    }

    @Test func stopCancelsTheRequestAndPutsTheMessageBack() async {
        let provider = WaitingProvider()
        let chat = makeChat(provider)
        chat.draft = "A garden party"
        let task = chat.send()
        #expect(chat.isGenerating)
        #expect(chat.send() == nil, "one request at a time")
        while chat.streamingText.isEmpty { await Task.yield() }
        #expect(chat.streamingText == "Thinking about ")

        chat.stop()
        await task?.value
        #expect(!chat.isGenerating)
        #expect(chat.streamingText.isEmpty)
        #expect(chat.draft == "A garden party")
        #expect(chat.lines.map(\.role) == [.assistant, .notice])
        #expect(chat.lines.last?.text == DesignChat.stoppedNotice)
        #expect(chat.designer.conversation.messages.isEmpty)
        #expect(chat.turnCount == 1)
        #expect(provider.requests == 1)
    }

    @Test func aProviderErrorIsShownInPlainWords() async {
        let fake = FakeAssistantProvider(replies: [.failure(.offline)])
        let chat = makeChat(fake)
        await say(chat, "A garden party")
        #expect(chat.lines.last?.role == .notice)
        #expect(chat.lines.last?.text == AssistantError.offline.message)
        #expect(chat.draft == "A garden party")
        #expect(!chat.lines.contains { $0.role == .operatorText })
    }

    @Test func aDesignerThatGivesUpShowsTheProblems() async {
        let overlapping = """
        {"name": "Clash", "orientation": "landscape", "background_color": "#F4EFE6",
         "slots": [{"rect": {"x": 0.05, "y": 0.06, "width": 0.4, "height": 0.4}, "shot": 0},
                   {"rect": {"x": 0.3, "y": 0.2, "width": 0.4, "height": 0.4}, "shot": 1}]}
        """
        let fake = FakeAssistantProvider(replies: Array(repeating: .toolCall(LayoutTool.name, arguments: overlapping), count: 4))
        let chat = makeChat(fake)
        await say(chat, "Two photos")
        #expect(chat.layout == nil)
        #expect(!chat.problems.isEmpty)
        #expect(chat.lines.last?.text == LayoutDesigner.StopReason.repairsExhausted.message)
        #expect(chat.turnCount == 4)
    }
}

/// Records every request a session makes and answers none of them with data.
final class RecordingURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var count = 0
    static var requests: Int { lock.withLock { count } }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecordingURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.count += 1 }
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

/// The real provider with no key: Design with AI makes no network call.
@MainActor
@Suite(.serialized) struct DesignChatNoKeyNetworkTests {
    @Test func noKeyMeansNoNetworkCall() async {
        let key = AssistantKey(store: InMemorySecretStore())
        let before = RecordingURLProtocol.requests
        let provider = OpenAIProvider(key: key, models: { AssistantModels(chat: "chat", image: "image") },
                                      session: RecordingURLProtocol.session())

        // The screen won't send without a key…
        let chat = DesignChat(designer: LayoutDesigner(provider: provider, systemPrompt: "Test prompt"),
                              hasKey: key.isSaved, isOnline: true)
        chat.draft = "A garden party"
        #expect(chat.availability == .noKey)
        #expect(chat.send() == nil)

        // …and if its idea of the key were stale, the provider still refuses before any request.
        chat.hasKey = true
        await chat.send()?.value
        #expect(chat.lines.last?.text == AssistantError.noKey.message)
        await #expect(throws: AssistantError.noKey) { try await provider.checkKey() }
        await #expect(throws: AssistantError.noKey) {
            _ = try await provider.generateImage(prompt: "x", size: .square, transparent: false)
        }
        #expect(RecordingURLProtocol.requests == before)
    }
}
