import Foundation
import Testing
@testable import PhotoboothPOC

@MainActor
private final class CascadePhotos: PhotosLibraryAccess {
    var library: [String] = []
    var deleted: [String] = []
    var authorized = true
    func authorize() async -> Bool { authorized }
    func existing(_ ids: [String]) -> [String] { ids.filter(library.contains) }
    func ids(createdFrom start: Date, to end: Date, videos: Bool) -> [String] { [] }
    func delete(_ ids: [String]) async throws {
        deleted += ids
        library.removeAll(where: ids.contains)
    }
}

/// Delete everywhere on a Composite also deletes the collages made from its Original Shots,
/// in the same journal entry.
@MainActor
struct DeleteCascadesToCollagesTests {
    /// Session A and Session B, each with an Original Shot, a waiting Print and an indexed Photos copy;
    /// collage C made from Shots of both, with its own Print, "Email me" request and indexed Photos copy;
    /// and an unrelated Composite U with a Print. The printer is offline.
    @MainActor
    private final class Fixture {
        let store: EventStore
        let a: Composite
        let b: Composite
        let collage: Composite
        let unrelated: Composite
        let index: PhotoLibraryIndex
        let photos = CascadePhotos()
        let clock = TestClock()
        let queue: PrintQueue
        let collagePrint: Print
        let unrelatedPrint: Print
        let aKey: String
        let bKey: String
        let collageKey: String
        var bShotKey = ""
        let snapshot = TestPaths.privateTemporary.appendingPathComponent("Cascade-snapshot-\(UUID().uuidString)")

        var root: URL { store.rootURL }
        var indexURL: URL { root.appendingPathComponent("idx.json") }
        var queueURL: URL { root.appendingPathComponent(PrintQueue.fileName) }
        var collageMetadata: URL {
            collage.fileURL.deletingLastPathComponent().appendingPathComponent("\(collage.id.uuidString).json")
        }

        func originals(_ composite: Composite) -> URL {
            store.eventDirectory.appendingPathComponent(OriginalShot.folder(for: composite.id), isDirectory: true)
        }

        static func make() async throws -> Fixture {
            let root = TestPaths.privateTemporary.appendingPathComponent("Cascade-\(UUID().uuidString)")
            let store = EventStore(rootURL: root, defaults: UserDefaults(suiteName: "Cascade-\(UUID().uuidString)")!,
                                   defaultEventName: "Jess")
            let f = try Fixture(store: store)
            let bShot = Data("b-shot-\(UUID())".utf8)
            #expect(await store.saveOriginals([Shot(imageData: Data("a-shot-\(UUID())".utf8))], for: f.a).count == 1)
            #expect(await store.saveOriginals([Shot(imageData: bShot)], for: f.b).count == 1)
            f.bShotKey = PhotoLibraryIndex.digest(bShot)
            f.index.record(key: f.bShotKey, assetID: "b-shot")
            f.index.link(compositeID: f.b.id, shotDigests: [f.bShotKey])
            return f
        }

        private init(store: EventStore) throws {
            self.store = store
            let layout = BuiltInLayouts.all[0]
            let aJPEG = Data("a-\(UUID())".utf8), bJPEG = Data("b-\(UUID())".utf8), collageJPEG = Data("collage-\(UUID())".utf8)
            a = try store.saveComposite(jpegData: aJPEG, layout: layout)
            b = try store.saveComposite(jpegData: bJPEG, layout: layout)
            collage = try store.saveComposite(jpegData: collageJPEG, layout: layout, sourceCompositeIDs: [a.id, b.id])
            unrelated = try store.saveComposite(jpegData: Data("unrelated-\(UUID())".utf8), layout: layout)
            aKey = PhotoLibraryIndex.digest(aJPEG)
            bKey = PhotoLibraryIndex.digest(bJPEG)
            collageKey = PhotoLibraryIndex.digest(collageJPEG)
            index = PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json"))
            index.record(key: aKey, assetID: "a-copy")
            index.record(key: bKey, assetID: "b-copy")
            index.record(key: collageKey, assetID: "collage-copy")
            // As `CollageBuilder.save` links it: the collage's own copy, not its Shots'.
            index.link(compositeID: collage.id, shotDigests: [collageKey])
            try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: collage.fileURL.lastPathComponent,
                                                kind: .photo, eventID: store.event.id))
            photos.library = ["a-copy", "b-copy", "collage-copy", "b-shot"]
            let printer = FakePhotoPrinter(clock: clock)
            printer.status = .offline
            queue = PrintQueue(printer: printer, storageURL: store.rootURL.appendingPathComponent(PrintQueue.fileName), clock: clock)
            _ = queue.enqueue(store.printable(a, event: store.event), copies: 1)
            collagePrint = queue.enqueue(store.printable(collage, event: store.event), copies: 1)
            unrelatedPrint = queue.enqueue(store.printable(unrelated, event: store.event), copies: 1)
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

        func cleanUp() {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: snapshot)
        }
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    // MARK: Plan and deletion

    @Test func aSourcesPlanListsItsCollagesAndTheDeletionRemovesThem() async throws {
        let f = try await Fixture.make()
        defer { f.cleanUp() }
        let deleter = f.deleter()
        let plan = await deleter.plan(for: .composite(f.a))

        #expect(plan.collages.map(\.id) == [f.collage.id])
        #expect(plan.collagesText == "1 collage made from this photo's Shots will be deleted too.")
        #expect(plan.waitingPrints.count == 2)
        #expect(plan.emailRequests == 1)
        #expect(plan.collageIndexKeys[f.collage.id] == [f.collageKey])
        #expect(plan.photos.contains(PhotosCandidate(id: "collage-copy", role: .collageCopy)))

        let outcome = try await deleter.delete(plan, photoIDs: Set(plan.photos.map(\.id)))

        #expect(outcome == .deleted)
        #expect(f.store.composites().map(\.id) == [f.b.id, f.unrelated.id])
        #expect(!exists(f.collage.fileURL))
        #expect(!exists(f.collageMetadata))
        #expect(f.queue.items.map(\.id) == [f.unrelatedPrint.id])
        let saved = PrintQueue(printer: FakePhotoPrinter(clock: f.clock), storageURL: f.queueURL, clock: f.clock)
        #expect(saved.items.map(\.id) == [f.unrelatedPrint.id])
        #expect(f.store.shareRecords(forEvent: f.store.event.id).isEmpty)
        #expect(f.index.assetIDs(forKey: f.collageKey).isEmpty)
        #expect(f.index.shotDigests(forComposite: f.collage.id).isEmpty)
        #expect(f.photos.deleted.contains("collage-copy"))
        #expect(DeletionJournal(rootURL: f.root).entries().isEmpty)
    }

    @Test func theConfirmTextCountsTheCollages() async throws {
        let f = try await Fixture.make()
        defer { f.cleanUp() }
        _ = try f.store.saveComposite(jpegData: Data("second".utf8), layout: BuiltInLayouts.all[0], sourceCompositeIDs: [f.a.id])
        let plan = await f.deleter().plan(for: .composite(f.a))
        #expect(plan.collagesText == "2 collages made from this photo's Shots will be deleted too.")
        #expect(await f.deleter().plan(for: .composite(f.unrelated)).collagesText == nil)
    }

    /// Photos access off: the collages are still found and go with the source.
    @Test func theCollagesAreFoundWithoutPhotosAccess() async throws {
        let f = try await Fixture.make()
        defer { f.cleanUp() }
        f.photos.authorized = false
        let plan = await f.deleter().plan(for: .composite(f.a))
        #expect(!plan.photosAccess)
        #expect(plan.collages.map(\.id) == [f.collage.id])
        #expect(plan.collageIndexKeys[f.collage.id] == [f.collageKey])
    }

    // MARK: Mixed Sessions

    @Test func deletingOneSourceOfAMixedCollageKeepsTheOtherSession() async throws {
        let f = try await Fixture.make()
        defer { f.cleanUp() }
        let deleter = f.deleter()
        try await deleter.delete(await deleter.plan(for: .composite(f.a)), photoIDs: [])

        #expect(!exists(f.collage.fileURL))
        #expect(!exists(f.originals(f.a)))
        // B's Composite, Original Shots and Photos-index link stay.
        #expect(f.store.composites().map(\.id) == [f.b.id, f.unrelated.id])
        #expect(exists(f.b.fileURL))
        #expect(exists(f.originals(f.b)))
        #expect(f.store.originalsCompositeIDs(forEvent: f.store.event.id) == [f.b.id])
        #expect(f.index.shotDigests(forComposite: f.b.id) == [f.bShotKey])
        #expect(f.index.assetIDs(forKey: f.bKey) == ["b-copy"])
    }

    @Test func deletingACollageLeavesItsSources() async throws {
        let f = try await Fixture.make()
        defer { f.cleanUp() }
        let deleter = f.deleter()
        let plan = await deleter.plan(for: .composite(f.collage))
        #expect(plan.collages.isEmpty)
        #expect(plan.collagesText == nil)
        #expect(Set(plan.photos.map(\.id)) == ["collage-copy"])

        try await deleter.delete(plan, photoIDs: ["collage-copy"])

        #expect(f.store.composites().map(\.id) == [f.a.id, f.b.id, f.unrelated.id])
        for source in [f.a, f.b] {
            #expect(exists(source.fileURL))
            #expect(exists(f.originals(source)))
        }
        #expect(f.queue.items.count == 2)
        #expect(f.index.assetIDs(forKey: f.aKey) == ["a-copy"])
        #expect(f.index.shotDigests(forComposite: f.b.id) == [f.bShotKey])
        #expect(f.photos.deleted == ["collage-copy"])
    }

    @Test func deleteOriginalsKeepsEveryCompositeCollagesIncluded() async throws {
        let f = try await Fixture.make()
        defer { f.cleanUp() }
        let deleter = f.deleter()
        try await deleter.deleteOriginals(await deleter.planOriginals(for: f.store.event))

        #expect(f.store.originalsCompositeIDs(forEvent: f.store.event.id).isEmpty)
        #expect(f.store.composites().map(\.id) == [f.a.id, f.b.id, f.collage.id, f.unrelated.id])
        #expect(f.store.composites().first { $0.id == f.collage.id }?.sourceCompositeIDs == [f.a.id, f.b.id])
    }

    // MARK: Refused

    @Test func aCollageMadeAfterThePlanMakesItStale() async throws {
        let f = try await Fixture.make()
        defer { f.cleanUp() }
        let deleter = f.deleter()
        let plan = await deleter.plan(for: .composite(f.a))
        let later = try f.store.saveComposite(jpegData: Data("later".utf8), layout: BuiltInLayouts.all[0], sourceCompositeIDs: [f.a.id])

        await #expect(throws: EverywhereDeleter.DeletionError.stalePlan) {
            try await deleter.delete(plan, photoIDs: [])
        }
        #expect(f.store.composites().count == 5)
        #expect(exists(f.collage.fileURL) && exists(later.fileURL) && exists(f.a.fileURL))
        #expect(DeletionJournal(rootURL: f.root).entries().isEmpty)
    }

    // MARK: Interrupted

    /// The entry's local steps: the source's Original Shots and Prints, the collage's Prints, files,
    /// "Email me" requests and index keys, then the source's files, requests and index keys.
    @Test func theCollageStepsComeBeforeTheSourcesMedia() async throws {
        let f = try await Fixture.make()
        defer { f.cleanUp() }
        let deleter = f.deleter()
        var kinds: [String] = []
        deleter.afterStep = { kinds.append($0.description) }
        try await deleter.delete(await deleter.plan(for: .composite(f.a)), photoIDs: [])
        #expect(kinds == ["written", "done(originalShots)", "done(printQueue)", "done(printQueue)", "done(media)",
                          "done(shareRecords)", "done(photosIndex)", "done(media)", "done(shareRecords)", "done(photosIndex)"])
    }

    /// Copies the root after `checkpoint` callbacks (1 is the entry written) and replays the copy.
    @Test(arguments: 1...10)
    func anInterruptedDeletionReplaysForwardAndStillRemovesTheCollage(checkpoint: Int) async throws {
        let f = try await Fixture.make()
        defer { f.cleanUp() }
        let deleter = f.deleter()
        var calls = 0
        deleter.afterStep = { _ in
            calls += 1
            if calls == checkpoint { f.takeSnapshot() }
        }
        let plan = await deleter.plan(for: .composite(f.a))
        // The Photos copies stay selected, so the entry outlives its local steps (Photos is never replayed).
        try await deleter.delete(plan, photoIDs: ["a-copy", "collage-copy"])
        #expect(exists(f.snapshot))

        let journal = DeletionJournal(rootURL: f.snapshot)
        // Until the collage's last step, the entry holds it: its Prints and its own Delete everywhere.
        let collageUnfinished = checkpoint <= 6
        #expect(journal.heldItems().contains(f.collage.id) == collageUnfinished)
        #expect(journal.blocksDeletion(ofItem: f.collage.id) == collageUnfinished)

        let index = PhotoLibraryIndex(url: f.inSnapshot(f.indexURL))
        let report = journal.replay(index: index)
        let queue = PrintQueue(printer: FakePhotoPrinter(clock: f.clock), storageURL: f.inSnapshot(f.queueURL), clock: f.clock,
                               heldComposites: journal.heldItems())

        #expect(report.problems.isEmpty)
        #expect(!exists(f.inSnapshot(f.collage.fileURL)))
        #expect(!exists(f.inSnapshot(f.collageMetadata)))
        #expect(!exists(f.inSnapshot(f.a.fileURL)))
        #expect(exists(f.inSnapshot(f.b.fileURL)))
        #expect(exists(f.inSnapshot(f.originals(f.b))))
        #expect(queue.items.map(\.id) == [f.unrelatedPrint.id])
        let records = f.inSnapshot(f.store.eventDirectory).appendingPathComponent(EventStore.shareRecordsFileName)
        if exists(records) {
            #expect(try JSONDecoder().decode([ShareRecord].self, from: Data(contentsOf: records)).isEmpty)
        }
        #expect(index.assetIDs(forKey: f.collageKey).isEmpty)
        #expect(index.shotDigests(forComposite: f.collage.id).isEmpty)
        #expect(index.shotDigests(forComposite: f.b.id) == [f.bShotKey])
        #expect(journal.entries().map(\.photosLeftBehind) == [["a-copy", "collage-copy"]])
        #expect(!journal.blocksDeletion(ofItem: f.collage.id))
    }

    @Test func anUnfinishedCollageStepIsDescribedForTheOperator() {
        let entry = DeletionJournal.Entry(itemID: UUID(), eventID: UUID(), noun: "photo",
                                          steps: [.init(action: .collage(compositeID: UUID(), step: .files(paths: ["x"])))])
        #expect(DeletionJournal.leftText(entry) == "the collage's media file is left")
    }
}
