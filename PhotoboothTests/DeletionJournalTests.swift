import Foundation
import Testing
@testable import PhotoboothPOC

@MainActor
private final class JournalPhotos: PhotosLibraryAccess {
    var library: [String] = []
    var deleted: [String] = []
    var calls = 0
    var deletionError: Error?
    var beforeDelete: (() async -> Void)?
    func authorize() async -> Bool { true }
    func existing(_ ids: [String]) -> [String] { ids.filter(library.contains) }
    func ids(createdFrom start: Date, to end: Date, videos: Bool) -> [String] { [] }
    func delete(_ ids: [String]) async throws {
        calls += 1
        await beforeDelete?()
        if let deletionError { throw deletionError }
        deleted += ids
        library.removeAll(where: ids.contains)
    }
}

/// Interruption fixtures for the deletion journal: copy the storage root at a checkpoint,
/// exactly like the Print Queue's restart tests, then replay the copy as a relaunch would.
@MainActor
struct DeletionJournalTests {
    enum Kind: String, CaseIterable { case gif, message }

    @MainActor
    private struct Fixture {
        let store: EventStore
        let item: DeletableItem
        let index: PhotoLibraryIndex
        let photos: JournalPhotos
        let key: String
        let snapshot: URL

        var root: URL { store.rootURL }
        var indexURL: URL { root.appendingPathComponent("idx.json") }
        var metadataURL: URL {
            item.fileURL.deletingLastPathComponent().appendingPathComponent("\(item.id.uuidString).json")
        }

        func inSnapshot(_ url: URL) -> URL {
            url.rebased(from: root, to: snapshot)
        }

        func deleter() -> EverywhereDeleter {
            EverywhereDeleter(store: store, printQueue: PrintQueue(printer: FakePhotoPrinter(clock: TestClock())),
                              index: index, photos: photos)
        }

        func takeSnapshot() {
            try? FileManager.default.removeItem(at: snapshot)
            try? FileManager.default.copyItem(at: root, to: snapshot)
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: snapshot)
        }
    }

    private func makeStore() -> EventStore {
        let root = TestPaths.privateTemporary.appendingPathComponent("Journal-\(UUID().uuidString)")
        return EventStore(rootURL: root, defaults: UserDefaults(suiteName: "Journal-\(UUID().uuidString)")!, defaultEventName: "Jess")
    }

    private func makeFixture(_ kind: Kind, store: EventStore? = nil) throws -> Fixture {
        let store = store ?? makeStore()
        let item: DeletableItem
        let key: String
        switch kind {
        case .gif:
            let data = Data("gif-\(UUID())".utf8)
            item = .gif(try store.saveGif(data: data, style: .stopMotion))
            key = PhotoLibraryIndex.digest(data)
        case .message:
            let temp = TestPaths.privateTemporary.appendingPathComponent("\(UUID().uuidString).mov")
            try Data("movie".utf8).write(to: temp)
            let message = try store.importGuestbookMessage(GuestbookMessage(fileURL: temp, duration: 4))
            item = .message(message)
            key = PhotoLibraryIndex.fileKey(message.fileURL)
        }
        let index = PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json"))
        index.record(key: key, assetID: "copy")
        try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: item.fileURL.lastPathComponent,
                                            kind: .gif, eventID: store.event.id))
        let photos = JournalPhotos()
        photos.library = ["copy", "unrelated"]
        let snapshot = TestPaths.privateTemporary.appendingPathComponent("Journal-snapshot-\(UUID().uuidString)")
        return Fixture(store: store, item: item, index: index, photos: photos, key: key, snapshot: snapshot)
    }

    private func shareRecords(in eventDirectory: URL) throws -> [ShareRecord] {
        let url = eventDirectory.appendingPathComponent(EventStore.shareRecordsFileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([ShareRecord].self, from: Data(contentsOf: url))
    }

    private func journalFile(_ root: URL, item: UUID) -> URL {
        DeletionJournal(rootURL: root).url(forItem: item)
    }

    // MARK: Interruption after each step

    static let checkpoints: [DeletionJournal.Checkpoint] = [.written, .done(.media), .done(.shareRecords), .done(.photosIndex)]

    @Test(arguments: Kind.allCases, checkpoints)
    func replayFinishesTheLocalStepsAndLeavesTheSelectedPhotosCopies(kind: Kind, checkpoint: DeletionJournal.Checkpoint) async throws {
        let f = try makeFixture(kind)
        defer { f.cleanUp() }
        let deleter = f.deleter()
        deleter.afterStep = { if $0 == checkpoint { f.takeSnapshot() } }
        let plan = await deleter.plan(for: f.item)
        let outcome = try await deleter.delete(plan, photoIDs: ["copy"])
        #expect(outcome == .deleted)
        #expect(f.photos.deleted == ["copy"])
        // The live deletion itself finished and left nothing behind.
        #expect(!FileManager.default.fileExists(atPath: f.item.fileURL.path))
        #expect(!FileManager.default.fileExists(atPath: journalFile(f.root, item: f.item.id).path))
        #expect(FileManager.default.fileExists(atPath: f.snapshot.path))

        let replayIndex = PhotoLibraryIndex(url: f.inSnapshot(f.indexURL))
        let report = DeletionJournal(rootURL: f.snapshot).replay(index: replayIndex)

        #expect(report.problems.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(f.item.fileURL).path))
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(f.metadataURL).path))
        #expect(try shareRecords(in: f.inSnapshot(f.store.eventDirectory)).isEmpty)
        #expect(replayIndex.assetIDs(forKey: f.key).isEmpty)
        #expect(replayIndex.persistenceError == nil)
        #expect(f.photos.calls == 1)
        let left = DeletionJournal(rootURL: f.snapshot).entries()
        #expect(left.map(\.itemID) == [f.item.id])
        #expect(left.first?.photosLeftBehind == ["copy"])
        #expect(left.first?.localStepsDone == true)
        // A second relaunch changes nothing: the entry only waits on Photos.
        #expect(DeletionJournal(rootURL: f.snapshot).replay(index: replayIndex).problems.isEmpty)
        #expect(DeletionJournal(rootURL: f.snapshot).entries().map(\.itemID) == [f.item.id])
    }

    @Test(arguments: Kind.allCases)
    func withoutSelectedPhotosCopiesReplayRemovesTheEntry(kind: Kind) async throws {
        let f = try makeFixture(kind)
        defer { f.cleanUp() }
        let deleter = f.deleter()
        deleter.afterStep = { if $0 == .written { f.takeSnapshot() } }
        try await deleter.delete(await deleter.plan(for: f.item), photoIDs: [])
        #expect(f.photos.calls == 0)

        let report = DeletionJournal(rootURL: f.snapshot).replay(index: PhotoLibraryIndex(url: f.inSnapshot(f.indexURL)))

        #expect(report.problems.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(f.item.fileURL).path))
        #expect(try shareRecords(in: f.inSnapshot(f.store.eventDirectory)).isEmpty)
        #expect(DeletionJournal(rootURL: f.snapshot).entries().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: journalFile(f.snapshot, item: f.item.id).path))
    }

    @Test func aKillDuringThePhotosConfirmationLeavesOnlyThePhotosCopies() async throws {
        let f = try makeFixture(.gif)
        defer { f.cleanUp() }
        // The app is killed while iOS shows the confirmation: the snapshot is the disk at that moment.
        f.photos.beforeDelete = { f.takeSnapshot() }
        let deleter = f.deleter()
        try await deleter.delete(await deleter.plan(for: f.item), photoIDs: ["copy"])

        let relaunched = EventStore(rootURL: f.snapshot, defaults: UserDefaults(suiteName: "Journal-\(UUID().uuidString)")!)
        let replayIndex = PhotoLibraryIndex(url: f.inSnapshot(f.indexURL))
        let report = relaunched.replayDeletionJournal(index: replayIndex)

        #expect(report.problems.isEmpty)
        #expect(relaunched.gifs().isEmpty)
        #expect(relaunched.shareRecords(forEvent: relaunched.event.id).isEmpty)
        #expect(replayIndex.assetIDs(forKey: f.key).isEmpty)
        #expect(DeletionJournal(rootURL: f.snapshot).entries().first?.photosLeftBehind == ["copy"])
        #expect(relaunched.saveErrors.unacknowledged.contains { $0.message.contains("left in the Photos app") })
        // Reported once, not on every launch.
        let count = relaunched.saveErrors.entries.count
        relaunched.replayDeletionJournal(index: replayIndex)
        #expect(relaunched.saveErrors.entries.count == count)
        #expect(f.photos.calls == 1)
    }

    // MARK: Protected Event

    @Test func aProtectedGifIsReplayedWhileLockedWithAnotherEventCurrent() async throws {
        let store = makeStore()
        store.vaultIterations = EventVaultTests.iterations
        _ = try await store.startProtectedEvent(named: "Secret", password: "correct horse")
        let protectedID = store.event.id
        #expect(store.vaultState == .locked)
        let f = try makeFixture(.gif, store: store)
        defer { f.cleanUp() }
        let other = try store.saveGif(data: Data("other".utf8), style: .boomerang)
        let sealed = try #require(store.sealedFileURL(id: f.item.id))
        let otherSealed = try #require(store.sealedFileURL(id: other.id))
        let deleter = f.deleter()
        deleter.afterStep = { if $0 == .written { f.takeSnapshot() } }
        try await deleter.delete(await deleter.plan(for: f.item), photoIDs: [])
        #expect(!FileManager.default.fileExists(atPath: sealed.path))

        let relaunched = EventStore(rootURL: f.snapshot, defaults: UserDefaults(suiteName: "Journal-\(UUID().uuidString)")!)
        relaunched.startNewEvent(named: "Next party")
        #expect(relaunched.event.id != protectedID)
        let report = relaunched.replayDeletionJournal(index: PhotoLibraryIndex(url: f.inSnapshot(f.indexURL)))

        #expect(report.problems.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(sealed).path))
        #expect(FileManager.default.fileExists(atPath: f.inSnapshot(otherSealed).path))
        #expect(try shareRecords(in: f.inSnapshot(store.eventDirectory)).isEmpty)
        #expect(DeletionJournal(rootURL: f.snapshot).entries().isEmpty)
        relaunched.switchToEvent(id: protectedID)
        #expect(relaunched.vaultState == .locked)
    }

    // MARK: Stores that can't save

    @Test func anUnreadablePhotosIndexKeepsTheEntryUntilItIsRepaired() async throws {
        let f = try makeFixture(.message)
        defer { f.cleanUp() }
        let deleter = f.deleter()
        deleter.afterStep = { if $0 == .written { f.takeSnapshot() } }
        try await deleter.delete(await deleter.plan(for: f.item), photoIDs: [])
        let snapshotIndex = f.inSnapshot(f.indexURL)
        let saved = try Data(contentsOf: snapshotIndex)
        try Data("not JSON".utf8).write(to: snapshotIndex)
        let index = PhotoLibraryIndex(url: snapshotIndex)
        #expect(index.persistenceError != nil)
        let history = SaveErrorHistory(url: f.snapshot.appendingPathComponent("history.json"))

        let blocked = DeletionJournal(rootURL: f.snapshot).replay(index: index, history: history)

        #expect(blocked.problems.count == 1)
        #expect(blocked.problems.first?.contains(
            "Couldn't finish deleting a Guestbook Message from an Event: the Photos index entries are left (") == true)
        #expect(history.unacknowledged.contains { $0.message.contains("Relaunch") })
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(f.item.fileURL).path))
        #expect(try shareRecords(in: f.inSnapshot(f.store.eventDirectory)).isEmpty)
        let kept = try #require(DeletionJournal(rootURL: f.snapshot).entries().first)
        #expect(!kept.localStepsDone)
        #expect(try Data(contentsOf: snapshotIndex) == Data("not JSON".utf8))

        try saved.write(to: snapshotIndex)
        index.retryPersistence()
        #expect(index.persistenceError == nil)
        #expect(index.assetIDs(forKey: f.key) == ["copy"])
        let repaired = DeletionJournal(rootURL: f.snapshot).replay(index: index, history: history)

        #expect(repaired.problems.isEmpty)
        #expect(index.assetIDs(forKey: f.key).isEmpty)
        #expect(DeletionJournal(rootURL: f.snapshot).entries().isEmpty)
    }

    @Test func aShareRecordWriteFailureLeavesTheEntryForReplay() async throws {
        let f = try makeFixture(.gif)
        defer { f.cleanUp() }
        let eventDirectory = f.store.eventDirectory
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: eventDirectory.path) }
        let deleter = f.deleter()
        // The Event folder becomes read-only once the media is gone, so `ShareRecords.json` can't be replaced.
        deleter.afterStep = {
            if $0 == .done(.media) {
                try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: eventDirectory.path)
            }
        }
        let plan = await deleter.plan(for: f.item)
        await #expect(throws: EverywhereDeleter.DeletionError.self) {
            try await deleter.delete(plan, photoIDs: ["copy"])
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: eventDirectory.path)
        #expect(!FileManager.default.fileExists(atPath: f.item.fileURL.path))
        #expect(f.store.shareRecords(forEvent: f.store.event.id).count == 1)
        #expect(f.photos.calls == 0)
        let entry = try #require(DeletionJournal(rootURL: f.root).entries().first)
        #expect(!entry.localStepsDone)
        #expect(f.store.saveErrors.unacknowledged.contains { $0.message.contains("Relaunch") })

        let report = f.store.replayDeletionJournal(index: f.index)

        #expect(report.problems.isEmpty)
        #expect(f.store.shareRecords(forEvent: f.store.event.id).isEmpty)
        #expect(f.index.assetIDs(forKey: f.key).isEmpty)
        // Photos was never reached: the selected copy is left behind, never deleted by replay.
        #expect(DeletionJournal(rootURL: f.root).entries().first?.photosLeftBehind == ["copy"])
        #expect(f.photos.calls == 0)
    }

    @Test func aMediaFailureRecordsOneMessageSayingWhatIsLeft() async throws {
        let f = try makeFixture(.gif)
        defer { f.cleanUp() }
        let gifs = f.item.fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gifs.path) }
        let deleter = f.deleter()
        // The GIFs folder becomes read-only once the entry is written, so the metadata can't be removed.
        deleter.afterStep = {
            if $0 == .written { try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: gifs.path) }
        }
        let plan = await deleter.plan(for: f.item)
        let before = f.store.saveErrors.unacknowledged.count
        await #expect(throws: EverywhereDeleter.DeletionError.self) {
            try await deleter.delete(plan, photoIDs: ["copy"])
        }

        // The journal's message only, not the store's as well.
        #expect(f.store.saveErrors.unacknowledged.count == before + 1)
        #expect(f.store.saveErrors.unacknowledged.last?.message.hasPrefix("Couldn't finish deleting a GIF from \"Jess\": "
            + "the media file, the \"Email me\" requests, the Photos index entries are left (") == true)
    }

    @Test func whatIsLeftAgreesWithItsVerb() {
        func left(_ actions: [DeletionJournal.Action]) -> String {
            DeletionJournal.leftText(DeletionJournal.Entry(itemID: UUID(), eventID: UUID(), noun: "photo",
                                                           steps: actions.map { .init(action: $0) }))
        }
        #expect(left([.printQueue]) == "the Prints in the Print Queue are left")
        #expect(left([.originalShots(compositeID: UUID())]) == "the Original Shots are left")
        #expect(left([.files(paths: ["x"])]) == "the media file is left")
        #expect(left([.event(.folder)]) == "the Event folder is left")
        #expect(left([.files(paths: ["x"]), .photos(assetIDs: ["copy"])]) == "the media file is left")
        #expect(DeletionJournal.phrase("photo") == "a Composite")
        #expect(DeletionJournal.phrase("message") == "a Guestbook Message")
        #expect(DeletionJournal.phrase("GIF") == "a GIF")
        #expect(DeletionJournal.phrase("Event") == "an Event")
    }

    @Test func deleteEverywhereRefusesAnItemWhoseEntryHasUnfinishedLocalSteps() async throws {
        let f = try makeFixture(.gif)
        defer { f.cleanUp() }
        let folder = f.item.fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        let deleter = f.deleter()
        let plan = await deleter.plan(for: f.item)
        await #expect(throws: (any Error).self) { try await deleter.delete(plan, photoIDs: ["copy"]) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        #expect(FileManager.default.fileExists(atPath: f.item.fileURL.path))
        #expect(DeletionJournal(rootURL: f.root).blocksDeletion(ofItem: f.item.id))

        do {
            try await deleter.delete(await deleter.plan(for: f.item), photoIDs: ["copy"])
            Issue.record("A second deletion must wait for the unfinished entry")
        } catch {
            #expect(error as? EverywhereDeleter.DeletionError == .unfinishedDeletion)
        }
        #expect(f.photos.calls == 0)

        #expect(f.store.replayDeletionJournal(index: f.index).problems.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.item.fileURL.path))
        #expect(f.store.gifs().isEmpty)
        #expect(!DeletionJournal(rootURL: f.root).blocksDeletion(ofItem: f.item.id))
    }

    // MARK: A Composite and its Prints

    @MainActor
    private final class PrintFixture {
        let store: EventStore
        let composite: Composite
        let unrelated: Composite
        let index: PhotoLibraryIndex
        let photos = JournalPhotos()
        let clock = TestClock()
        let printer: FakePhotoPrinter
        let queue: PrintQueue
        let waiting: Print
        let later: Print
        let key: String
        let shotKey = PhotoLibraryIndex.digest(Data("camera-shot".utf8))
        let snapshot = TestPaths.privateTemporary.appendingPathComponent("Journal-snapshot-\(UUID().uuidString)")

        var root: URL { store.rootURL }
        var indexURL: URL { root.appendingPathComponent("idx.json") }
        var queueURL: URL { root.appendingPathComponent(PrintQueue.fileName) }

        /// A Composite with a waiting Print, then a later unrelated Print, a share record and indexed
        /// Photos copies (its own and a Shot's, linked through `compositeShots`). The printer is offline.
        init(store: EventStore) throws {
            self.store = store
            let jpeg = Data("composite-\(UUID())".utf8)
            let saved = try store.saveComposite(jpegData: jpeg, layout: BuiltInLayouts.all[0])
            composite = saved
            unrelated = try store.saveComposite(jpegData: Data("unrelated-\(UUID())".utf8), layout: BuiltInLayouts.all[0])
            key = PhotoLibraryIndex.digest(jpeg)
            index = PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json"))
            index.record(key: key, assetID: "copy")
            index.record(key: shotKey, assetID: "shot")
            index.link(compositeID: saved.id, shotDigests: [shotKey])
            try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: saved.fileURL.lastPathComponent,
                                                kind: .photo, eventID: store.event.id))
            photos.library = ["copy", "shot", "unrelated"]
            printer = FakePhotoPrinter(clock: clock)
            printer.printDuration = .seconds(1)
            printer.status = .offline
            queue = PrintQueue(printer: printer, storageURL: store.rootURL.appendingPathComponent(PrintQueue.fileName), clock: clock)
            // As the Print Queue keeps them: a Protected Event's Composite by its sealed file.
            waiting = queue.enqueue(store.printable(saved, event: store.event), copies: 1)
            later = queue.enqueue(store.printable(unrelated, event: store.event), copies: 1)
        }

        func deleter() -> EverywhereDeleter {
            EverywhereDeleter(store: store, printQueue: queue, index: index, photos: photos)
        }

        func inSnapshot(_ url: URL) -> URL {
            url.rebased(from: root, to: snapshot)
        }

        func takeSnapshot() {
            try? FileManager.default.removeItem(at: snapshot)
            try? FileManager.default.copyItem(at: root, to: snapshot)
        }

        /// A relaunch from `root`, in launch order: replay, then the Print Queue (offline) with the
        /// Composites replay couldn't finish held.
        func relaunch(from root: URL) -> (DeletionJournal.Report, PrintQueue, FakePhotoPrinter, PhotoLibraryIndex) {
            let index = PhotoLibraryIndex(url: root.appendingPathComponent("idx.json"))
            let report = DeletionJournal(rootURL: root).replay(index: index)
            let printer = FakePhotoPrinter(clock: clock)
            printer.printDuration = .seconds(1)
            printer.status = .offline
            let queue = PrintQueue(printer: printer, storageURL: root.appendingPathComponent(PrintQueue.fileName), clock: clock,
                                   heldComposites: DeletionJournal(rootURL: root).heldItems())
            return (report, queue, printer, index)
        }

        func cleanUp() {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: snapshot)
        }
    }

    static let compositeCheckpoints: [DeletionJournal.Checkpoint] =
        [.written, .done(.printQueue), .done(.media), .done(.shareRecords), .done(.photosIndex)]

    /// Forward replaces the Print Queue's restart behaviour: the legacy-intent tests in PrintQueueTests
    /// restore a Print whose file survived; through Delete everywhere a relaunch finishes the deletion.
    @Test(arguments: compositeCheckpoints)
    func aRelaunchFinishesDeletingACompositeAndNeverPrintsIt(checkpoint: DeletionJournal.Checkpoint) async throws {
        let f = try PrintFixture(store: makeStore())
        defer { f.cleanUp() }
        let deleter = f.deleter()
        deleter.afterStep = { if $0 == checkpoint { f.takeSnapshot() } }
        let plan = await deleter.plan(for: .composite(f.composite))
        #expect(plan.waitingPrints == [f.waiting.id])
        let outcome = try await deleter.delete(plan, photoIDs: ["copy", "shot"])
        #expect(outcome == .deleted)
        #expect(f.queue.items.map(\.id) == [f.later.id])
        #expect(!FileManager.default.fileExists(atPath: f.composite.fileURL.path))

        let (report, queue, printer, index) = f.relaunch(from: f.snapshot)

        #expect(report.problems.isEmpty)
        #expect(queue.items.map(\.id) == [f.later.id])
        #expect(queue.position(of: f.later.id) == 1)
        #expect(queue.persistenceError == nil)
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(f.composite.fileURL).path))
        let metadata = f.composite.fileURL.deletingLastPathComponent().appendingPathComponent("\(f.composite.id.uuidString).json")
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(metadata).path))
        #expect(FileManager.default.fileExists(atPath: f.inSnapshot(f.unrelated.fileURL).path))
        #expect(try shareRecords(in: f.inSnapshot(f.store.eventDirectory)).isEmpty)
        #expect(index.assetIDs(forKey: f.key).isEmpty)
        #expect(index.assetIDs(forKey: f.shotKey).isEmpty)
        #expect(index.shotDigests(forComposite: f.composite.id).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(f.queueURL).appendingPathExtension("deletion.json").path))
        #expect(DeletionJournal(rootURL: f.snapshot).entries().first?.photosLeftBehind == ["copy", "shot"])
        #expect(f.photos.calls == 1)

        printer.status = .ready
        await f.clock.advance(by: .seconds(10))
        #expect(printer.printedCompositeIDs == [f.unrelated.id])
    }

    @Test func aLegacyIntentBesideTheQueueIsStillReconciledAfterReplay() async throws {
        let f = try PrintFixture(store: makeStore())
        defer { f.cleanUp() }
        // An older build's deletion, stopped after it saved its intent and the queue but before the file went.
        // Nothing writes one now, so it is built as that build left it.
        f.queue.stop()
        let source = try DeletionJournal(rootURL: f.root).relativePath(for: f.waiting.composite.fileURL)
        try LegacyPrintQueueIntent.write(storage: f.queueURL, removing: [f.waiting.id], sources: [.init(path: source)])
        f.takeSnapshot()
        #expect(FileManager.default.fileExists(atPath: f.inSnapshot(f.queueURL).appendingPathExtension("deletion.json").path))

        let (report, queue, _, _) = f.relaunch(from: f.snapshot)

        // As before the journal: the file survived, so its Print comes back in its FIFO place.
        #expect(report.problems.isEmpty)
        #expect(queue.items.map(\.id) == [f.waiting.id, f.later.id])
        #expect(queue.persistenceError == nil)
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(f.queueURL).appendingPathExtension("deletion.json").path))
    }

    @Test func aProtectedCompositeWhosePrintWaitsForUnlockIsReplayedWhileLocked() async throws {
        let store = makeStore()
        store.vaultIterations = EventVaultTests.iterations
        _ = try await store.startProtectedEvent(named: "Secret", password: "correct horse")
        let protectedID = store.event.id
        #expect(store.vaultState == .locked)
        let f = try PrintFixture(store: store)
        defer { f.cleanUp() }
        let sealed = try #require(store.sealedFileURL(id: f.composite.id))
        let otherSealed = try #require(store.sealedFileURL(id: f.unrelated.id))
        #expect(f.waiting.composite.fileURL == sealed)
        let deleter = f.deleter()
        deleter.afterStep = { if $0 == .written { f.takeSnapshot() } }
        try await deleter.delete(await deleter.plan(for: .composite(f.composite)), photoIDs: [])
        #expect(!FileManager.default.fileExists(atPath: sealed.path))

        let relaunched = EventStore(rootURL: f.snapshot, defaults: UserDefaults(suiteName: "Journal-\(UUID().uuidString)")!)
        relaunched.startNewEvent(named: "Next party")
        #expect(relaunched.event.id != protectedID)
        let report = relaunched.replayDeletionJournal(index: PhotoLibraryIndex(url: f.inSnapshot(f.indexURL)))
        let queue = PrintQueue(printer: FakePhotoPrinter(clock: f.clock), storageURL: f.inSnapshot(f.queueURL), clock: f.clock,
                               heldComposites: DeletionJournal(rootURL: f.snapshot).heldItems())

        #expect(report.problems.isEmpty)
        #expect(!queue.items.contains { $0.composite.id == f.composite.id })
        #expect(queue.items.map(\.id) == [f.later.id])
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(sealed).path))
        #expect(FileManager.default.fileExists(atPath: f.inSnapshot(otherSealed).path))
        #expect(DeletionJournal(rootURL: f.snapshot).entries().isEmpty)
        relaunched.switchToEvent(id: protectedID)
        #expect(relaunched.vaultState == .locked)
    }

    @Test func aPrintQueueSaveFailureKeepsThePrintsHeldUntilAReplayFinishes() async throws {
        let f = try PrintFixture(store: makeStore())
        defer { f.cleanUp() }
        let deleter = f.deleter()
        let plan = await deleter.plan(for: .composite(f.composite))
        // The root becomes read-only, so `print-queue.json` can't be replaced; the journal's folder stays writable.
        try FileManager.default.createDirectory(at: DeletionJournal(rootURL: f.root).directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: f.root.path)
        await #expect(throws: EverywhereDeleter.DeletionError.self) {
            try await deleter.delete(plan, photoIDs: ["copy"])
        }
        // Dropped from this session's queue anyway, but nothing else went.
        #expect(f.queue.items.map(\.id) == [f.later.id])
        #expect(FileManager.default.fileExists(atPath: f.composite.fileURL.path))
        #expect(f.photos.calls == 0)

        // A relaunch that still can't save the queue: the entry stays, and its Print is never sent.
        let (blocked, heldQueue, heldPrinter, _) = f.relaunch(from: f.root)
        #expect(blocked.problems.count == 1)
        #expect(heldQueue.items.map(\.id) == [f.waiting.id, f.later.id])
        #expect(!heldQueue.canCancel(f.waiting.id))
        heldPrinter.status = .ready
        await f.clock.advance(by: .seconds(10))
        #expect(heldPrinter.printedCompositeIDs == [f.unrelated.id])
        heldQueue.stop()

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.root.path)
        let (repaired, queue, _, index) = f.relaunch(from: f.root)
        #expect(repaired.problems.isEmpty)
        #expect(!queue.items.contains { $0.id == f.waiting.id })
        #expect(!FileManager.default.fileExists(atPath: f.composite.fileURL.path))
        #expect(index.assetIDs(forKey: f.key).isEmpty)
        #expect(DeletionJournal(rootURL: f.root).entries().first?.photosLeftBehind == ["copy"])
    }

    // MARK: Invalid entries

    @Test(arguments: ["corrupt", "escapingPath", "otherEventPath", "mediaFolder", "eventFile"])
    func invalidEntriesAreKeptTouchNothingAndAreReported(fault: String) async throws {
        let f = try makeFixture(.gif)
        defer { f.cleanUp() }
        let deleter = f.deleter()
        deleter.afterStep = { if $0 == .written { f.takeSnapshot() } }
        try await deleter.delete(await deleter.plan(for: f.item), photoIDs: ["copy"])
        let url = journalFile(f.snapshot, item: f.item.id)
        let evidence: Data
        if fault == "corrupt" {
            evidence = Data("{ not JSON".utf8)
        } else {
            var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            var steps = try #require(json["steps"] as? [[String: Any]])
            var action = try #require(steps[0]["action"] as? [String: Any])
            var files = try #require(action["files"] as? [String: Any])
            var paths = try #require(files["paths"] as? [String])
            let event = f.store.event.id.uuidString
            // A path that would remove a whole folder, or the Event's own file, is refused like one outside it.
            paths[paths.count - 1] = ["escapingPath": "../outside.gif", "otherEventPath": "Events/\(UUID().uuidString)/Gifs/x.gif",
                                      "mediaFolder": "Events/\(event)/Gifs", "eventFile": "Events/\(event)/event.json"][fault]!
            files["paths"] = paths
            action["files"] = files
            steps[0]["action"] = action
            json["steps"] = steps
            evidence = try JSONSerialization.data(withJSONObject: json)
        }
        try evidence.write(to: url)
        let history = SaveErrorHistory(url: f.snapshot.appendingPathComponent("history.json"))
        let index = PhotoLibraryIndex(url: f.inSnapshot(f.indexURL))

        let report = DeletionJournal(rootURL: f.snapshot).replay(index: index, history: history)

        #expect(report.problems.count == 1)
        #expect(history.unacknowledged.count == 1)
        #expect(try Data(contentsOf: url) == evidence)
        #expect(FileManager.default.fileExists(atPath: f.inSnapshot(f.item.fileURL).path))
        #expect(FileManager.default.fileExists(atPath: f.inSnapshot(f.metadataURL).path))
        #expect(try shareRecords(in: f.inSnapshot(f.store.eventDirectory)).count == 1)
        #expect(index.assetIDs(forKey: f.key) == ["copy"])
        #expect(DeletionJournal(rootURL: f.snapshot).blocksDeletion(ofItem: f.item.id))
    }
}
