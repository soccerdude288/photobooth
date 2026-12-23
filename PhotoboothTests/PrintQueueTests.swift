import Foundation
import Observation
import Testing
@testable import PhotoboothPOC

@Observable
@MainActor
private final class ScriptedPrinter: PhotoPrinter {
    var status: PrinterStatus = .ready
    var paperRemaining: Int? = 18
    var paperCapacity = 18
    var inkRemaining: Double? = 1
    var calls: [Composite.ID] = []
    var failuresRemaining = 0
    var inFlight = 0
    var maximumInFlight = 0
    var onPrint: (() -> Void)?
    @ObservationIgnored let clock: TestClock
    init(clock: TestClock) { self.clock = clock }
    func paperReloaded() {
        paperRemaining = paperCapacity
        status = .ready
    }
    func print(_ composite: Composite, copies: Int) async throws {
        #expect(copies == 1)
        calls.append(composite.id)
        inFlight += 1
        maximumInFlight = max(maximumInFlight, inFlight)
        defer { inFlight -= 1 }
        onPrint?()
        try await clock.sleep(for: .seconds(1))
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw KioskError.notImplemented("Printer error")
        }
    }
}

@Suite(.serialized)
@MainActor
struct PrintQueueTests {
    private func composite(_ root: URL? = nil) -> Composite {
        Composite(layoutPreset: .heroAndTwo,
                  fileURL: (root ?? FileManager.default.temporaryDirectory).appendingPathComponent("\(UUID()).jpg"))
    }

    @Test func persistenceFailureIsVisibleAndClearsAfterStorageRecovers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-blocked-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("blocked".utf8).write(to: root)
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        printer.status = .offline
        let storageURL = root.appendingPathComponent("print-queue.json")
        let queue = PrintQueue(printer: printer, storageURL: storageURL, clock: clock)
        var reportedErrors: [String] = []
        queue.onPersistenceFailure = { reportedErrors.append($0) }
        let first = queue.enqueue(composite(root), copies: 1)
        #expect(queue.persistenceError?.contains("Couldn't save the Print Queue") == true)
        #expect(reportedErrors.count == 1)
        #expect(queue.items.map(\.id) == [first.id])

        try FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let second = queue.enqueue(composite(root), copies: 1)

        #expect(queue.persistenceError == nil)
        #expect(reportedErrors.count == 1)
        let reopened = PrintQueue(printer: printer, storageURL: storageURL, clock: clock)
        #expect(reopened.items.map(\.id) == [first.id, second.id])
    }

    @Test func corruptPersistedQueueReportsARestoreFailure() throws {
        let storageURL = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-corrupt-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: storageURL) }
        try Data("not JSON".utf8).write(to: storageURL)
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        printer.status = .offline

        let queue = PrintQueue(printer: printer, storageURL: storageURL, clock: clock)

        #expect(queue.persistenceError?.contains("Couldn't restore the Print Queue") == true)
    }

    @Test func aHeldSourcePausesTheFIFOAndCancellationRestoresItsPlace() async throws {
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        printer.status = .offline
        let queue = PrintQueue(printer: printer, clock: clock)
        let first = queue.enqueue(composite(), copies: 1)
        let second = queue.enqueue(composite(), copies: 1)
        let hold = try queue.beginDeletingSource(at: first.composite.fileURL)

        printer.status = .ready
        await clock.advance(by: .seconds(2))
        #expect(printer.calls.isEmpty)
        #expect(queue.position(of: first.id) == 1)
        #expect(queue.position(of: second.id) == 2)
        queue.endDeletingSource(hold)
        await clock.advance(by: .seconds(2))

        #expect(printer.calls == [first.composite.id, second.composite.id])
        #expect(queue.items.map(\.status) == [.done, .done])
    }

    /// Event deletion's Print Queue step. Was a `finishDeletingSource` test.
    @Test func sourceDeletionRemovesDoneFailedAndWaitingReferencesWithoutMatchingSiblingDirectories() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-paths-\(UUID())")
        let event = root.appendingPathComponent("Events/one")
        let sibling = root.appendingPathComponent("Events/one-more")
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        let queue = PrintQueue(printer: printer, clock: clock)
        _ = queue.enqueue(composite(event), copies: 1)
        await clock.advance(by: .seconds(1))
        printer.failuresRemaining = 3
        _ = queue.enqueue(composite(event), copies: 1)
        await clock.advance(by: .seconds(3))
        _ = queue.enqueue(composite(event), copies: 1)
        let surviving = queue.enqueue(composite(sibling), copies: 1)
        #expect(queue.items.count == 4)
        #expect(queue.failedItems.count == 1)
        let hold = try queue.beginDeletingSource(at: event, isDirectory: true)

        try queue.removePrints(heldBy: hold)
        queue.endDeletingSource(hold)
        await clock.advance(by: .seconds(1))

        #expect(queue.items.map(\.id) == [surviving.id])
        #expect(queue.items.first?.status == .done)
    }

    @Test func replayRemovesSavedPrintsInTheDeletedEventsFoldersOnly() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-replay-folders-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        printer.status = .offline
        let storage = root.appendingPathComponent(PrintQueue.fileName)
        let queue = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        _ = queue.enqueue(composite(root.appendingPathComponent("Events/one/Composites")), copies: 1)
        let sibling = queue.enqueue(composite(root.appendingPathComponent("Events/one-more/Composites")), copies: 1)
        _ = queue.enqueue(composite(root.appendingPathComponent("Recovery/one")), copies: 1)
        let current = queue.enqueue(composite(root.appendingPathComponent("Events/two/Composites")), copies: 1)
        queue.pause()

        try PrintQueue.removeSavedPrints(inFolders: ["Events/one", "Recovery/one"], storageURL: storage)
        try PrintQueue.removeSavedPrints(inFolders: ["Events/one", "Recovery/one"], storageURL: storage)

        let reopened = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        #expect(reopened.items.map(\.id) == [sibling.id, current.id])
        #expect(reopened.isPaused)
        #expect(!FileManager.default.fileExists(atPath: storage.appendingPathExtension("deletion.json").path))
    }

    @Test func printsInAFolderHeldByAnUnfinishedEventDeletionAreNeverPrintedCancelledOrRetried() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-folder-held-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        printer.failuresRemaining = 3
        let storage = root.appendingPathComponent(PrintQueue.fileName)
        let queue = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        let event = root.appendingPathComponent("Events/past", isDirectory: true)
        let recovery = root.appendingPathComponent("Recovery/past", isDirectory: true)
        let failed = queue.enqueue(composite(event), copies: 1)
        await clock.advance(by: .seconds(3))
        #expect(queue.failedItems.map(\.id) == [failed.id])
        printer.status = .offline
        let waiting = queue.enqueue(composite(event), copies: 1)
        let rescued = queue.enqueue(composite(recovery), copies: 1)
        let other = queue.enqueue(composite(root.appendingPathComponent("Events/past-2")), copies: 1)

        let restartedPrinter = ScriptedPrinter(clock: clock)
        let reopened = PrintQueue(printer: restartedPrinter, storageURL: storage, clock: clock, heldFolders: [event, recovery])
        await clock.advance(by: .seconds(4))

        #expect(restartedPrinter.calls == [other.composite.id])
        #expect(!reopened.canRetry(failed.id))
        reopened.retry(failed.id)
        #expect(reopened.persistenceError?.contains("before retrying") == true)
        #expect(reopened.failedItems.map(\.id) == [failed.id])
        for id in [waiting.id, rescued.id] {
            #expect(!reopened.canCancel(id))
            reopened.cancel(id)
            #expect(reopened.items.contains { $0.id == id })
        }
    }

    /// Was `restartBeforeFilesystemDeletionRestoresFIFOAndOnlyUnfinishedCopies`. An older build's intent
    /// file, so it keeps the old expectations. Nothing writes one now: the intent is
    /// built by hand as that build left it. Through Delete everywhere a relaunch finishes forward:
    /// `DeletionJournalTests.aRelaunchFinishesDeletingACompositeAndNeverPrintsIt`.
    @Test func legacyIntentRestartBeforeFilesystemDeletionRestoresFIFOAndOnlyUnfinishedCopies() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-before-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        let storage = root.appendingPathComponent("print-queue.json")
        let queue = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        let source = composite(root)
        let laterSource = composite(root)
        let first = queue.enqueue(source, copies: 2)
        try Data("first".utf8).write(to: source.fileURL)
        printer.onPrint = { printer.status = .offline }
        await clock.advance(by: .seconds(1))
        #expect(queue.items.first?.status == .waiting)
        let later = queue.enqueue(laterSource, copies: 1)
        try Data("later".utf8).write(to: laterSource.fileURL)
        queue.stop()
        // The exact disk state of a crash after the queue change but before touching the source file.
        try LegacyPrintQueueIntent.write(storage: storage, removing: [first.id],
                                         sources: [.init(path: source.fileURL.lastPathComponent)])

        let restartedPrinter = ScriptedPrinter(clock: clock)
        restartedPrinter.status = .offline
        let reopened = PrintQueue(printer: restartedPrinter, storageURL: storage, clock: clock)
        #expect(reopened.items.map(\.id) == [first.id, later.id])
        #expect(reopened.estimatedWait(of: first.id) == .seconds(PrintQueue.secondsPerSheet))
        #expect(reopened.persistenceError == nil)
        #expect(!FileManager.default.fileExists(atPath: storage.appendingPathExtension("deletion.json").path))
        restartedPrinter.status = .ready
        await clock.advance(by: .seconds(2))
        #expect(restartedPrinter.calls == [source.id, laterSource.id])
        #expect(reopened.items.map(\.status) == [.done, .done])
    }

    /// Was `restartAfterPartialDeletionCancelsMissingFilesAndRestoresSurvivors`. A legacy intent file, so
    /// the old expectations stay (see above). Through Delete everywhere a partial deletion finishes
    /// forward: `DeletionJournalTests.aRelaunchFinishesDeletingACompositeAndNeverPrintsIt` (after media).
    @Test(arguments: [false, true])
    func legacyIntentRestartAfterPartialDeletionCancelsMissingFilesAndRestoresSurvivors(rolledBack: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-partial-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        printer.status = .offline
        let storage = root.appendingPathComponent("print-queue.json")
        let queue = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        let directory = root.appendingPathComponent("Events/past")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let gone = queue.enqueue(composite(directory), copies: 1)
        let survivor = queue.enqueue(composite(directory), copies: 1)
        try Data("gone".utf8).write(to: gone.composite.fileURL)
        try Data("survivor".utf8).write(to: survivor.composite.fileURL)
        let metadata = directory.appendingPathComponent("\(survivor.composite.id.uuidString).json")
        try JSONEncoder().encode(survivor.composite).write(to: metadata)
        // A Print the older build's rollback put back in the queue, enqueued again while the deletion was
        // held: it must not outlive its already removed source either.
        let lateMissing = rolledBack ? queue.enqueue(gone.composite, copies: 1) : nil
        queue.stop()
        try LegacyPrintQueueIntent.write(storage: storage, removing: [gone.id, survivor.id],
                                         sources: [.init(path: "Events/past", isDirectory: true)], rolledBack: rolledBack)
        try FileManager.default.removeItem(at: gone.composite.fileURL)
        try FileManager.default.removeItem(at: metadata)

        let reopened = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        #expect(!reopened.items.contains { $0.id == lateMissing?.id || $0.id == gone.id })
        #expect(reopened.items.map(\.id) == [survivor.id])
        #expect(reopened.persistenceError?.contains("metadata, email requests and Photos references") == true)
    }

    /// An older build's Event deletion recorded the Event folder as its completion source. Once that folder
    /// is gone, the Prints of the Recovery files it left stay cancelled. Event deletion now goes through the
    /// journal: `EventDeletionTests.restartAfterEventRemovalDoesNotRestorePrintsForPreservedRecoveryFiles`.
    @Test func legacyIntentRestartAfterEventRemovalDoesNotRestorePrintsForPreservedRecoveryFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-event-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        printer.status = .offline
        let storage = root.appendingPathComponent("print-queue.json")
        let queue = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        let event = root.appendingPathComponent("Events/past")
        let recovery = root.appendingPathComponent("Recovery/past")
        try FileManager.default.createDirectory(at: event, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
        let past = queue.enqueue(composite(event), copies: 1)
        let rescued = queue.enqueue(composite(recovery), copies: 1)
        try Data("past".utf8).write(to: past.composite.fileURL)
        try Data("rescued".utf8).write(to: rescued.composite.fileURL)
        queue.stop()
        try LegacyPrintQueueIntent.write(storage: storage, removing: [past.id, rescued.id],
                                         sources: [.init(path: "Events/past", isDirectory: true),
                                                   .init(path: "Recovery/past", isDirectory: true)],
                                         completionSource: "Events/past")
        try FileManager.default.removeItem(at: event)

        let reopened = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        #expect(reopened.items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: rescued.composite.fileURL.path))
        #expect(!FileManager.default.fileExists(atPath: storage.appendingPathExtension("deletion.json").path))
    }

    @Test func aCompositeHeldByAnUnfinishedJournalEntryIsNeverPrintedCancelledOrRetried() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-journal-held-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        printer.status = .offline
        let storage = root.appendingPathComponent(PrintQueue.fileName)
        let queue = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        let held = queue.enqueue(composite(root), copies: 1)
        let other = queue.enqueue(composite(root), copies: 1)

        let restartedPrinter = ScriptedPrinter(clock: clock)
        let reopened = PrintQueue(printer: restartedPrinter, storageURL: storage, clock: clock,
                                  heldComposites: [held.composite.id])
        await clock.advance(by: .seconds(4))

        #expect(restartedPrinter.calls == [other.composite.id])
        #expect(reopened.items.first { $0.id == held.id }?.status == .waiting)
        #expect(!reopened.canCancel(held.id))
        reopened.cancel(held.id)
        #expect(reopened.items.contains { $0.id == held.id })
    }

    @Test func replayRemovesOnlyTheDeletedCompositesSavedPrintsAndKeepsThePause() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-replay-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        printer.status = .offline
        let storage = root.appendingPathComponent(PrintQueue.fileName)
        let queue = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        let deleted = composite(root)
        let before = queue.enqueue(composite(root), copies: 2)
        _ = queue.enqueue(deleted, copies: 1)
        _ = queue.enqueue(deleted, copies: 1)
        let after = queue.enqueue(composite(root), copies: 1)
        queue.pause()

        try PrintQueue.removeSavedPrints(of: deleted.id, storageURL: storage)
        // Already gone, or no queue at all: nothing to do.
        try PrintQueue.removeSavedPrints(of: deleted.id, storageURL: storage)
        try PrintQueue.removeSavedPrints(of: deleted.id, storageURL: root.appendingPathComponent("missing.json"))

        let reopened = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        #expect(reopened.items.map(\.id) == [before.id, after.id])
        #expect(reopened.isPaused)
        #expect(!FileManager.default.fileExists(atPath: storage.appendingPathExtension("deletion.json").path))
        try Data("not JSON".utf8).write(to: storage)
        #expect(throws: (any Error).self) { try PrintQueue.removeSavedPrints(of: deleted.id, storageURL: storage) }
    }

    @Test func aCorruptDeletionIntentKeepsEvidenceAndHoldsTheFIFO() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-corrupt-intent-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        printer.status = .offline
        let storage = root.appendingPathComponent("print-queue.json")
        let queue = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        let job = queue.enqueue(composite(root), copies: 1)
        let intent = storage.appendingPathExtension("deletion.json")
        try Data("not JSON".utf8).write(to: intent)
        let restartedPrinter = ScriptedPrinter(clock: clock)
        restartedPrinter.status = .offline
        let reopened = PrintQueue(printer: restartedPrinter, storageURL: storage, clock: clock)
        #expect(reopened.items.map(\.id) == [job.id])
        #expect(reopened.persistenceError?.contains("interrupted") == true)
        _ = reopened.enqueue(composite(root), copies: 1)
        #expect(reopened.persistenceError != nil)
        restartedPrinter.status = .ready
        await clock.advance(by: .seconds(2))
        #expect(restartedPrinter.calls.isEmpty)
        #expect(reopened.items.map(\.status) == [.waiting, .waiting])
        #expect(try Data(contentsOf: intent) == Data("not JSON".utf8))
    }

    /// Was `aFailedRollbackKeepsIntentAndHoldsWorkUntilDiskCanBeReconciled`, which made the intent through
    /// a failed rollback. Nothing writes an intent now, so it starts from an older build's intent beside a
    /// queue file that can't be read: everything stays held and the evidence kept until the disk is repaired.
    @Test func aLegacyIntentBesideAnUnreadableQueueKeepsItsEvidenceAndHoldsWorkUntilRepaired() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-rollback-write-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        printer.status = .offline
        let storage = root.appendingPathComponent("print-queue.json")
        let queue = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        let job = queue.enqueue(composite(root), copies: 1)
        try Data("media".utf8).write(to: job.composite.fileURL)
        queue.stop()
        let intent = try LegacyPrintQueueIntent.write(storage: storage, removing: [job.id],
                                                      sources: [.init(path: job.composite.fileURL.lastPathComponent)])
        let savedRemaining = try Data(contentsOf: storage)
        try FileManager.default.removeItem(at: storage)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let evidence = try Data(contentsOf: intent)

        let restartedPrinter = ScriptedPrinter(clock: clock)
        restartedPrinter.status = .offline
        let blocked = PrintQueue(printer: restartedPrinter, storageURL: storage, clock: clock)
        #expect(blocked.persistenceError != nil)
        #expect(try Data(contentsOf: intent) == evidence)
        let late = blocked.enqueue(composite(root), copies: 1)
        #expect(!blocked.canCancel(late.id))
        blocked.cancel(late.id)
        #expect(blocked.items.map(\.id) == [late.id])
        #expect(blocked.persistenceError?.contains("before cancelling") == true)
        restartedPrinter.status = .ready
        await clock.advance(by: .seconds(2))
        #expect(restartedPrinter.calls.isEmpty)
        blocked.stop()

        try FileManager.default.removeItem(at: storage)
        try savedRemaining.write(to: storage)
        let repairedPrinter = ScriptedPrinter(clock: clock)
        repairedPrinter.status = .offline
        let repaired = PrintQueue(printer: repairedPrinter, storageURL: storage, clock: clock)
        #expect(repaired.items.map(\.id) == [job.id])
        #expect(repaired.persistenceError == nil)
        #expect(!FileManager.default.fileExists(atPath: intent.path))
    }

    @Test(arguments: ["escapingPath", "duplicatePrint"])
    func invalidDeletionRecordsAreKeptAndNeverPrinted(fault: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-invalid-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        printer.status = .offline
        let storage = root.appendingPathComponent("print-queue.json")
        let queue = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        let job = queue.enqueue(composite(root), copies: 1)
        try Data("media".utf8).write(to: job.composite.fileURL)
        queue.stop()
        let intent = try LegacyPrintQueueIntent.write(storage: storage, removing: [job.id],
                                                      sources: [.init(path: job.composite.fileURL.lastPathComponent)])
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: intent)) as? [String: Any])
        var records = try #require(json["records"] as? [[String: Any]])
        if fault == "escapingPath" { records[0]["relativeCompositePath"] = "../outside.jpg" }
        else { records.append(records[0]) }
        json["records"] = records
        let evidence = try JSONSerialization.data(withJSONObject: json)
        try evidence.write(to: intent)
        let restartedPrinter = ScriptedPrinter(clock: clock)
        let reopened = PrintQueue(printer: restartedPrinter, storageURL: storage, clock: clock)
        #expect(reopened.persistenceError != nil)
        await clock.advance(by: .seconds(2))
        #expect(restartedPrinter.calls.isEmpty)
        #expect(try Data(contentsOf: intent) == evidence)
    }

    @Test func fifoCopiesAndSingleFlight() async {
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        let queue = PrintQueue(printer: printer, clock: clock)
        let first = queue.enqueue(composite(), copies: 2)
        let second = queue.enqueue(composite(), copies: 1)
        await clock.advance(by: .seconds(4))
        #expect(printer.calls == [first.composite.id, first.composite.id, second.composite.id])
        #expect(printer.maximumInFlight == 1)
        #expect(queue.items.map(\.status) == [.done, .done])
        #expect(queue.pendingCount == 0)
    }

    /// Kit runs (`-hardwareTest`): with no sheets allowed, Prints wait and nothing is sent; with one
    /// (`-hardwarePrint`), exactly one sheet goes, even with more copies and later Prints waiting.
    @Test func aSheetLimitSendsAtMostThatManySheets() async {
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        let held = PrintQueue(printer: printer, clock: clock)
        held.sheetLimit = 0
        held.enqueue(composite(), copies: 1)
        await clock.advance(by: .seconds(10))
        #expect(printer.calls.isEmpty)
        #expect(held.items.map(\.status) == [.waiting])

        let one = PrintQueue(printer: printer, clock: clock)
        one.sheetLimit = 1
        let first = one.enqueue(composite(), copies: 2)
        one.enqueue(composite(), copies: 1)
        await clock.advance(by: .seconds(10))
        #expect(printer.calls == [first.composite.id])
        #expect(one.items.map(\.status) == [.waiting, .waiting])
        #expect(one.sheetLimit == 0)
    }

    @Test func pauseResumeAndSixtySecondFailure() async {
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        printer.status = .outOfPaper
        let queue = PrintQueue(printer: printer, clock: clock)
        let job = queue.enqueue(composite(), copies: 1)
        await clock.advance(by: .seconds(59))
        #expect(printer.calls.isEmpty)
        #expect(!queue.isFailing)
        await clock.advance(by: .seconds(1))
        #expect(queue.isFailing)
        printer.status = .ready
        await clock.settle()
        #expect(!queue.isFailing)
        await clock.advance(by: .seconds(1))
        #expect(queue.items.first?.id == job.id)
        #expect(queue.items.first?.status == .done)
    }

    @Test func clearWaitingPrintsLetsTheSheetAtThePrinterFinishAndCancelsTheRest() async {
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        let queue = PrintQueue(printer: printer, clock: clock)
        let first = queue.enqueue(composite(), copies: 1)
        _ = queue.enqueue(composite(), copies: 2)
        _ = queue.enqueue(composite(), copies: 1)
        await clock.settle()
        #expect(queue.items.first?.status == .printing)
        #expect(queue.cancellableCount == 2)

        #expect(queue.cancelWaiting() == 2)
        #expect(queue.items.map(\.id) == [first.id])
        #expect(queue.cancellableCount == 0)
        await clock.advance(by: .seconds(5))
        #expect(printer.calls == [first.composite.id])
        #expect(queue.items.map(\.status) == [.done])
        #expect(queue.cancelWaiting() == 0)
    }

    @Test func cancellingChosenPrintsLeavesTheOthersAndTheSheetAtThePrinter() async {
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        let queue = PrintQueue(printer: printer, clock: clock)
        let first = queue.enqueue(composite(), copies: 1)
        let second = queue.enqueue(composite(), copies: 1)
        let third = queue.enqueue(composite(), copies: 2)
        let fourth = queue.enqueue(composite(), copies: 1)
        await clock.settle()
        #expect(queue.items.first?.status == .printing)

        #expect(queue.cancel([first.id, second.id, fourth.id, UUID()]) == 2)
        #expect(queue.items.map(\.id) == [first.id, third.id])
        await clock.advance(by: .seconds(10))
        #expect(printer.calls == [first.composite.id, third.composite.id, third.composite.id])
    }

    @Test func pausingLetsTheSheetAtThePrinterFinishAndStartsNothingNew() async {
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        let queue = PrintQueue(printer: printer, clock: clock)
        let first = queue.enqueue(composite(), copies: 1)
        let second = queue.enqueue(composite(), copies: 1)
        await clock.settle()
        #expect(queue.items.first?.status == .printing)
        queue.pause()
        #expect(queue.isPaused)
        await clock.advance(by: .seconds(5))
        #expect(printer.calls == [first.composite.id])
        #expect(queue.items.map(\.status) == [.done, .waiting])
        let third = queue.enqueue(composite(), copies: 1)
        await clock.advance(by: .seconds(5))
        #expect(printer.calls == [first.composite.id])
        #expect(!queue.isFailing)

        queue.resume()
        #expect(!queue.isPaused)
        await clock.advance(by: .seconds(5))
        #expect(printer.calls == [first.composite.id, second.composite.id, third.composite.id])
        #expect(printer.maximumInFlight == 1)
        #expect(queue.items.map(\.status) == [.done, .done, .done])
    }

    /// Leaving booth role: the sheet at the printer finishes, nothing more is sent, and the saved
    /// queue isn't paused for the next booth.
    @Test func stoppingLetsTheSheetAtThePrinterFinishWithoutSavingAPause() async {
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("StopQueue-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let queue = PrintQueue(printer: printer, storageURL: url, clock: clock)
        let first = queue.enqueue(composite(), copies: 1)
        _ = queue.enqueue(composite(), copies: 1)
        await clock.settle()
        #expect(queue.items.first?.status == .printing)
        queue.stop()
        await clock.advance(by: .seconds(10))
        #expect(printer.calls == [first.composite.id])
        #expect(queue.items.map(\.status) == [.done, .waiting])
        #expect(!queue.isPaused)

        let reloaded = PrintQueue(printer: ScriptedPrinter(clock: clock), storageURL: url, clock: clock)
        #expect(!reloaded.isPaused)
        #expect(reloaded.items.contains { $0.status == .waiting })
        reloaded.stop()
    }

    @Test func pausingMidPrintKeepsTheRemainingCopiesInPlace() async {
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        let queue = PrintQueue(printer: printer, clock: clock)
        let first = queue.enqueue(composite(), copies: 2)
        let second = queue.enqueue(composite(), copies: 1)
        await clock.settle()
        queue.pause()
        await clock.advance(by: .seconds(5))
        #expect(printer.calls == [first.composite.id])
        #expect(queue.items.map(\.status) == [.waiting, .waiting])
        #expect(queue.position(of: first.id) == 1)
        #expect(queue.estimatedWait(of: first.id) == .seconds(PrintQueue.secondsPerSheet))

        queue.resume()
        await clock.advance(by: .seconds(5))
        #expect(printer.calls == [first.composite.id, first.composite.id, second.composite.id])
        #expect(queue.items.map(\.status) == [.done, .done])
    }

    @Test func pausingAnIdleQueueAndRepeatedCallsAreHarmless() async {
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        let queue = PrintQueue(printer: printer, clock: clock)
        queue.resume()
        queue.pause()
        queue.pause()
        let job = queue.enqueue(composite(), copies: 1)
        await clock.advance(by: .seconds(3))
        #expect(printer.calls.isEmpty)
        #expect(queue.items.first?.status == .waiting)
        queue.resume()
        queue.resume()
        await clock.advance(by: .seconds(3))
        #expect(printer.calls == [job.composite.id])
        #expect(printer.maximumInFlight == 1)
    }

    @Test func thePausedFlagSurvivesARelaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-paused-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = root.appendingPathComponent("print-queue.json")
        let clock = TestClock()
        let offline = ScriptedPrinter(clock: clock)
        offline.status = .offline
        let queue = PrintQueue(printer: offline, storageURL: storage, clock: clock)
        queue.pause()
        let first = queue.enqueue(composite(root.appendingPathComponent("Events/one/Composites")), copies: 1)
        let second = queue.enqueue(composite(root.appendingPathComponent("Events/one/Composites")), copies: 1)

        let ready = ScriptedPrinter(clock: clock)
        let reopened = PrintQueue(printer: ready, storageURL: storage, clock: clock)
        #expect(reopened.persistenceError == nil)
        #expect(reopened.isPaused)
        await clock.advance(by: .seconds(5))
        #expect(ready.calls.isEmpty)
        #expect(reopened.items.map(\.id) == [first.id, second.id])

        reopened.resume()
        await clock.advance(by: .seconds(5))
        #expect(ready.calls == [first.composite.id, second.composite.id])
        let resumed = PrintQueue(printer: ScriptedPrinter(clock: clock), storageURL: storage, clock: clock)
        #expect(!resumed.isPaused)
    }

    @Test func threeFailuresThenRetryAndCancel() async {
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        printer.failuresRemaining = 3
        let queue = PrintQueue(printer: printer, clock: clock)
        let first = queue.enqueue(composite(), copies: 1)
        let second = queue.enqueue(composite(), copies: 1)
        await clock.advance(by: .seconds(4))
        #expect(printer.calls.count == 3)
        #expect(queue.isFailing)
        #expect(queue.failedItems.map(\.id) == [first.id])
        queue.cancel(second.id)
        #expect(queue.items.count == 1)
        queue.retry(first.id)
        await clock.advance(by: .seconds(1))
        #expect(queue.items.first?.status == .done)
        #expect(!queue.isFailing)
    }

    @Test func printerFailureWaitsForReady() async {
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        printer.onPrint = { printer.status = .outOfPaper }
        printer.failuresRemaining = 1
        let queue = PrintQueue(printer: printer, clock: clock)
        let job = queue.enqueue(composite(), copies: 1)
        await clock.advance(by: .seconds(2))
        #expect(queue.items.first?.status == .waiting)
        #expect(printer.calls.count == 1)
        printer.onPrint = nil
        printer.status = .ready
        await clock.settle()
        await clock.advance(by: .seconds(1))
        #expect(queue.items.first?.id == job.id)
        #expect(queue.items.first?.status == .done)
    }

    @Test func enqueueDuringPrintDoesNotStartSecondWorker() async {
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        let queue = PrintQueue(printer: printer, clock: clock)
        let first = queue.enqueue(composite(), copies: 1)
        await clock.settle()
        let second = queue.enqueue(composite(), copies: 1)
        #expect(printer.calls == [first.composite.id])
        await clock.advance(by: .seconds(2))
        #expect(printer.calls == [first.composite.id, second.composite.id])
        #expect(printer.maximumInFlight == 1)
    }

    @Test func persistenceRebasesPathsAndRestartsPrinting() async throws {
        let oldRoot = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-old-\(UUID())")
        let newRoot = FileManager.default.temporaryDirectory.appendingPathComponent("PrintQueue-new-\(UUID())")
        let oldURL = oldRoot.appendingPathComponent("print-queue.json")
        let clock = TestClock()
        let printer = ScriptedPrinter(clock: clock)
        let queue = PrintQueue(printer: printer, storageURL: oldURL, clock: clock)
        let source = composite(oldRoot.appendingPathComponent("Events/one/Composites"))
        _ = queue.enqueue(source, copies: 2)
        await clock.settle()
        #expect(queue.items.first?.status == .printing)
        try FileManager.default.createDirectory(at: newRoot, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: oldURL, to: newRoot.appendingPathComponent("print-queue.json"))
        let pausedPrinter = ScriptedPrinter(clock: clock)
        pausedPrinter.status = .offline
        let reopened = PrintQueue(printer: pausedPrinter,
                                  storageURL: newRoot.appendingPathComponent("print-queue.json"), clock: clock)
        #expect(reopened.items.first?.status == .waiting)
        #expect(reopened.items.first?.composite.fileURL == newRoot.appendingPathComponent("Events/one/Composites/\(source.fileURL.lastPathComponent)"))
        pausedPrinter.status = .ready
        await clock.settle()
        await clock.advance(by: .seconds(2))
        #expect(reopened.items.first?.status == .done)
    }
}
