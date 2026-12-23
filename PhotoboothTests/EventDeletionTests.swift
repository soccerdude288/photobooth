import Foundation
import Testing
@testable import PhotoboothPOC

@MainActor
struct EventDeletionTests {
    private func makeStore() -> EventStore {
        let root = TestPaths.privateTemporary.appendingPathComponent("EventDeletion-\(UUID())")
        return EventStore(rootURL: root, defaults: UserDefaults(suiteName: "EventDeletion-\(UUID())")!)
    }

    @Test func deletingAPastEventRemovesItsQueueReferencesAndUnblocksTheCurrentEvent() async throws {
        let store = makeStore()
        let past = store.event
        let oldComposite = try store.saveComposite(jpegData: Data("past".utf8), layout: BuiltInLayouts.all[0])
        let recoveryDirectory = store.rootURL.appendingPathComponent("Recovery/\(past.id.uuidString)")
        try FileManager.default.createDirectory(at: recoveryDirectory, withIntermediateDirectories: true)
        let recovered = Composite(layoutPreset: .heroAndTwo, fileURL: recoveryDirectory.appendingPathComponent("recovered.jpg"))
        try Data("recovered".utf8).write(to: recovered.fileURL)
        store.startNewEvent(named: "Current")
        let currentComposite = try store.saveComposite(jpegData: Data("current".utf8), layout: BuiltInLayouts.all[0])
        let clock = TestClock()
        let printer = FakePhotoPrinter(clock: clock)
        printer.status = .offline
        let storageURL = store.rootURL.appendingPathComponent("print-queue.json")
        let queue = PrintQueue(printer: printer, storageURL: storageURL, clock: clock)
        _ = queue.enqueue(oldComposite, copies: 1)
        _ = queue.enqueue(recovered, copies: 1)
        let currentPrint = queue.enqueue(currentComposite, copies: 1)

        try EventDeleter(store: store, printQueue: queue).delete(past.id)

        #expect(!store.allEvents().contains { $0.id == past.id })
        #expect(!FileManager.default.fileExists(atPath: oldComposite.fileURL.path))
        #expect(queue.items.map(\.id) == [currentPrint.id])
        #expect(!FileManager.default.fileExists(atPath: storageURL.appendingPathExtension("deletion.json").path))
        #expect(DeletionJournal(rootURL: store.rootURL).entries().isEmpty)
        #expect(FileManager.default.fileExists(atPath: recovered.fileURL.path))
        let pausedPrinter = FakePhotoPrinter(clock: clock)
        pausedPrinter.status = .offline
        let reopened = PrintQueue(printer: pausedPrinter, storageURL: storageURL, clock: clock)
        #expect(reopened.items.map(\.id) == [currentPrint.id])
        printer.status = .ready
        await clock.advance(by: .seconds(45))
        #expect(queue.items.first?.status == .done)
        #expect(printer.printedCompositeIDs == [currentComposite.id])
    }

    @Test func deletingAnEventRemovesItsOriginalShotsWithTheFolder() async throws {
        let store = makeStore()
        let past = store.event
        let composite = try store.saveComposite(jpegData: Data("past".utf8), layout: BuiltInLayouts.all[0])
        #expect(await store.saveOriginals([Shot(imageData: Data("shot".utf8))], for: composite).count == 1)
        let originals = store.directory(forEvent: past.id).appendingPathComponent("Originals")
        #expect(FileManager.default.fileExists(atPath: originals.path))
        store.startNewEvent(named: "Current")

        try EventDeleter(store: store, printQueue: PrintQueue(printer: FakePhotoPrinter(clock: TestClock()))).delete(past.id)

        #expect(!FileManager.default.fileExists(atPath: originals.path))
        #expect(!FileManager.default.fileExists(atPath: store.directory(forEvent: past.id).path))
    }

    @Test func anInFlightPrintRefusesPastEventDeletion() async throws {
        let store = makeStore()
        let past = store.event
        let composite = try store.saveComposite(jpegData: Data("past".utf8), layout: BuiltInLayouts.all[0])
        store.startNewEvent(named: "Current")
        let clock = TestClock()
        let printer = FakePhotoPrinter(clock: clock)
        let queue = PrintQueue(printer: printer, clock: clock)
        let job = queue.enqueue(composite, copies: 1)
        await clock.settle()
        #expect(queue.items.first?.status == .printing)

        #expect(throws: PrintQueue.SourceDeletionError.self) {
            try EventDeleter(store: store, printQueue: queue).delete(past.id)
        }

        #expect(store.allEvents().contains { $0.id == past.id })
        #expect(FileManager.default.fileExists(atPath: composite.fileURL.path))
        #expect(queue.items.map(\.id) == [job.id])
        #expect(DeletionJournal(rootURL: store.rootURL).entries().isEmpty)
        await clock.advance(by: .seconds(45))
    }

    @Test func theCurrentEventCannotBeDeleted() throws {
        let store = makeStore()
        let composite = try store.saveComposite(jpegData: Data("current".utf8), layout: BuiltInLayouts.all[0])
        let printer = FakePhotoPrinter(clock: TestClock())
        printer.status = .offline
        let queue = PrintQueue(printer: printer)
        let job = queue.enqueue(composite, copies: 1)

        #expect(throws: (any Error).self) {
            try EventDeleter(store: store, printQueue: queue).delete(store.event.id)
        }

        #expect(store.allEvents().count == 1)
        #expect(queue.items.map(\.id) == [job.id])
        #expect(FileManager.default.fileExists(atPath: composite.fileURL.path))
    }

    /// Was `aQueuePersistenceFailureLeavesTheEventAndPrintsIntact`, when the Print Queue's intent couldn't
    /// be saved and nothing was touched. The journal is saved at the root first now, so the Print Queue step
    /// drops the Prints from this session (as Delete everywhere's does) and stops there: the Event stays
    /// until a relaunch finishes the deletion.
    @Test func aQueueSaveFailureKeepsTheEventUntilARelaunchFinishesItsDeletion() throws {
        let store = makeStore()
        let past = store.event
        let composite = try store.saveComposite(jpegData: Data("past".utf8), layout: BuiltInLayouts.all[0])
        store.startNewEvent(named: "Current")
        let printer = FakePhotoPrinter(clock: TestClock())
        printer.status = .offline
        let blocker = store.rootURL.appendingPathComponent("blocked")
        try Data("file, not a directory".utf8).write(to: blocker)
        let queue = PrintQueue(printer: printer, storageURL: blocker.appendingPathComponent("queue.json"))
        let job = queue.enqueue(composite, copies: 1)

        #expect(throws: EventDeleter.DeletionError.self) {
            try EventDeleter(store: store, printQueue: queue).delete(past.id)
        }

        #expect(queue.persistenceError != nil)
        #expect(!queue.items.contains { $0.id == job.id })
        #expect(store.allEvents().contains { $0.id == past.id })
        #expect(FileManager.default.fileExists(atPath: composite.fileURL.path))
        let journal = DeletionJournal(rootURL: store.rootURL)
        #expect(journal.entries().map { $0.steps.map(\.done) } == [[false, false]])
        #expect(journal.heldFolders().contains(store.directory(forEvent: past.id)))
        #expect(store.saveErrors.unacknowledged.last?.message.contains("the Event's Prints in the Print Queue") == true)
        // It can't become current meanwhile (replay would delete it with any new Session), and a second
        // try waits for the relaunch, which finishes it.
        store.switchToEvent(id: past.id)
        #expect(store.event.name == "Current")
        #expect(throws: EventDeleter.DeletionError.self) {
            try EventDeleter(store: store, printQueue: queue).delete(past.id)
        }
        let report = journal.replay(index: PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json")))
        #expect(report.problems.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.directory(forEvent: past.id).path))
        #expect(journal.entries().isEmpty)
    }

    // MARK: Interruption fixtures

    /// A past Event with a done Print and a waiting one, a GIF, Original Shots, an "Email me" request and a
    /// Recovery Composite with its own waiting Print, then a current Event with a waiting Print. Offline.
    @MainActor
    private struct Fixture {
        let store: EventStore
        let past: Event
        let pastComposite: Composite
        let recovered: Composite
        let currentComposite: Composite
        let clock = TestClock()
        let printer: FakePhotoPrinter
        let queue: PrintQueue
        let pastPrints: [Print.ID]
        let currentPrint: Print
        let snapshot = TestPaths.privateTemporary.appendingPathComponent("EventDeletion-snapshot-\(UUID())")

        var root: URL { store.rootURL }
        var queueURL: URL { root.appendingPathComponent(PrintQueue.fileName) }

        init(store: EventStore) async throws {
            self.store = store
            past = store.event
            pastComposite = try store.saveComposite(jpegData: Data("past".utf8), layout: BuiltInLayouts.all[0])
            let printed = try store.saveComposite(jpegData: Data("printed".utf8), layout: BuiltInLayouts.all[0])
            _ = try store.saveGif(data: Data("gif".utf8), style: .stopMotion)
            _ = await store.saveOriginals([Shot(imageData: Data("shot".utf8))], for: pastComposite)
            try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: pastComposite.fileURL.lastPathComponent,
                                                kind: .photo, eventID: past.id))
            recovered = try store.recoverComposite(jpegData: Data("rescued".utf8), layout: BuiltInLayouts.all[0],
                                                   isTest: false, event: past)
            store.startNewEvent(named: "Current")
            currentComposite = try store.saveComposite(jpegData: Data("current".utf8), layout: BuiltInLayouts.all[0])
            printer = FakePhotoPrinter(clock: clock)
            printer.printDuration = .seconds(1)
            queue = PrintQueue(printer: printer, storageURL: store.rootURL.appendingPathComponent(PrintQueue.fileName), clock: clock)
            let done = queue.enqueue(printed, copies: 1)
            await clock.advance(by: .seconds(2))
            printer.status = .offline
            let waiting = queue.enqueue(pastComposite, copies: 2)
            let rescued = queue.enqueue(recovered, copies: 1)
            currentPrint = queue.enqueue(currentComposite, copies: 1)
            pastPrints = [done.id, waiting.id, rescued.id]
        }

        func inSnapshot(_ url: URL) -> URL {
            url.rebased(from: root, to: snapshot)
        }

        func takeSnapshot() {
            try? FileManager.default.removeItem(at: snapshot)
            try? FileManager.default.copyItem(at: root, to: snapshot)
        }

        func deleter() -> EventDeleter { EventDeleter(store: store, printQueue: queue) }

        /// A relaunch from `root` in launch order: replay, then the Print Queue (offline) holding what replay
        /// couldn't finish.
        func relaunch(from root: URL) -> (DeletionJournal.Report, PrintQueue, FakePhotoPrinter) {
            let journal = DeletionJournal(rootURL: root)
            let report = journal.replay(index: PhotoLibraryIndex(url: root.appendingPathComponent("idx.json")))
            let printer = FakePhotoPrinter(clock: clock)
            printer.printDuration = .seconds(1)
            printer.status = .offline
            let queue = PrintQueue(printer: printer, storageURL: root.appendingPathComponent(PrintQueue.fileName), clock: clock,
                                   heldComposites: journal.heldItems(), heldFolders: journal.heldFolders())
            return (report, queue, printer)
        }

        func cleanUp() {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: snapshot.path)
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: snapshot)
        }

        /// What every relaunch must leave: no Event folder and none of its Prints; the Recovery file and its
        /// Recovery entry survive (not reimportable, as its Event is gone); only the current Event prints.
        func expectFinished(from root: URL, report: DeletionJournal.Report, queue: PrintQueue,
                            printer: FakePhotoPrinter) async {
            #expect(report.problems.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: inSnapshot(store.directory(forEvent: past.id)).path))
            #expect(queue.items.map(\.id) == [currentPrint.id])
            #expect(queue.persistenceError == nil)
            #expect(DeletionJournal(rootURL: root).entries().isEmpty)
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("print-queue.json.deletion.json").path))
            #expect(FileManager.default.fileExists(atPath: inSnapshot(recovered.fileURL).path))
            let relaunched = EventStore(rootURL: root, defaults: UserDefaults(suiteName: "EventDeletion-\(UUID())")!)
            #expect(!relaunched.allEvents().contains { $0.id == past.id })
            let record = relaunched.recoveryRecords().first { $0.fileURL?.lastPathComponent == recovered.fileURL.lastPathComponent }
            #expect(record != nil)
            #expect(record?.canImport == false)
            printer.status = .ready
            await clock.advance(by: .seconds(10))
            #expect(printer.printedCompositeIDs == [currentComposite.id])
        }
    }

    enum Interruption: String, CaseIterable {
        /// Killed once the entry was saved, before the Print Queue changed.
        case written
        /// After the Print Queue step.
        case printQueue
        /// Partway through removing the Event folder: its `event.json` and Composites are gone, the rest isn't.
        case partwayThroughTheFolder
        /// After the folder went, before the step was marked done.
        case folderRemoved
    }

    @Test(arguments: Interruption.allCases)
    func aRelaunchFinishesDeletingThePastEventAndKeepsItsRecoveryFile(interruption: Interruption) async throws {
        let f = try await Fixture(store: makeStore())
        defer { f.cleanUp() }
        var deleter = f.deleter()
        let checkpoint: DeletionJournal.Checkpoint = interruption == .written ? .written : .done(.printQueue)
        deleter.afterStep = { if $0 == checkpoint { f.takeSnapshot() } }

        try deleter.delete(f.past.id)
        #expect(f.queue.items.map(\.id) == [f.currentPrint.id])
        let pastFolder = f.inSnapshot(f.store.directory(forEvent: f.past.id))
        #expect(FileManager.default.fileExists(atPath: pastFolder.path))
        switch interruption {
        case .written, .printQueue: break
        case .partwayThroughTheFolder:
            try FileManager.default.removeItem(at: pastFolder.appendingPathComponent("event.json"))
            try FileManager.default.removeItem(at: pastFolder.appendingPathComponent("Composites"))
            #expect(FileManager.default.fileExists(atPath: pastFolder.appendingPathComponent("Originals").path))
        case .folderRemoved:
            try FileManager.default.removeItem(at: pastFolder)
        }
        if interruption != .written {
            let saved = PrintQueue(printer: FakePhotoPrinter(clock: f.clock), storageURL: f.inSnapshot(f.queueURL), clock: f.clock)
            #expect(saved.items.map(\.id) == [f.currentPrint.id])
            saved.stop()
        }

        let (report, queue, printer) = f.relaunch(from: f.snapshot)

        await f.expectFinished(from: f.snapshot, report: report, queue: queue, printer: printer)
    }

    /// Was PrintQueueTests' test of the same name, against the Print Queue's intent and its
    /// `completionSource` (that one is now `legacyIntentRestartAfterEventRemoval…`). Against the journal:
    /// a crash after the Event folder went, before its step was marked done, brings no Print back,
    /// including the Recovery file's, and the Recovery file stays.
    @Test func restartAfterEventRemovalDoesNotRestorePrintsForPreservedRecoveryFiles() async throws {
        let f = try await Fixture(store: makeStore())
        defer { f.cleanUp() }
        var deleter = f.deleter()
        deleter.afterStep = { if $0 == .done(.printQueue) { f.takeSnapshot() } }
        try deleter.delete(f.past.id)
        try FileManager.default.removeItem(at: f.inSnapshot(f.store.directory(forEvent: f.past.id)))
        #expect(DeletionJournal(rootURL: f.snapshot).entries().map { $0.steps.map(\.done) } == [[true, false]])

        let (report, queue, printer) = f.relaunch(from: f.snapshot)

        #expect(report.finished == [DeletionJournal.eventEntryID(f.past.id)])
        #expect(!queue.items.contains { f.pastPrints.contains($0.id) })
        await f.expectFinished(from: f.snapshot, report: report, queue: queue, printer: printer)
    }

    /// The entry has its own id, never the Event's (another kind of entry may be keyed by the Event id).
    /// Unreadable, it still holds the Event's Prints: its file name matches the Event folder on disk.
    @Test func anUnreadableEventEntryIsKeptAndHoldsTheEventsPrints() async throws {
        let f = try await Fixture(store: makeStore())
        defer { f.cleanUp() }
        var deleter = f.deleter()
        deleter.afterStep = { if $0 == .written { f.takeSnapshot() } }
        try deleter.delete(f.past.id)
        let journal = DeletionJournal(rootURL: f.snapshot)
        let entryID = DeletionJournal.eventEntryID(f.past.id)
        #expect(entryID != f.past.id)
        #expect(entryID == DeletionJournal.eventEntryID(f.past.id))
        #expect(!FileManager.default.fileExists(atPath: journal.url(forItem: f.past.id).path))
        try Data("{ not JSON".utf8).write(to: journal.url(forItem: entryID))

        let (report, queue, printer) = f.relaunch(from: f.snapshot)

        #expect(report.problems.count == 1)
        #expect(FileManager.default.fileExists(atPath: f.inSnapshot(f.store.directory(forEvent: f.past.id)).path))
        #expect(Set(queue.items.map(\.id)) == Set(f.pastPrints + [f.currentPrint.id]))
        printer.status = .ready
        await f.clock.advance(by: .seconds(10))
        #expect(printer.printedCompositeIDs == [f.currentComposite.id])
        queue.stop()
    }

    /// Replay can't save the queue (a read-only root): the entry stays, the Event's Prints come back from
    /// the saved queue but are held by its folders and never sent, and a later relaunch finishes.
    @Test func aReplayThatCantSaveTheQueueHoldsTheEventsPrintsUntilALaterRelaunch() async throws {
        let f = try await Fixture(store: makeStore())
        defer { f.cleanUp() }
        var deleter = f.deleter()
        deleter.afterStep = { if $0 == .written { f.takeSnapshot() } }
        try deleter.delete(f.past.id)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: f.snapshot.path)

        let (blocked, heldQueue, heldPrinter) = f.relaunch(from: f.snapshot)
        #expect(blocked.problems.count == 1)
        #expect(blocked.problems.first?.contains("Couldn't finish deleting the Event \"\(f.past.name)\"") == true)
        #expect(Set(heldQueue.items.map(\.id)) == Set(f.pastPrints + [f.currentPrint.id]))
        #expect(!heldQueue.canCancel(f.pastPrints[1]))
        heldPrinter.status = .ready
        await f.clock.advance(by: .seconds(10))
        #expect(heldPrinter.printedCompositeIDs == [f.currentComposite.id])
        heldQueue.stop()
        #expect(FileManager.default.fileExists(atPath: f.inSnapshot(f.store.directory(forEvent: f.past.id)).path))

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.snapshot.path)
        let (report, queue, printer) = f.relaunch(from: f.snapshot)
        await f.expectFinished(from: f.snapshot, report: report, queue: queue, printer: printer)
    }
}
