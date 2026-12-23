import Foundation
import Observation

/// Operator acknowledgements survive launch, without claiming that failed work was retried.
@Observable
@MainActor
final class SaveErrorHistory {
    struct Entry: Codable, Identifiable, Equatable {
        let id: UUID
        let occurredAt: Date
        let eventID: UUID?
        let eventName: String?
        let operation: String
        let message: String
        var acknowledgedAt: Date?
    }

    private(set) var entries: [Entry] = []
    private(set) var persistenceError: String?
    @ObservationIgnored private let url: URL
    @ObservationIgnored private var unreadableHistory = false

    var unacknowledged: [Entry] { entries.filter { $0.acknowledgedAt == nil } }

    init(url: URL) {
        self.url = url
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))
        } catch {
            unreadableHistory = true
            persistenceError = "Couldn't restore save error history: \(error.localizedDescription). The original history has been kept."
        }
    }

    func record(message: String, operation: String, event: Event? = nil) {
        entries.append(Entry(id: UUID(), occurredAt: Date(), eventID: event?.id,
                             eventName: event?.name, operation: operation, message: message))
        persist()
    }

    func acknowledge(_ id: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].acknowledgedAt == nil else { return }
        entries[i].acknowledgedAt = Date()
        persist()
    }

    func acknowledgeAll() {
        let now = Date()
        for i in entries.indices where entries[i].acknowledgedAt == nil { entries[i].acknowledgedAt = now }
        persist()
    }

    /// Retry only persistence. The original failed capture/share/print is not repeated.
    func retryPersistence() {
        if unreadableHistory {
            do {
                let restored = FileManager.default.fileExists(atPath: url.path)
                    ? try JSONDecoder().decode([Entry].self, from: Data(contentsOf: url)) : []
                let currentIDs = Set(entries.map(\.id))
                entries = restored.filter { !currentIDs.contains($0.id) } + entries
                unreadableHistory = false
            } catch {
                persistenceError = "Couldn't restore save error history: \(error.localizedDescription). The original history has been kept."
                return
            }
        }
        persist()
    }

    private func persist() {
        // A damaged history must not be replaced with the subset known by this launch.
        guard !unreadableHistory else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: url, options: .atomic)
            persistenceError = nil
        } catch {
            persistenceError = "Couldn't save error history: \(error.localizedDescription). New errors and acknowledgements are held in memory."
        }
    }
}
