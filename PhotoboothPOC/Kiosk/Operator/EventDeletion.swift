import Foundation

/// Deletes a past Event through the deletion journal: first every Print whose Composite is in
/// the Event folder or its Recovery folder, then the Event folder with its media, metadata, "Email me"
/// requests, Original Shots and sealed files. A relaunch finishes an interrupted deletion forward. The
/// Recovery files stay for the Operator, and the Photos-index and Photos library are left alone.
@MainActor
struct EventDeleter {
    let store: EventStore
    let printQueue: PrintQueue
    /// Tests: runs once the journal entry is written and after each step.
    var afterStep: (@MainActor (DeletionJournal.Checkpoint) -> Void)?

    init(store: EventStore, printQueue: PrintQueue) {
        self.store = store
        self.printQueue = printQueue
    }

    func delete(_ eventID: UUID) throws {
        guard eventID != store.event.id else {
            throw DeletionError.currentEvent
        }
        let journal = DeletionJournal(rootURL: store.rootURL)
        let entryID = DeletionJournal.eventEntryID(eventID)
        guard !journal.blocksDeletion(ofItem: entryID) else { throw DeletionError.unfinished(nil) }
        let folders = DeletionJournal.eventFolders(eventID).map { store.rootURL.appendingPathComponent($0, isDirectory: true) }
        // Before the entry, so a Print in flight refuses the deletion with nothing written.
        let hold = try printQueue.beginDeletingSources(at: folders, isDirectory: true)
        defer { printQueue.endDeletingSource(hold) }
        let name = store.allEvents().first { $0.id == eventID }?.name
        var entry = DeletionJournal.Entry(itemID: entryID, eventID: eventID, noun: "Event",
                                          steps: [.init(action: .event(.prints)), .init(action: .event(.folder))],
                                          eventName: name)
        try journal.save(entry)
        afterStep?(.written)
        do {
            for i in entry.steps.indices {
                guard case .event(let step) = entry.steps[i].action else { continue }
                switch step {
                case .prints: try printQueue.removePrints(heldBy: hold)
                case .folder:
                    // Already gone counts as done, as in replay.
                    if FileManager.default.fileExists(atPath: folders[0].path) { try store.deletePastEvent(id: eventID) }
                }
                try journal.markDone(&entry, step: i)
                afterStep?(.done(step.kind))
            }
        } catch {
            let reason = "\(DeletionJournal.leftText(entry)) (\(error.localizedDescription))"
            store.saveErrors.record(message: "Couldn't finish deleting \(name.map { "the Event \"\($0)\"" } ?? "an Event"): \(reason). Relaunch the app to retry.",
                                    operation: "Delete Event")
            throw DeletionError.unfinished(reason)
        }
    }

    enum DeletionError: LocalizedError {
        case currentEvent
        /// Some steps are left for the next launch (nil: an earlier deletion of this Event still is).
        case unfinished(String?)

        var errorDescription: String? {
            switch self {
            case .currentEvent:
                return "The current Event cannot be deleted. Switch to another Event first."
            case .unfinished(let reason?):
                return "The Event wasn't fully deleted: \(reason). Relaunch the app to finish."
            case .unfinished(nil):
                return "An earlier deletion of this Event hasn't finished. Relaunch the app to finish it."
            }
        }
    }
}
