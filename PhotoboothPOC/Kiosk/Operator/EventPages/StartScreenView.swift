import SwiftUI

/// This Event → Start screen: what guests can start, and what the screen shows between them.
struct StartScreenView: View {
    @Environment(EventStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Picker("Start button", selection: primarySession) {
                    ForEach(SessionPreset.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .accessibilityIdentifier("primarySession")
            } header: {
                Text("Start button")
            } footer: {
                Text("The big one-tap button on the start screen. One tap and the countdown begins."
                     + (store.event.primarySession.setupNote.map { " \(store.event.primarySession.displayName): \($0)" } ?? ""))
            }

            Section {
                ForEach(SessionPreset.allCases.filter { $0 != store.event.primarySession }, id: \.self) { preset in
                    Toggle(isOn: extra(preset)) {
                        Text(preset.displayName)
                        if let note = preset.setupNote { Text(note) }
                    }
                    .accessibilityIdentifier("also-\(preset.rawValue)")
                }
            } header: {
                Text("Also offer")
            } footer: {
                Text("Smaller buttons next to it. Message is hidden when this device can't record video.")
            }

            if store.event.isProtected {
                HiddenSettingsNote(text: "A Protected Event's start screen never shows recent photos.")
            } else {
                Section {
                    Toggle("Show recent photos on the start screen", isOn: $store.event.showRecentOnStart)
                        .accessibilityIdentifier("showRecentOnStart")
                    Toggle("Showcase when idle", isOn: $store.event.showcaseWhenIdle)
                        .disabled(!store.event.showRecentOnStart)
                        .accessibilityIdentifier("showcaseWhenIdle")
                } header: {
                    Text("When idle")
                } footer: {
                    Text("A small card cycles through this Event's latest photos and GIFs. After a minute with no one nearby they fill the screen; a touch brings the live view back.")
                }
            }

            EventSaveErrorSection()
        }
        .guestPreview(.startScreen)
        .navigationTitle("Start screen")
    }

    private var primarySession: Binding<SessionPreset> {
        Binding(get: { store.event.primarySession }, set: { store.setPrimarySession($0) })
    }

    private func extra(_ preset: SessionPreset) -> Binding<Bool> {
        Binding(get: { store.event.extraSessions.contains(preset) }, set: { store.setExtraSession(preset, enabled: $0) })
    }
}
