import Foundation
import Testing
@testable import PhotoboothPOC

@MainActor
private final class OriginalsPhotos: PhotosLibraryAccess {
    var library: [String] = []
    var calls = 0
    var deletionError: Error?
    func authorize() async -> Bool { true }
    func existing(_ ids: [String]) -> [String] { ids.filter(library.contains) }
    func ids(createdFrom start: Date, to end: Date, videos: Bool) -> [String] { [] }
    func delete(_ ids: [String]) async throws {
        calls += 1
        if let deletionError { throw deletionError }
        library.removeAll(where: ids.contains)
    }
}

/// A Composite's Original Shots in its deletion journal entry: interruption
/// fixtures like `DeletionJournalTests`, copying the root at a checkpoint and replaying the copy.
/// Serialized: Protected Events share `SealedMediaCache.shared`.
@Suite(.serialized)
@MainActor
struct DeletionJournalOriginalsTests {
    @MainActor
    private final class Fixture {
        let store: EventStore
        let composite: Composite
        let unrelated: Composite
        let index: PhotoLibraryIndex
        let photos = OriginalsPhotos()
        let clock = TestClock()
        let queue: PrintQueue
        let waiting: Print
        let later: Print
        let key: String
        /// The Original Shot's digest, linked through `compositeShots` with the camera file's.
        var originalKey = ""
        let shotKey = PhotoLibraryIndex.digest(Data("camera-shot".utf8))
        let snapshot = TestPaths.privateTemporary.appendingPathComponent("Originals-snapshot-\(UUID().uuidString)")

        var root: URL { store.rootURL }
        var indexURL: URL { root.appendingPathComponent("idx.json") }
        var queueURL: URL { root.appendingPathComponent(PrintQueue.fileName) }
        var folder: URL { store.eventDirectory.appendingPathComponent(OriginalShot.folder(for: composite.id), isDirectory: true) }
        var unrelatedFolder: URL { store.eventDirectory.appendingPathComponent(OriginalShot.folder(for: unrelated.id), isDirectory: true) }

        /// A Composite with Original Shots, a waiting Print (then a later unrelated one), a share record and
        /// indexed Photos copies: its own, its camera Shot's and its Original Shot's. The printer is offline.
        static func make(store: EventStore) async throws -> Fixture {
            let f = try Fixture(store: store)
            let shot = Data("original-\(UUID())".utf8)
            #expect(await store.saveOriginals([Shot(imageData: shot)], for: f.composite).count == 1)
            #expect(await store.saveOriginals([Shot(imageData: Data("kept".utf8))], for: f.unrelated).count == 1)
            f.originalKey = PhotoLibraryIndex.digest(shot)
            f.index.record(key: f.originalKey, assetID: "original")
            f.index.link(compositeID: f.composite.id, shotDigests: [f.originalKey])
            #expect(FileManager.default.fileExists(atPath: f.folder.path))
            return f
        }

        private init(store: EventStore) throws {
            self.store = store
            let jpeg = Data("composite-\(UUID())".utf8)
            composite = try store.saveComposite(jpegData: jpeg, layout: BuiltInLayouts.all[0])
            unrelated = try store.saveComposite(jpegData: Data("unrelated-\(UUID())".utf8), layout: BuiltInLayouts.all[0])
            key = PhotoLibraryIndex.digest(jpeg)
            index = PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json"))
            index.record(key: key, assetID: "copy")
            index.record(key: shotKey, assetID: "shot")
            index.link(compositeID: composite.id, shotDigests: [shotKey])
            try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: composite.fileURL.lastPathComponent,
                                                kind: .photo, eventID: store.event.id))
            photos.library = ["copy", "shot", "original", "unrelated"]
            let printer = FakePhotoPrinter(clock: clock)
            printer.status = .offline
            queue = PrintQueue(printer: printer, storageURL: store.rootURL.appendingPathComponent(PrintQueue.fileName), clock: clock)
            waiting = queue.enqueue(store.printable(composite, event: store.event), copies: 1)
            later = queue.enqueue(store.printable(unrelated, event: store.event), copies: 1)
        }

        func deleter(originalsSave: @escaping @MainActor () -> Task<Void, Never>? = { nil }) -> EverywhereDeleter {
            EverywhereDeleter(store: store, printQueue: queue, index: index, photos: photos, originalsSave: originalsSave)
        }

        func inSnapshot(_ url: URL) -> URL {
            url.rebased(from: root, to: snapshot)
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
        let root = TestPaths.privateTemporary.appendingPathComponent("Originals-journal-\(UUID().uuidString)")
        return EventStore(rootURL: root, defaults: UserDefaults(suiteName: "Originals-journal-\(UUID().uuidString)")!,
                          defaultEventName: "Jess")
    }

    private func shareRecords(in eventDirectory: URL) throws -> [ShareRecord] {
        let url = eventDirectory.appendingPathComponent(EventStore.shareRecordsFileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([ShareRecord].self, from: Data(contentsOf: url))
    }

    static let checkpoints: [DeletionJournal.Checkpoint] =
        [.written, .done(.originalShots), .done(.printQueue), .done(.media), .done(.shareRecords), .done(.photosIndex)]

    // MARK: Interruption after each step

    @Test(arguments: checkpoints)
    func aRelaunchFinishesDeletingACompositeWithItsOriginalShots(checkpoint: DeletionJournal.Checkpoint) async throws {
        let f = try await Fixture.make(store: makeStore())
        defer { f.cleanUp() }
        let deleter = f.deleter()
        deleter.afterStep = { if $0 == checkpoint { f.takeSnapshot() } }
        let plan = await deleter.plan(for: .composite(f.composite))
        #expect(plan.indexKeys.contains(f.originalKey))
        #expect(plan.photos.contains(PhotosCandidate(id: "original", role: .cameraOriginal)))
        let outcome = try await deleter.delete(plan, photoIDs: ["copy", "shot", "original"])
        #expect(outcome == .deleted)
        #expect(!FileManager.default.fileExists(atPath: f.folder.path))
        #expect(FileManager.default.fileExists(atPath: f.snapshot.path))
        if checkpoint == .written {
            // The new part: the Original Shots are still there when the entry is written.
            #expect(FileManager.default.fileExists(atPath: f.inSnapshot(f.folder).path))
        }

        let index = PhotoLibraryIndex(url: f.inSnapshot(f.indexURL))
        let report = DeletionJournal(rootURL: f.snapshot).replay(index: index)
        let queue = PrintQueue(printer: FakePhotoPrinter(clock: f.clock), storageURL: f.inSnapshot(f.queueURL), clock: f.clock,
                               heldComposites: DeletionJournal(rootURL: f.snapshot).heldItems())

        #expect(report.problems.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(f.folder).path))
        #expect(FileManager.default.fileExists(atPath: f.inSnapshot(f.unrelatedFolder).path))
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(f.composite.fileURL).path))
        #expect(FileManager.default.fileExists(atPath: f.inSnapshot(f.unrelated.fileURL).path))
        #expect(queue.items.map(\.id) == [f.later.id])
        #expect(try shareRecords(in: f.inSnapshot(f.store.eventDirectory)).isEmpty)
        for key in [f.key, f.shotKey, f.originalKey] { #expect(index.assetIDs(forKey: key).isEmpty) }
        #expect(index.shotDigests(forComposite: f.composite.id).isEmpty)
        let left = DeletionJournal(rootURL: f.snapshot).entries()
        #expect(left.first?.localStepsDone == true)
        #expect(left.first?.photosLeftBehind == ["copy", "shot", "original"])
        #expect(f.photos.calls == 1)
    }

    @Test func theOriginalShotsStepComesFirst() async throws {
        let f = try await Fixture.make(store: makeStore())
        defer { f.cleanUp() }
        let deleter = f.deleter()
        var seen: [DeletionJournal.Checkpoint] = []
        deleter.afterStep = { seen.append($0) }
        try await deleter.delete(await deleter.plan(for: .composite(f.composite)), photoIDs: [])
        #expect(seen == Self.checkpoints)
    }

    // MARK: Protected Event

    @Test func aProtectedCompositesSealedOriginalShotsAreReplayedLockedWithAnotherEventCurrent() async throws {
        let store = makeStore()
        store.vaultIterations = EventVaultTests.iterations
        _ = try await store.startProtectedEvent(named: "Secret", password: "correct horse")
        let protectedID = store.event.id
        #expect(store.vaultState == .locked)
        let f = try await Fixture.make(store: store)
        defer { f.cleanUp() }
        let sealedOriginals = try FileManager.default.contentsOfDirectory(at: f.folder, includingPropertiesForKeys: nil)
        #expect(!sealedOriginals.isEmpty)
        #expect(sealedOriginals.allSatisfy { $0.pathExtension == SealedFile.fileExtension })
        let sealed = try #require(store.sealedFileURL(id: f.composite.id))
        let otherSealed = try #require(store.sealedFileURL(id: f.unrelated.id))
        let deleter = f.deleter()
        deleter.afterStep = { if $0 == .written { f.takeSnapshot() } }
        try await deleter.delete(await deleter.plan(for: .composite(f.composite)), photoIDs: [])
        #expect(!FileManager.default.fileExists(atPath: f.folder.path))
        #expect(FileManager.default.fileExists(atPath: f.inSnapshot(f.folder).path))

        let relaunched = EventStore(rootURL: f.snapshot, defaults: UserDefaults(suiteName: "Originals-journal-\(UUID().uuidString)")!)
        relaunched.startNewEvent(named: "Next party")
        #expect(relaunched.event.id != protectedID)
        let report = relaunched.replayDeletionJournal(index: PhotoLibraryIndex(url: f.inSnapshot(f.indexURL)))

        #expect(report.problems.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(f.folder).path))
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(sealed).path))
        #expect(FileManager.default.fileExists(atPath: f.inSnapshot(f.unrelatedFolder).path))
        #expect(FileManager.default.fileExists(atPath: f.inSnapshot(otherSealed).path))
        #expect(DeletionJournal(rootURL: f.snapshot).entries().isEmpty)
        relaunched.switchToEvent(id: protectedID)
        #expect(relaunched.vaultState == .locked)
    }

    // MARK: Idempotent and refused

    @Test func anOriginalShotsStepWhoseEventFolderIsAlreadyGoneCountsAsDone() async throws {
        let f = try await Fixture.make(store: makeStore())
        defer { f.cleanUp() }
        let deleter = f.deleter()
        deleter.afterStep = { if $0 == .written { f.takeSnapshot() } }
        try await deleter.delete(await deleter.plan(for: .composite(f.composite)), photoIDs: [])
        // The Event was deleted meanwhile, by an older build.
        try FileManager.default.removeItem(at: f.inSnapshot(f.store.eventDirectory))

        let report = DeletionJournal(rootURL: f.snapshot).replay(index: PhotoLibraryIndex(url: f.inSnapshot(f.indexURL)))

        #expect(report.problems.isEmpty)
        #expect(DeletionJournal(rootURL: f.snapshot).entries().isEmpty)
    }

    /// The step names its Composite, not a path, so a hand-edited entry can't name a wider folder.
    @Test func anOriginalShotsFailureRecordsOneMessageNamingTheComposite() async throws {
        let f = try await Fixture.make(store: makeStore())
        defer { f.cleanUp() }
        let originals = f.folder.deletingLastPathComponent()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: originals.path) }
        let deleter = f.deleter()
        let plan = await deleter.plan(for: .composite(f.composite))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: originals.path)
        let before = f.store.saveErrors.unacknowledged.count
        await #expect(throws: EverywhereDeleter.DeletionError.self) {
            try await deleter.delete(plan, photoIDs: ["copy"])
        }

        // The journal's message only, not the store's as well, and in the app's own words.
        #expect(f.store.saveErrors.unacknowledged.count == before + 1)
        #expect(f.store.saveErrors.unacknowledged.last?.message.hasPrefix("Couldn't finish deleting a Composite from \"Jess\": "
            + "the Original Shots, the Prints in the Print Queue, the media file, the \"Email me\" requests, "
            + "the Photos index entries are left (") == true)
        #expect(FileManager.default.fileExists(atPath: f.composite.fileURL.path))
    }

    @Test func anEntryStoresTheCompositeIDForItsOriginalShots() async throws {
        let f = try await Fixture.make(store: makeStore())
        defer { f.cleanUp() }
        let deleter = f.deleter()
        var written: DeletionJournal.Entry?
        deleter.afterStep = { if $0 == .written { written = DeletionJournal(rootURL: f.root).entries().first } }
        try await deleter.delete(await deleter.plan(for: .composite(f.composite)), photoIDs: [])
        #expect(written?.steps.first?.action == .originalShots(compositeID: f.composite.id))
        #expect(written?.steps.dropFirst().first?.action == .printQueue)
    }

    // MARK: A running Original Shots save

    @Test func aDeleteStartedWhileTheOriginalShotsSaveIsRunningWaitsForIt() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let composite = try store.saveComposite(jpegData: Data("just taken".utf8), layout: BuiltInLayouts.all[0])
        let folder = store.eventDirectory.appendingPathComponent(OriginalShot.folder(for: composite.id), isDirectory: true)
        let (gate, open) = AsyncStream<Void>.makeStream()
        // The Session's save, still running when the Operator deletes the Composite.
        let save = Task { @MainActor in
            for await _ in gate { break }
            await store.saveOriginals([Shot(imageData: Data("late shot".utf8))], for: composite)
        }
        let photos = OriginalsPhotos()
        let deleter = EverywhereDeleter(store: store, printQueue: PrintQueue(printer: FakePhotoPrinter(clock: TestClock())),
                                        index: PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json")),
                                        photos: photos, originalsSave: { save })
        let deletion = Task { @MainActor in
            try await deleter.delete(await deleter.plan(for: .composite(composite)), photoIDs: [])
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(FileManager.default.fileExists(atPath: composite.fileURL.path), "the delete waits for the save")
        open.yield()
        open.finish()
        try await deletion.value
        await save.value

        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(store.originals(for: composite).isEmpty)
        #expect(store.composites().isEmpty)
        #expect(DeletionJournal(rootURL: store.rootURL).entries().isEmpty)
    }
}
