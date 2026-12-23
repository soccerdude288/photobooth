import SwiftUI

struct SaveErrorHistoryView: View {
    @Environment(EventStore.self) private var store

    var body: some View {
        List {
            if let error = store.saveErrors.persistenceError {
                Section("History storage needs attention") {
                    Text(error).foregroundStyle(.red)
                    Button("Retry saving history") { store.saveErrors.retryPersistence() }
                        .accessibilityIdentifier("retrySaveErrorHistory")
                }
            }
            Section {
                Text("Acknowledging an error keeps it in this history. It does not retry the failed work. Use Recovery to inspect rescued media.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if store.saveErrors.entries.isEmpty {
                Text("No save errors recorded").foregroundStyle(.secondary)
            } else {
                ForEach(store.saveErrors.entries.reversed()) { entry in
                    Section {
                        Text(entry.message).textSelection(.enabled)
                        if let name = entry.eventName { Text("Event: \(name)").foregroundStyle(.secondary) }
                        Text(entry.occurredAt, format: .dateTime.month().day().hour().minute().second())
                            .font(.footnote).foregroundStyle(.secondary)
                        if let acknowledged = entry.acknowledgedAt {
                            Text("Acknowledged \(acknowledged.formatted(date: .abbreviated, time: .shortened))")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Button("Acknowledge error") { store.saveErrors.acknowledge(entry.id) }
                        }
                    } header: { Text(entry.operation) }
                }
            }
        }
        .navigationTitle("Save error history")
        .compactBackToBooth()
        .accessibilityIdentifier("screen.SaveErrorHistory")
    }
}
