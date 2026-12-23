import SwiftUI

/// This Event → Session: what happens once a guest has started.
struct SessionSettingsView: View {
    @Environment(EventStore.self) private var store
    @Environment(KioskRouter.self) private var router
    @FocusState private var editingPrompt: Bool

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Stepper(value: $store.event.firstShotCountdown, in: 1...10) {
                    LabeledContent("First Shot", value: "\(store.event.firstShotCountdown) s")
                }
                Stepper(value: $store.event.betweenShotsCountdown, in: 1...10) {
                    LabeledContent("Between Shots", value: "\(store.event.betweenShotsCountdown) s")
                }
                Toggle("Countdown sounds", isOn: $store.event.countdownSounds)
                Toggle("Pose hints", isOn: $store.event.poseHints)
                    .accessibilityIdentifier("poseHints")
            } header: {
                Text("Countdown")
            } footer: {
                Text("A tick each second and a shutter sound, so guests who aren't watching the screen still know when. Pose hints show a little animated figure to copy (a dance for GIFs) until the last second of each countdown.")
            }

            Section {
                Picker("Show for", selection: $store.event.reviewSeconds) {
                    ForEach(Event.reviewSecondsChoices, id: \.self) { Text("\($0) s").tag($0) }
                }
                .accessibilityIdentifier("reviewSeconds")
                Toggle("Allow retake", isOn: $store.event.allowRetake)
                    .accessibilityIdentifier("allowRetake")
            } header: {
                Text("Review")
            } footer: {
                Text("How long a Photo or GIF Review stays up before moving on by itself. Tapping the screen gives guests more time, and Done finishes right away.")
            }

            if store.event.settingsVisibility.nonstop { nonstopSection }

            if store.event.settingsVisibility.message {
                Section {
                    TextField("Prompt", text: guestbookPrompt,
                              prompt: Text(Event.defaultGuestbookPrompt(for: store.event.name)))
                        .focused($editingPrompt)
                        .accessibilityIdentifier("guestbookPrompt")
                    Toggle("Sound on playback", isOn: $store.event.playbackSound)
                        .accessibilityIdentifier("playbackSound")
                } header: {
                    Text("Message")
                } footer: {
                    Text("Off by default: party rooms are loud. The message is always recorded with sound.")
                }
            }

            JumpScareSection()

            if let hiddenNote { HiddenSettingsNote(text: hiddenNote) }
            EventSaveErrorSection()
        }
        .guestPreview(.session)
        .navigationTitle("Session")
        .operatorIdleHold(editingPrompt)
        .onChange(of: store.event.customGuestbookPrompt) { _, _ in router.noteActivity() }
    }

    private var hiddenNote: String? {
        let hidden = [store.event.settingsVisibility.nonstop ? nil : "Nonstop", store.event.settingsVisibility.message ? nil : "Message"]
            .compactMap { $0 }
        guard !hidden.isEmpty else { return nil }
        return "\(hidden.joined(separator: " and ")) settings appear here when guests are offered \(hidden.count == 1 ? "it" : "them") (Start screen)."
    }

    /// Empty text means "use the default prompt", which follows renames.
    private var guestbookPrompt: Binding<String> {
        Binding(
            get: { store.event.customGuestbookPrompt ?? "" },
            set: { store.event.customGuestbookPrompt = $0.isEmpty ? nil : $0 }
        )
    }

    /// Nonstop's pace: how long each photo shows, and how often it asks "Still going?".
    private var nonstopSection: some View {
        @Bindable var store = store
        return Section {
            Picker("Photo preview", selection: $store.event.nonstopReviewSeconds) {
                Text("Off").tag(0)
                ForEach([1, 3, 5, 10], id: \.self) { Text("\($0) s").tag($0) }
            }
            .accessibilityIdentifier("nonstopReviewSeconds")
            Picker("Ask \"Still going?\"", selection: $store.event.nonstopCheckInEvery) {
                Text("Never").tag(0)
                ForEach([5, 10, 20, 50], id: \.self) { Text("Every \($0) photos").tag($0) }
            }
            .accessibilityIdentifier("nonstopCheckInEvery")
        } header: {
            Text("Nonstop")
        } footer: {
            Text("The first photo counts down from First Shot; every one after it from Between Shots. With the preview off, the next countdown starts right after each photo. \"Still going?\" shows after that many photos with no touch, and the run ends unless someone taps or gives a thumbs-up. With it set to Never, the run goes until someone taps Start over or Done.")
        }
    }
}
