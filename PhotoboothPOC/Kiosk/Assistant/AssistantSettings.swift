import Foundation
import Observation

/// The assistant's API key, in the Keychain only: never UserDefaults, an Event, an export or a log.
/// Reading it needs no PIN; entering or removing it happens in Operator Mode.
struct AssistantKey: Sendable {
    /// `com.example.photobooth.assistant`, or the test sandbox's (`KioskLaunch.storage`).
    static let service = KioskLaunch.storage.keychainService("assistant")
    static let account = "openai"

    var store: SecretStore = KeychainSecretStore(service: AssistantKey.service)

    var value: String? {
        store.read(Self.account).flatMap { String(data: $0, encoding: .utf8) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    var isSaved: Bool { value != nil }

    /// Saves (or replaces) the key, trimmed. False when it's blank or the Keychain refused it.
    @discardableResult
    func save(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return store.write(Data(trimmed.utf8), for: Self.account)
    }

    func remove() { store.delete(Self.account) }
}

/// The chat and image model names. Plain settings in UserDefaults (they are not secret), with
/// defaults chosen from OpenAI's docs on 2026-10-14.
@Observable
@MainActor
final class AssistantSettings {
    nonisolated static let defaultChatModel = "gpt-6.1-sol"
    nonisolated static let defaultImageModel = "gpt-image-2.5-flare"

    private static let chatKey = "assistant.chatModel"
    private static let imageKey = "assistant.imageModel"

    @ObservationIgnored private let defaults: UserDefaults

    var chatModel: String { didSet { save(chatModel, Self.chatKey, Self.defaultChatModel) } }
    var imageModel: String { didSet { save(imageModel, Self.imageKey, Self.defaultImageModel) } }

    init(defaults: UserDefaults = KioskLaunch.storage.defaults) {
        self.defaults = defaults
        chatModel = defaults.string(forKey: Self.chatKey) ?? Self.defaultChatModel
        imageModel = defaults.string(forKey: Self.imageKey) ?? Self.defaultImageModel
    }

    var isDefault: Bool { chatModel == Self.defaultChatModel && imageModel == Self.defaultImageModel }

    func reset() {
        chatModel = Self.defaultChatModel
        imageModel = Self.defaultImageModel
    }

    /// The names a request uses: trimmed, and the default when left blank.
    nonisolated static func resolved(_ name: String, default fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    var models: AssistantModels {
        AssistantModels(chat: Self.resolved(chatModel, default: Self.defaultChatModel),
                        image: Self.resolved(imageModel, default: Self.defaultImageModel))
    }

    private func save(_ value: String, _ key: String, _ fallback: String) {
        if value == fallback { defaults.removeObject(forKey: key) } else { defaults.set(value, forKey: key) }
    }
}

/// The model names one request uses, read from `AssistantSettings` when the request is made.
struct AssistantModels: Hashable, Sendable {
    var chat: String
    var image: String
}

/// Sorts a provider's model list into what the settings' pickers offer. A list can hold embeddings,
/// speech, moderation and dated snapshots too: only names that fit the request are kept, newest
/// first, with the default always there. "Custom…" in the picker covers anything filtered out.
enum AssistantModelCatalog {
    enum Kind: Sendable { case chat, image }

    /// Never chat models: these take or make audio, embeddings or moderation, not text replies.
    private static let notChat = ["image", "audio", "realtime", "tts", "transcribe", "whisper", "embedding",
                                  "moderation", "dall-e", "davinci", "babbage", "search", "instruct", "computer-use"]

    static func fits(_ id: String, _ kind: Kind) -> Bool {
        let name = id.lowercased()
        switch kind {
        case .image:
            // The image request asks for `background` and `output_format`, which DALL·E doesn't take.
            return name.contains("image") && !name.hasPrefix("dall-e")
        case .chat:
            let family = name.hasPrefix("gpt-") || name.hasPrefix("chatgpt-") || name.range(of: #"^o\d"#, options: .regularExpression) != nil
            return family && !notChat.contains { name.contains($0) }
        }
    }

    /// A dated snapshot such as `gpt-6-2026-08-01`: the alias without the date is listed instead.
    static func isSnapshot(_ id: String) -> Bool {
        id.range(of: #"-\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
    }

    /// The picker's names for `kind`: the default first, then the account's newest first.
    /// `current` is kept when the list doesn't have it, so a saved choice never disappears.
    static func options(_ kind: Kind, from models: [AssistantModelInfo], current: String) -> [String] {
        let fallback = kind == .chat ? AssistantSettings.defaultChatModel : AssistantSettings.defaultImageModel
        let listed = models
            .filter { fits($0.id, kind) && !isSnapshot($0.id) }
            .sorted { ($0.created ?? .distantPast, $1.id) > ($1.created ?? .distantPast, $0.id) }
            .map(\.id)
        var names = [fallback]
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        for name in listed + [trimmed] where !name.isEmpty && !names.contains(name) { names.append(name) }
        return names
    }
}
