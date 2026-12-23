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

/// Per-Event Delete originals through the deletion journal: interruption
/// fixtures like `DeletionJournalOriginalsTests`, copying the root at a checkpoint and replaying the
/// copy. Serialized: Protected Events share `SealedMediaCache.shared`.
@Suite(.serialized)
@MainActor
struct DeleteOriginalsJournalTests {
    @MainActor
    private final class Fixture {
        let store: EventStore
        let index: PhotoLibraryIndex
        let photos = OriginalsPhotos()
        var composites: [Composite] = []
        /// Per Composite: its own copy's key, its camera Shot's key and its Original Shot's digest.
        var compositeKeys: [String] = []
        var shotKeys: [String] = []
        var originalKeys: [String] = []
        var gif: Gif?
        var message: GuestbookMessage?
        let snapshot = TestPaths.privateTemporary.appendingPathComponent("DeleteOriginals-snapshot-\(UUID().uuidString)")

        var root: URL { store.rootURL }
        var indexURL: URL { root.appendingPathComponent("idx.json") }
        var originalsCopies: [String] { composites.indices.map { "original-\($0)" } }

        func folder(_ i: Int) -> URL {
            store.eventDirectory.appendingPathComponent(OriginalShot.folder(for: composites[i].id), isDirectory: true)
        }

        /// Three Composites, each with one Original Shot, indexed Photos copies (the Composite's, its camera
        /// Shot's and its Original Shot's, all linked through `compositeShots`), plus a GIF, a Guestbook
        /// Message and a share record that Delete originals must leave alone.
        static func make(store: EventStore) async throws -> Fixture {
            let f = Fixture(store: store)
            for i in 0..<3 {
                let jpeg = Data("composite-\(i)-\(UUID())".utf8)
                let composite = try store.saveComposite(jpegData: jpeg, layout: BuiltInLayouts.all[0])
                let shot = Data("original-\(i)-\(UUID())".utf8)
                #expect(await store.saveOriginals([Shot(imageData: shot)], for: composite).count == 1)
                let compositeKey = PhotoLibraryIndex.digest(jpeg)
                let shotKey = PhotoLibraryIndex.digest(Data("camera-\(i)-\(UUID())".utf8))
                let originalKey = PhotoLibraryIndex.digest(shot)
                f.index.record(key: compositeKey, assetID: "copy-\(i)")
                f.index.record(key: shotKey, assetID: "shot-\(i)")
                f.index.record(key: originalKey, assetID: "original-\(i)")
                f.index.link(compositeID: composite.id, shotDigests: [shotKey, originalKey])
                f.composites.append(composite)
                f.compositeKeys.append(compositeKey)
                f.shotKeys.append(shotKey)
                f.originalKeys.append(originalKey)
            }
            f.gif = try store.saveGif(data: Data("gif".utf8), style: .stopMotion)
            // A real recording, so the Message is stored in the Event folder and its survival is checked there.
            let recording = TestPaths.privateTemporary.appendingPathComponent("\(UUID().uuidString).mov")
            try Data("movie".utf8).write(to: recording)
            defer { try? FileManager.default.removeItem(at: recording) }
            f.message = try store.importGuestbookMessage(GuestbookMessage(fileURL: recording, duration: 3))
            try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: f.composites[0].fileURL.lastPathComponent,
                                                 kind: .photo, eventID: store.event.id))
            f.photos.library = f.composites.indices.flatMap { ["copy-\($0)", "shot-\($0)", "original-\($0)"] } + ["unrelated"]
            return f
        }

        private init(store: EventStore) {
            self.store = store
            index = PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json"))
        }

        func deleter(originalsSave: @escaping @MainActor () -> Task<Void, Never>? = { nil }) -> EverywhereDeleter {
            EverywhereDeleter(store: store, printQueue: PrintQueue(printer: FakePhotoPrinter(clock: TestClock())),
                              index: index, photos: photos, originalsSave: originalsSave)
        }

        /// Copies the root after the `n`th Original Shots folder is removed (0: once the entry is written).
        func snapshot(afterFolder n: Int, of deleter: EverywhereDeleter) {
            var folders = 0
            deleter.afterStep = { [self] checkpoint in
                switch checkpoint {
                case .written where n == 0: takeSnapshot()
                case .done(.originalShots):
                    folders += 1
                    if folders == n { takeSnapshot() }
                default: break
                }
            }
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
        let root = TestPaths.privateTemporary.appendingPathComponent("DeleteOriginals-journal-\(UUID().uuidString)")
        return EventStore(rootURL: root, defaults: UserDefaults(suiteName: "DeleteOriginals-journal-\(UUID().uuidString)")!,
                          defaultEventName: "Jess")
    }

    private func shareRecords(in eventDirectory: URL) throws -> [ShareRecord] {
        let url = eventDirectory.appendingPathComponent(EventStore.shareRecordsFileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([ShareRecord].self, from: Data(contentsOf: url))
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    // MARK: Interruption

    /// Snapshotted once the entry is written, after the first, second or third folder: replay removes the
    /// rest and forgets only the Original Shots' keys. Everything else in the Event survives.
    @Test(arguments: [0, 1, 2, 3])
    func aRelaunchFinishesDeletingAnEventsOriginalShots(afterFolder n: Int) async throws {
        let f = try await Fixture.make(store: makeStore())
        defer { f.cleanUp() }
        let deleter = f.deleter()
        f.snapshot(afterFolder: n, of: deleter)
        let plan = await deleter.planOriginals(for: f.store.event)
        #expect(Set(plan.compositeIDs) == Set(f.composites.map(\.id)))
        #expect(Set(plan.indexKeys) == Set(f.originalKeys))
        #expect(Set(plan.photoIDs) == Set(f.originalsCopies))
        let outcome = try await deleter.deleteOriginals(plan)
        #expect(outcome == .deleted)
        #expect(f.composites.indices.allSatisfy { !exists(f.folder($0)) })
        #expect(exists(f.snapshot))
        let removedBeforeSnapshot = f.composites.indices.filter { !exists(f.inSnapshot(f.folder($0))) }.count
        #expect(removedBeforeSnapshot == n)

        let index = PhotoLibraryIndex(url: f.inSnapshot(f.indexURL))
        let report = DeletionJournal(rootURL: f.snapshot).replay(index: index)

        #expect(report.problems.isEmpty)
        for i in f.composites.indices {
            #expect(!exists(f.inSnapshot(f.folder(i))))
            #expect(exists(f.inSnapshot(f.composites[i].fileURL)))
            #expect(index.assetIDs(forKey: f.originalKeys[i]).isEmpty)
            #expect(index.assetIDs(forKey: f.compositeKeys[i]) == ["copy-\(i)"])
            #expect(index.assetIDs(forKey: f.shotKeys[i]) == ["shot-\(i)"])
            // The link stays, so Delete everywhere on the Composite still finds its other copies.
            #expect(index.shotDigests(forComposite: f.composites[i].id) == [f.shotKeys[i], f.originalKeys[i]])
        }
        #expect(exists(f.inSnapshot(try #require(f.gif).fileURL)))
        #expect(exists(f.inSnapshot(try #require(f.message).fileURL)))
        #expect(try shareRecords(in: f.inSnapshot(f.store.eventDirectory)).count == 1)
        // The Photos step is never replayed: the copies are left behind.
        let left = DeletionJournal(rootURL: f.snapshot).entries()
        #expect(left.count == 1)
        #expect(left.first?.localStepsDone == true)
        #expect(Set(left.first?.photosLeftBehind ?? []) == Set(f.originalsCopies))
        #expect(f.photos.calls == 1)
        #expect(DeletionJournal(rootURL: f.root).entries().isEmpty)
    }

    @Test func aSessionFinishingBeforeTheRelaunchKeepsItsOriginalShots() async throws {
        let f = try await Fixture.make(store: makeStore())
        defer { f.cleanUp() }
        let deleter = f.deleter()
        f.snapshot(afterFolder: 1, of: deleter)
        try await deleter.deleteOriginals(await deleter.planOriginals(for: f.store.event))

        // A Session finishes in the snapshot before the relaunch, adding its own folder.
        let later = UUID()
        let laterFolder = f.inSnapshot(f.store.eventDirectory).appendingPathComponent(OriginalShot.folder(for: later), isDirectory: true)
        let shot = OriginalShot(id: UUID(), compositeID: later, position: 1, takenAt: Date(), cardFilename: nil, size: .full,
                                fileURL: laterFolder.appendingPathComponent("\(UUID().uuidString).jpg"))
        try EventStore.writeOriginal(shot, data: Data("later".utf8), sealingKey: nil)

        let report = DeletionJournal(rootURL: f.snapshot).replay(index: PhotoLibraryIndex(url: f.inSnapshot(f.indexURL)))

        #expect(report.problems.isEmpty)
        #expect(f.composites.indices.allSatisfy { !exists(f.inSnapshot(f.folder($0))) })
        #expect(exists(shot.fileURL))
        #expect(ProtectedEventTests.files(in: laterFolder).count == 2)
    }

    // MARK: Protected Event

    @Test func aProtectedEventsSealedOriginalShotsAreReplayedLocked() async throws {
        let store = makeStore()
        store.vaultIterations = EventVaultTests.iterations
        _ = try await store.startProtectedEvent(named: "Secret", password: "correct horse")
        let protectedID = store.event.id
        let f = try await Fixture.make(store: store)
        defer { f.cleanUp() }
        let sealedOriginals = f.composites.indices.flatMap { ProtectedEventTests.files(in: f.folder($0)) }
        #expect(sealedOriginals.count == 3)
        #expect(sealedOriginals.allSatisfy { $0.pathExtension == SealedFile.fileExtension })
        let gif = try #require(f.gif)
        let sealedItems = try (f.composites.map(\.id) + [gif.id]).map { try #require(store.sealedFileURL(id: $0)) }

        try await store.unlock(password: "correct horse")
        let deleter = f.deleter()
        f.snapshot(afterFolder: 1, of: deleter)
        let plan = await deleter.planOriginals(for: store.event)
        #expect(plan.photoIDs.isEmpty)
        try await deleter.deleteOriginals(plan)

        let relaunched = EventStore(rootURL: f.snapshot, defaults: UserDefaults(suiteName: "DeleteOriginals-journal-\(UUID().uuidString)")!)
        relaunched.startNewEvent(named: "Next party")
        #expect(relaunched.event.id != protectedID)
        let report = relaunched.replayDeletionJournal(index: PhotoLibraryIndex(url: f.inSnapshot(f.indexURL)))

        #expect(report.problems.isEmpty)
        #expect(sealedOriginals.allSatisfy { !exists(f.inSnapshot($0)) })
        #expect(sealedItems.allSatisfy { exists(f.inSnapshot($0)) })
        #expect(DeletionJournal(rootURL: f.snapshot).entries().isEmpty)
        relaunched.switchToEvent(id: protectedID)
        #expect(relaunched.vaultState == .locked)
    }

    // MARK: The entry

    @Test func theEntryListsEachFolderThenTheIndexThenPhotos() async throws {
        let f = try await Fixture.make(store: makeStore())
        defer { f.cleanUp() }
        let deleter = f.deleter()
        var seen: [DeletionJournal.Checkpoint] = []
        var written: DeletionJournal.Entry?
        deleter.afterStep = {
            seen.append($0)
            if $0 == .written { written = DeletionJournal(rootURL: f.root).entries().first }
        }
        let plan = await deleter.planOriginals(for: f.store.event)
        try await deleter.deleteOriginals(plan)

        #expect(seen == [.written, .done(.originalShots), .done(.originalShots), .done(.originalShots),
                         .done(.photosIndex), .done(.photos)])
        let entry = try #require(written)
        #expect(entry.steps.map(\.action) == plan.compositeIDs.map { .originalShots(compositeID: $0) }
                + [.photosIndex(keys: plan.indexKeys), .photos(assetIDs: plan.photoIDs)])
        #expect(entry.eventID == f.store.event.id)
        #expect(entry.noun == "Original Shots")
        // Its own id: not the Event's (Event deletion's entry) and not a Composite's.
        #expect(entry.itemID != f.store.event.id)
        #expect(!f.composites.map(\.id).contains(entry.itemID))
    }

    @Test func aDeclinedPhotosStepLeavesNoLocalStepForTheNextDeletion() async throws {
        let f = try await Fixture.make(store: makeStore())
        defer { f.cleanUp() }
        f.photos.deletionError = CancellationError()
        let deleter = f.deleter()
        let first = try await deleter.deleteOriginals(await deleter.planOriginals(for: f.store.event))
        #expect(first == .photosLeftBehind(3))
        // A later Session's Original Shots, deleted in turn: the left-behind entry doesn't block or get overwritten.
        let composite = try f.store.saveComposite(jpegData: Data("later".utf8), layout: BuiltInLayouts.all[0])
        #expect(await f.store.saveOriginals([Shot(imageData: Data("later shot".utf8))], for: composite).count == 1)
        f.photos.deletionError = nil
        try await deleter.deleteOriginals(await deleter.planOriginals(for: f.store.event))
        #expect(f.store.originalsCompositeIDs(forEvent: f.store.event.id).isEmpty)
        let left = DeletionJournal(rootURL: f.root).entries()
        #expect(left.count == 1)
        #expect(Set(left.first?.photosLeftBehind ?? []) == Set(f.originalsCopies))
    }

    // MARK: Live checks: no entry when refused

    @Test func aStalePlanWritesNoEntry() async throws {
        let f = try await Fixture.make(store: makeStore())
        defer { f.cleanUp() }
        let deleter = f.deleter()
        let plan = await deleter.planOriginals(for: f.store.event)
        let composite = try f.store.saveComposite(jpegData: Data("later".utf8), layout: BuiltInLayouts.all[0])
        #expect(await f.store.saveOriginals([Shot(imageData: Data("later shot".utf8))], for: composite).count == 1)
        await #expect(throws: EverywhereDeleter.DeletionError.stalePlan) { try await deleter.deleteOriginals(plan) }
        #expect(f.composites.indices.allSatisfy { exists(f.folder($0)) })
        #expect(!exists(DeletionJournal(rootURL: f.root).directory) || DeletionJournal(rootURL: f.root).entries().isEmpty)
        #expect(f.photos.calls == 0)
    }

    @Test func aLockedProtectedEventWritesNoEntry() async throws {
        let store = makeStore()
        store.vaultIterations = EventVaultTests.iterations
        _ = try await store.startProtectedEvent(named: "Secret", password: "correct horse")
        let f = try await Fixture.make(store: store)
        defer { f.cleanUp() }
        let deleter = f.deleter()
        await #expect(throws: EverywhereDeleter.DeletionError.locked) {
            try await deleter.deleteOriginals(await deleter.planOriginals(for: store.event))
        }
        #expect(f.composites.indices.allSatisfy { exists(f.folder($0)) })
        #expect(DeletionJournal(rootURL: f.root).entries().isEmpty)
    }

    // MARK: A running Original Shots save

    /// The deleter waits for the latest Session's save itself, so a plan made meanwhile still sees its folder.
    @Test func deletingWhileTheOriginalShotsSaveIsRunningWaitsForIt() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let composite = try store.saveComposite(jpegData: Data("just taken".utf8), layout: BuiltInLayouts.all[0])
        let folder = store.eventDirectory.appendingPathComponent(OriginalShot.folder(for: composite.id), isDirectory: true)
        let (gate, open) = AsyncStream<Void>.makeStream()
        let save = Task { @MainActor in
            for await _ in gate { break }
            await store.saveOriginals([Shot(imageData: Data("late shot".utf8))], for: composite)
        }
        let deleter = EverywhereDeleter(store: store, printQueue: PrintQueue(printer: FakePhotoPrinter(clock: TestClock())),
                                        index: PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json")),
                                        photos: OriginalsPhotos(), originalsSave: { save })
        let deletion = Task { @MainActor in
            try await deleter.deleteOriginals(await deleter.planOriginals(for: store.event))
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(!FileManager.default.fileExists(atPath: folder.path), "the plan waits for the save")
        open.yield()
        open.finish()
        try await deletion.value
        await save.value

        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(store.composites().map(\.id) == [composite.id])
        #expect(DeletionJournal(rootURL: store.rootURL).entries().isEmpty)
    }
}
