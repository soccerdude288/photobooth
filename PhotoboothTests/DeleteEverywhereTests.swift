import Foundation
import Testing
@testable import PhotoboothPOC

@MainActor
private final class FakePhotos: PhotosLibraryAccess {
    var library: [String] = []
    var nearby: [String] = []
    var deleted: [String] = []
    var authorized = true
    var deletionError: Error?
    var beforeDelete: (() async -> Void)?
    func authorize() async -> Bool { authorized }
    func existing(_ ids: [String]) -> [String] { ids.filter(library.contains) }
    func ids(createdFrom start: Date, to end: Date, videos: Bool) -> [String] { nearby }
    func delete(_ ids: [String]) async throws {
        await beforeDelete?()
        if let deletionError { throw deletionError }
        deleted += ids
        library.removeAll(where: ids.contains)
    }
}

private final class IndexBox: @unchecked Sendable {
    var index: PhotoLibraryIndex?
}

@MainActor
struct DeleteEverywhereTests {
    private func makeStore() -> EventStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Delete-\(UUID().uuidString)")
        return EventStore(rootURL: root, defaults: UserDefaults(suiteName: "Delete-\(UUID().uuidString)")!, defaultEventName: "Jess")
    }

    @Test func unreadablePhotosIndexBlocksDeletionAndRequiresANewPlanAfterRepair() async throws {
        let store = makeStore()
        let jpeg = Data("indexed media".utf8)
        let composite = try store.saveComposite(jpegData: jpeg, layout: BuiltInLayouts.all[0])
        let indexURL = store.rootURL.appendingPathComponent("idx.json")
        let corrupt = Data("not JSON".utf8)
        try corrupt.write(to: indexURL)
        let index = PhotoLibraryIndex(url: indexURL)
        let printer = FakePhotoPrinter(clock: TestClock())
        printer.status = .offline
        let queue = PrintQueue(printer: printer)
        let job = queue.enqueue(composite, copies: 1)
        try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: composite.fileURL.lastPathComponent,
                                            kind: .photo, eventID: store.event.id))
        let photos = FakePhotos()
        photos.library = ["copy"]
        let deleter = EverywhereDeleter(store: store, printQueue: queue, index: index, photos: photos)
        let plan = await deleter.plan(for: .composite(composite))
        #expect(plan.photosIndexError != nil)
        await #expect(throws: EverywhereDeleter.DeletionError.self) {
            try await deleter.delete(plan, photoIDs: ["copy"])
        }
        #expect(try Data(contentsOf: indexURL) == corrupt)
        #expect(try Data(contentsOf: composite.fileURL) == jpeg)
        #expect(store.composites().map(\.id) == [composite.id])
        #expect(queue.items.map(\.id) == [job.id])
        #expect(store.shareRecords(forEvent: store.event.id).count == 1)
        #expect(photos.deleted.isEmpty)

        try FileManager.default.removeItem(at: indexURL)
        index.retryPersistence()
        #expect(index.persistenceError == nil)
        await #expect(throws: EverywhereDeleter.DeletionError.self) {
            try await deleter.delete(plan, photoIDs: ["copy"])
        }
        #expect(photos.deleted.isEmpty)
        #expect(FileManager.default.fileExists(atPath: composite.fileURL.path))
        let fresh = await deleter.plan(for: .composite(composite))
        #expect(fresh.photosIndexError == nil)
    }

    @Test func aPhotosIndexSaveFailureAfterPlanningBlocksEveryDeletionSideEffect() async throws {
        let store = makeStore()
        let jpeg = Data("index save failure".utf8)
        let composite = try store.saveComposite(jpegData: jpeg, layout: BuiltInLayouts.all[0])
        let indexURL = store.rootURL.appendingPathComponent("idx.json")
        let index = PhotoLibraryIndex(url: indexURL)
        let digest = PhotoLibraryIndex.digest(jpeg)
        index.record(key: digest, assetID: "copy")
        let printer = FakePhotoPrinter(clock: TestClock())
        printer.status = .offline
        let queue = PrintQueue(printer: printer)
        let job = queue.enqueue(composite, copies: 1)
        try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: composite.fileURL.lastPathComponent,
                                            kind: .photo, eventID: store.event.id))
        let photos = FakePhotos()
        photos.library = ["copy"]
        let deleter = EverywhereDeleter(store: store, printQueue: queue, index: index, photos: photos)
        let plan = await deleter.plan(for: .composite(composite))
        #expect(plan.photosIndexError == nil)
        try FileManager.default.removeItem(at: indexURL)
        try FileManager.default.createDirectory(at: indexURL, withIntermediateDirectories: true)
        index.record(key: digest, assetID: "unsaved-copy")
        #expect(index.persistenceError != nil)
        await #expect(throws: EverywhereDeleter.DeletionError.self) {
            try await deleter.delete(plan, photoIDs: ["copy"])
        }
        #expect(index.assetIDs(forKey: digest) == ["copy", "unsaved-copy"])
        #expect(try Data(contentsOf: composite.fileURL) == jpeg)
        #expect(queue.items.map(\.id) == [job.id])
        #expect(store.shareRecords(forEvent: store.event.id).count == 1)
        #expect(photos.deleted.isEmpty)
    }

    /// Photos goes last for every item.
    @Test func cancellingPhotosDeletionStillDeletesAGifLocallyAndLeavesItsPhotosCopies() async throws {
        let store = makeStore()
        let data = Data("cancelled-gif".utf8)
        let gif = try store.saveGif(data: data, style: .stopMotion)
        let index = PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json"))
        let digest = PhotoLibraryIndex.digest(data)
        index.record(key: digest, assetID: "copy")
        try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: gif.fileURL.lastPathComponent,
                                            kind: .gif, eventID: store.event.id))
        let photos = FakePhotos()
        photos.library = ["copy"]
        photos.deletionError = CancellationError()
        let deleter = EverywhereDeleter(store: store, printQueue: PrintQueue(printer: FakePhotoPrinter(clock: TestClock())),
                                        index: index, photos: photos)
        let plan = await deleter.plan(for: .gif(gif))

        let outcome = try await deleter.delete(plan, photoIDs: ["copy"])

        #expect(outcome == .photosLeftBehind(1))
        #expect(store.gifs().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: gif.fileURL.path))
        #expect(store.shareRecords(forEvent: store.event.id).isEmpty)
        #expect(index.assetIDs(forKey: digest).isEmpty)
        #expect(photos.library == ["copy"])
        #expect(DeletionJournal(rootURL: store.rootURL).entries().map(\.photosLeftBehind) == [["copy"]])
        #expect(store.saveErrors.unacknowledged.contains { $0.message.contains("left in the Photos app") })
    }

    @Test func anInFlightPrintPreventsDeletionEvenWhenThePlanIsOlder() async throws {
        let store = makeStore()
        let composite = try store.saveComposite(jpegData: Data("printing".utf8), layout: BuiltInLayouts.all[0])
        let clock = TestClock()
        let printer = FakePhotoPrinter(clock: clock)
        printer.status = .offline
        let queue = PrintQueue(printer: printer, clock: clock)
        let photos = FakePhotos()
        photos.library = ["copy"]
        let deleter = EverywhereDeleter(store: store, printQueue: queue,
                                        index: PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json")), photos: photos)
        let plan = await deleter.plan(for: .composite(composite))
        _ = queue.enqueue(composite, copies: 1)
        printer.status = .ready
        await clock.settle()
        #expect(queue.items.first?.status == .printing)

        await #expect(throws: (any Error).self) { try await deleter.delete(plan, photoIDs: []) }

        #expect(store.composites().map(\.id) == [composite.id])
        #expect(FileManager.default.fileExists(atPath: composite.fileURL.path))
        #expect(photos.deleted.isEmpty)
        // Refused before the journal: nothing for a relaunch to finish.
        #expect(DeletionJournal(rootURL: store.rootURL).entries().isEmpty)
        await clock.advance(by: .seconds(60))
    }

    /// The Prints are gone before the Photos confirmation opens.
    @Test func aPrintEnqueuedAfterPlanningIsDroppedAndNothingPrintsDuringThePhotosConfirmation() async throws {
        let store = makeStore()
        let jpeg = Data("pending-confirmation".utf8)
        let composite = try store.saveComposite(jpegData: jpeg, layout: BuiltInLayouts.all[0])
        let index = PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json"))
        index.record(key: PhotoLibraryIndex.digest(jpeg), assetID: "copy")
        let clock = TestClock()
        let printer = FakePhotoPrinter(clock: clock)
        printer.status = .offline
        let queue = PrintQueue(printer: printer, clock: clock)
        let first = queue.enqueue(composite, copies: 1)
        let photos = FakePhotos()
        photos.library = ["copy"]
        let deleter = EverywhereDeleter(store: store, printQueue: queue, index: index, photos: photos)
        let plan = await deleter.plan(for: .composite(composite))
        #expect(plan.waitingPrints == [first.id])
        let additional = queue.enqueue(composite, copies: 1)
        var queuedDuringConfirmation: [Print.ID]?
        photos.beforeDelete = {
            printer.status = .ready
            await clock.advance(by: .seconds(60))
            queuedDuringConfirmation = queue.items.map(\.id)
        }

        try await deleter.delete(plan, photoIDs: ["copy"])

        #expect(queuedDuringConfirmation == [])
        #expect(!queue.items.contains { $0.id == first.id || $0.id == additional.id })
        #expect(printer.printedCompositeIDs.isEmpty)
        #expect(store.composites().isEmpty)
        #expect(photos.deleted == ["copy"])
    }

    @Test func switchingEventsInvalidatesADeletionPlanBeforeAnyCopiesAreRemoved() async throws {
        let store = makeStore()
        let composite = try store.saveComposite(jpegData: Data("old-event".utf8), layout: BuiltInLayouts.all[0])
        let originalEvent = store.event.id
        let clock = TestClock()
        let printer = FakePhotoPrinter(clock: clock)
        printer.status = .offline
        let queue = PrintQueue(printer: printer, clock: clock)
        let job = queue.enqueue(composite, copies: 1)
        let photos = FakePhotos()
        let deleter = EverywhereDeleter(store: store, printQueue: queue,
                                        index: PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json")), photos: photos)
        let plan = await deleter.plan(for: .composite(composite))
        store.startNewEvent(named: "Next")

        await #expect(throws: (any Error).self) { try await deleter.delete(plan, photoIDs: []) }

        #expect(queue.items.map(\.id) == [job.id])
        #expect(FileManager.default.fileExists(atPath: composite.fileURL.path))
        store.switchToEvent(id: originalEvent)
        #expect(store.composites().map(\.id) == [composite.id])
    }

    /// With Photos last the local deletion is finished before the confirmation
    /// opens, so switching Events meanwhile changes nothing.
    @Test func switchingEventsDuringThePhotosConfirmationKeepsTheFinishedLocalDeletion() async throws {
        let store = makeStore()
        let originalEvent = store.event.id
        let jpeg = Data("switching-during-confirmation".utf8)
        let composite = try store.saveComposite(jpegData: jpeg, layout: BuiltInLayouts.all[0])
        let index = PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json"))
        let digest = PhotoLibraryIndex.digest(jpeg)
        index.record(key: digest, assetID: "copy")
        try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: composite.fileURL.lastPathComponent,
                                            kind: .photo, eventID: originalEvent))
        let printer = FakePhotoPrinter(clock: TestClock())
        printer.status = .offline
        let queue = PrintQueue(printer: printer)
        _ = queue.enqueue(composite, copies: 1)
        let photos = FakePhotos()
        photos.library = ["copy"]
        photos.beforeDelete = { store.startNewEvent(named: "Another Event") }
        let deleter = EverywhereDeleter(store: store, printQueue: queue, index: index, photos: photos)
        let plan = await deleter.plan(for: .composite(composite))

        let outcome = try await deleter.delete(plan, photoIDs: ["copy"])

        #expect(outcome == .deleted)
        #expect(photos.deleted == ["copy"])
        #expect(queue.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: composite.fileURL.path))
        #expect(store.shareRecords(forEvent: originalEvent).isEmpty)
        #expect(index.assetIDs(forKey: digest).isEmpty)
        #expect(DeletionJournal(rootURL: store.rootURL).entries().isEmpty)
    }

    @Test func deletingAnUnprintedItemDoesNotDependOnUnrelatedQueueStorage() async throws {
        let store = makeStore()
        let queued = try store.saveComposite(jpegData: Data("queued".utf8), layout: BuiltInLayouts.all[0])
        let jpeg = Data("unprinted".utf8)
        let unprinted = try store.saveComposite(jpegData: jpeg, layout: BuiltInLayouts.all[0])
        let index = PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json"))
        index.record(key: PhotoLibraryIndex.digest(jpeg), assetID: "copy")
        let blocker = store.rootURL.appendingPathComponent("blocked")
        try Data("not a directory".utf8).write(to: blocker)
        let printer = FakePhotoPrinter(clock: TestClock())
        printer.status = .offline
        let queue = PrintQueue(printer: printer, storageURL: blocker.appendingPathComponent("queue.json"))
        let waiting = queue.enqueue(queued, copies: 1)
        let originalError = queue.persistenceError
        #expect(originalError != nil)
        let photos = FakePhotos()
        photos.library = ["copy"]
        let deleter = EverywhereDeleter(store: store, printQueue: queue, index: index, photos: photos)
        let plan = await deleter.plan(for: .composite(unprinted))

        try await deleter.delete(plan, photoIDs: ["copy"])

        #expect(store.composites().map(\.id) == [queued.id])
        #expect(!FileManager.default.fileExists(atPath: unprinted.fileURL.path))
        #expect(queue.items.map(\.id) == [waiting.id])
        #expect(queue.persistenceError == originalError)
        #expect(photos.deleted == ["copy"])
        #expect(index.assetIDs(forKey: PhotoLibraryIndex.digest(jpeg)).isEmpty)
    }

    @Test func compositeIsRemovedFromEventQueueEmailsAndPhotos() async throws {
        let store = makeStore()
        let index = PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json"))
        let jpeg = Data("composite-bytes".utf8)
        let composite = try store.saveComposite(jpegData: jpeg, layout: BuiltInLayouts.all[0])
        let shot = Data("shot-1".utf8)
        index.record(key: PhotoLibraryIndex.digest(jpeg), assetID: "copy")
        index.record(key: PhotoLibraryIndex.digest(shot), assetID: "original")
        index.link(compositeID: composite.id, shotDigests: [PhotoLibraryIndex.digest(shot)])
        try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: composite.fileURL.lastPathComponent, kind: .photo, eventID: store.event.id))

        let printer = FakePhotoPrinter(clock: TestClock())
        printer.status = .offline
        let queue = PrintQueue(printer: printer)
        _ = queue.enqueue(composite, copies: 1)

        let photos = FakePhotos()
        photos.library = ["copy", "original", "unrelated"]
        photos.nearby = ["unrelated", "copy"]
        let deleter = EverywhereDeleter(store: store, printQueue: queue, index: index, photos: photos)

        let plan = await deleter.plan(for: .composite(composite))
        #expect(plan.waitingPrints.count == 1)
        #expect(plan.emailRequests == 1)
        #expect(plan.photos.map(\.id) == ["copy", "original", "unrelated"])
        #expect(plan.photos.first { $0.id == "unrelated" }?.role == .nearby)

        try await deleter.delete(plan, photoIDs: ["copy", "original"])
        #expect(store.composites().isEmpty)
        #expect(queue.items.isEmpty)
        #expect(store.shareRecords(forEvent: store.event.id).isEmpty)
        #expect(Set(photos.deleted) == ["copy", "original"])
        #expect(index.shotDigests(forComposite: composite.id).isEmpty)
    }

    @Test func aSessionsOriginalShotsAreRemovedFromTheDeviceAndPhotos() async throws {
        let photos = FakePhotos()
        let assetIDs = SavedItems(), library = IndexBox()
        let h = FlowHarness(saveOriginal: { [assetIDs, library] data in
            // Stands in for PhotoLibrary.save(photo:), which records the new asset in the index.
            let id = "original-\(UUID().uuidString)"
            assetIDs.add(id)
            library.index?.record(key: PhotoLibraryIndex.digest(data), assetID: id)
        }) {
            $0.saveToPhotos = true
            $0.originalsSize = .print
            $0.printingEnabled = false
        }
        library.index = h.photosIndex
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.camera.shotSize = CGSize(width: 3000, height: 2000)
        let composite = try #require(await OriginalShotsTests.runPhoto(h))
        let folder = h.store.eventDirectory.appendingPathComponent(OriginalShot.folder(for: composite.id))
        let keys = h.photosIndex.shotDigests(forComposite: composite.id)
        #expect(h.store.originals(for: composite).count == 3)
        #expect(assetIDs.all.count == 3)
        photos.library = assetIDs.all + ["unrelated"]

        let deleter = EverywhereDeleter(store: h.store, printQueue: h.queue, index: h.photosIndex, photos: photos)
        let plan = await deleter.plan(for: .composite(composite))
        let recorded = plan.photos.filter { $0.role != .nearby }.map(\.id)
        #expect(Set(recorded) == Set(assetIDs.all))
        try await deleter.delete(plan, photoIDs: Set(recorded))

        #expect(h.store.composites().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(h.store.originals(for: composite).isEmpty)
        #expect(photos.library == ["unrelated"])
        #expect(h.photosIndex.shotDigests(forComposite: composite.id).isEmpty)
        #expect(keys.allSatisfy { h.photosIndex.assetIDs(forKey: $0).isEmpty })
    }

    /// A Composite's Photos step is last, so cancelling it keeps nothing on the device.
    /// The Original Shots are the entry's first step, and the entry lists their Photos copies
    /// (found through `compositeShots`) as left behind.
    @Test func cancellingPhotosDeletionStillRemovesTheCompositeAndItsOriginalShots() async throws {
        let store = makeStore()
        let composite = try store.saveComposite(jpegData: Data("with originals".utf8), layout: BuiltInLayouts.all[0])
        let shot = Data("shot".utf8)
        let saved = await store.saveOriginals([Shot(imageData: shot)], for: composite)
        #expect(saved.count == 1)
        let folder = store.eventDirectory.appendingPathComponent(OriginalShot.folder(for: composite.id))
        let photos = FakePhotos()
        photos.library = ["original"]
        photos.deletionError = CancellationError()
        let index = PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json"))
        index.record(key: PhotoLibraryIndex.digest(shot), assetID: "original")
        index.link(compositeID: composite.id, shotDigests: [PhotoLibraryIndex.digest(shot)])
        let deleter = EverywhereDeleter(store: store, printQueue: PrintQueue(printer: FakePhotoPrinter(clock: TestClock())),
                                        index: index, photos: photos)
        let plan = await deleter.plan(for: .composite(composite))
        #expect(plan.photos == [PhotosCandidate(id: "original", role: .cameraOriginal)])

        let outcome = try await deleter.delete(plan, photoIDs: ["original"])

        #expect(outcome == .photosLeftBehind(1))
        #expect(store.originals(for: composite).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(store.composites().isEmpty)
        #expect(photos.library == ["original"])
        let entry = try #require(DeletionJournal(rootURL: store.rootURL).entries().first)
        #expect(entry.photosLeftBehind == ["original"])
        #expect(entry.steps.first == DeletionJournal.Step(action: .originalShots(compositeID: composite.id), done: true))
        #expect(entry.localStepsDone)
    }

    @Test func gifAndMessageFilesAreDeleted() async throws {
        let store = makeStore()
        let gif = try store.saveGif(data: Data("gif".utf8), style: .stopMotion)
        let photos = FakePhotos()
        let deleter = EverywhereDeleter(store: store, printQueue: PrintQueue(printer: FakePhotoPrinter(clock: TestClock())),
                                        index: PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json")), photos: photos)
        try await deleter.delete(await deleter.plan(for: .gif(gif)), photoIDs: [])
        #expect(store.gifs().isEmpty)
    }

    @Test func noPhotosAccessStillDeletesTheRest() async throws {
        let store = makeStore()
        let composite = try store.saveComposite(jpegData: Data("x".utf8), layout: BuiltInLayouts.all[0])
        let photos = FakePhotos()
        photos.authorized = false
        let deleter = EverywhereDeleter(store: store, printQueue: PrintQueue(printer: FakePhotoPrinter(clock: TestClock())),
                                        index: PhotoLibraryIndex(url: store.rootURL.appendingPathComponent("idx.json")), photos: photos)
        let plan = await deleter.plan(for: .composite(composite))
        #expect(!plan.photosAccess)
        try await deleter.delete(plan, photoIDs: [])
        #expect(store.composites().isEmpty)
    }
}
