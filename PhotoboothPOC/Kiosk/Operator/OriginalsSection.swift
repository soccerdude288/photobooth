import SwiftUI

/// Event setup's Keep original Shots: on or off, and the size kept (`Event.keepOriginals`).
struct OriginalsSection: View {
    @Environment(EventStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            Toggle("Keep original Shots", isOn: $store.event.keepOriginals)
                .accessibilityIdentifier("keepOriginals")
            if store.event.keepOriginals {
                Picker("Size", selection: $store.event.originalsSize) {
                    ForEach(OriginalsSize.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("originalsSize")
                Text(store.event.originalsSize.explanation)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("originalsSizeExplanation")
            }
        } header: {
            Text("Original Shots")
        } footer: {
            Text(store.event.isProtected
                 ? "Each photo of a Session is kept beside its print, encrypted like the rest. The camera's memory card keeps every photo at full size, unencrypted."
                 : "Each photo of a Session is kept beside its print, for the client. The camera's memory card keeps every photo at full size too.")
        }
    }
}
