import SwiftUI

/// The assistant's shared key, settings, provider and connection. `-screen` previews and
/// `-fakeAssistant` get an in-memory key, a throwaway defaults suite and the fake provider, so UI
/// tests never touch the Keychain or network.
@MainActor
enum AssistantServices {
    private static var isFake: Bool { KioskLaunch.screen != nil || KioskLaunch.fakeAssistant != nil }

    static let key: AssistantKey = {
        guard isFake else { return AssistantKey() }
        let key = AssistantKey(store: InMemorySecretStore())
        // A placeholder only the fake provider ever sees: never a real key.
        if let mode = KioskLaunch.fakeAssistant, mode != .noKey { key.save("fake-assistant-placeholder") }
        return key
    }()

    static let settings: AssistantSettings = {
        guard isFake else { return AssistantSettings() }
        let suite = KioskLaunch.storage.suiteName("com.example.photobooth.preview.assistant")
        UserDefaults().removePersistentDomain(forName: suite)
        return AssistantSettings(defaults: UserDefaults(suiteName: suite) ?? KioskLaunch.storage.defaults)
    }()

    static let provider: AssistantProvider = {
        if KioskLaunch.fakeAssistant != nil { return FakeAssistantProvider.designDemo() }
        if KioskLaunch.screen != nil { return FakeAssistantProvider() }
        let current = Self.settings
        return OpenAIProvider(key: key, models: { await current.models })
    }()

    /// Whether this device has a network path. Fixed under `-fakeAssistant`, so tests don't depend
    /// on the Mac's own connection.
    static let connectivity: AssistantConnectivity = {
        if let mode = KioskLaunch.fakeAssistant { return AssistantConnectivity(fixedOnline: mode != .offline) }
        return .live()
    }()
}

/// Operator Mode → AI assistant: the API key, a key test and the model pickers. The assistant itself
/// (Design with AI) is used at home, online, and never during a Session.
struct AssistantSettingsView: View {
    @Environment(KioskRouter.self) private var router
    @State private var settings = AssistantServices.settings
    @State private var keySaved = AssistantServices.key.isSaved
    @State private var keyDraft = ""
    @State private var keyFailed = false
    @State private var confirmingRemove = false
    @State private var test: KeyTest = .idle
    @State private var catalog: Catalog = .idle

    /// The key's model list, for the pickers. Without one they offer the defaults and Custom….
    private enum Catalog: Equatable {
        case idle, loading
        case loaded([AssistantModelInfo])
        case failed(String)

        var models: [AssistantModelInfo] {
            if case let .loaded(models) = self { return models }
            return []
        }
    }

    private enum KeyTest: Equatable {
        case idle, running, passed
        case failed(String)
    }

    var body: some View {
        Form {
            Section {
                if keySaved {
                    LabeledContent("API key", value: "Saved")
                        .accessibilityIdentifier("assistant.keyStatus")
                    Button {
                        runTest()
                    } label: {
                        HStack {
                            Text("Test key")
                            if test == .running { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(test == .running)
                    .accessibilityIdentifier("assistant.testKey")
                    testResult
                    Button("Remove key", role: .destructive) { confirmingRemove = true }
                        .accessibilityIdentifier("assistant.removeKey")
                } else {
                    SecureField("Paste your OpenAI API key", text: $keyDraft)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.done)
                        .onSubmit(saveKey)
                        .accessibilityIdentifier("assistant.keyField")
                    Button("Save key", action: saveKey)
                        .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("assistant.saveKey")
                    if keyFailed {
                        Text("The key couldn't be saved to the Keychain. Try again.").foregroundStyle(.red)
                    }
                }
            } header: {
                Text("OpenAI API key")
            } footer: {
                Text("Kept in this device's Keychain only: never in an Event, an export or a log. Each request is charged to this key's account.")
            }

            Section {
                ModelPicker(title: "Chat model", name: $settings.chatModel, fallback: AssistantSettings.defaultChatModel,
                            options: AssistantModelCatalog.options(.chat, from: catalog.models, current: settings.chatModel),
                            id: "assistant.chatModel")
                ModelPicker(title: "Image model", name: $settings.imageModel, fallback: AssistantSettings.defaultImageModel,
                            options: AssistantModelCatalog.options(.image, from: catalog.models, current: settings.imageModel),
                            id: "assistant.imageModel")
                Button("Reset to defaults") { settings.reset(); test = .idle }
                    .disabled(settings.isDefault)
                    .accessibilityIdentifier("assistant.resetModels")
            } header: {
                HStack {
                    Text("Models")
                    if catalog == .loading { Spacer(); ProgressView() }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    catalogNote
                    Text("Defaults: \(AssistantSettings.defaultChatModel) for chat, \(AssistantSettings.defaultImageModel) for images. Test key checks both models.")
                }
            }

            Section {
                Label("Needs internet. The booth's travel router has none, so use the assistant at home or on another network. It is never used during a Session.",
                      systemImage: "wifi")
                    .accessibilityIdentifier("assistant.onlineNote")
            }
        }
        .navigationTitle("AI assistant")
        .task(id: keySaved) { await loadCatalog() }
        .refreshable { await loadCatalog() }
        .confirmationDialog("Remove the API key from this device?", isPresented: $confirmingRemove, titleVisibility: .visible) {
            Button("Remove key", role: .destructive) {
                AssistantServices.key.remove()
                keySaved = false
                test = .idle
            }
            .accessibilityIdentifier("assistant.confirmRemoveKey")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.AIAssistant")
    }

    @ViewBuilder
    private var testResult: some View {
        switch test {
        case .idle, .running: EmptyView()
        case .passed:
            Label("The key works with \(settings.models.chat).", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityIdentifier("assistant.testResult")
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .accessibilityIdentifier("assistant.testResult")
        }
    }

    @ViewBuilder
    private var catalogNote: some View {
        switch catalog {
        case .idle, .loading:
            Text(keySaved ? "Loading the models this key can use…" : "Save a key to choose from the models it can use.")
        case .loaded:
            Text("Showing the models this key can use, newest first. Pull down to refresh.")
                .accessibilityIdentifier("assistant.modelsLoaded")
        case let .failed(message):
            Text("Couldn't load this key's models: \(message) Choose Custom… to type a name.")
                .accessibilityIdentifier("assistant.modelsFailed")
        }
    }

    private func loadCatalog() async {
        guard keySaved else { catalog = .idle; return }
        catalog = .loading
        do {
            catalog = .loaded(try await AssistantServices.provider.listModels())
        } catch let error as AssistantError {
            catalog = .failed(error.message)
        } catch {
            catalog = .idle
        }
    }

    private func saveKey() {
        router.noteActivity()
        guard !keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        keyFailed = !AssistantServices.key.save(keyDraft)
        keyDraft = ""
        keySaved = AssistantServices.key.isSaved
        test = .idle
    }

    private func runTest() {
        router.noteActivity()
        test = .running
        Task {
            do {
                try await AssistantServices.provider.checkKey()
                test = .passed
            } catch let error as AssistantError {
                test = .failed(error.message)
            } catch {
                test = .idle
            }
        }
    }
}

/// One model setting: a menu of `options`, then "Custom…" for a name the list doesn't have, which
/// shows a text field. `name` is the setting itself; a blank custom name means the default.
private struct ModelPicker: View {
    let title: String
    @Binding var name: String
    let fallback: String
    let options: [String]
    let id: String
    @State private var typing = false

    private static let customTag = "\u{0}custom"

    private var selection: Binding<String> {
        Binding {
            typing ? Self.customTag : AssistantSettings.resolved(name, default: fallback)
        } set: { choice in
            if choice == Self.customTag {
                typing = true
            } else {
                typing = false
                name = choice
            }
        }
    }

    var body: some View {
        Picker(title, selection: selection) {
            ForEach(options, id: \.self) { option in
                Text(option == fallback ? "\(option) (default)" : option).tag(option)
            }
            Text("Custom…").tag(Self.customTag)
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier(id)
        if typing {
            TextField(fallback, text: $name)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.done)
                .onSubmit { typing = false }
                .accessibilityIdentifier("\(id).custom")
        }
    }
}
