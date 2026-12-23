import SwiftUI

/// Event setup's Jump scare: how often a Photo Session ends in one (`Event.jumpScare`).
struct JumpScareSection: View {
    @Environment(EventStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            Picker("Jump scare", selection: $store.event.jumpScare) {
                ForEach(JumpScare.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .accessibilityIdentifier("jumpScare")
        } header: {
            Text("Jump scare")
        } footer: {
            Text("Plays a scare just before the last photo of a Session.")
        }
    }
}
