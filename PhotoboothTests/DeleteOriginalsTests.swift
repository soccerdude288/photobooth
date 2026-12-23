import Foundation
import Testing
@testable import PhotoboothPOC

@MainActor
private final class OriginalsPhotos: PhotosLibraryAccess {
    var library: [String] = []
    var deleted: [String] = []
    var authorized = true
    var authorizeCalls = 0
    var deletionError: Error?
    func authorize() async -> Bool { authorizeCalls += 1; return authorized }
    func existing(_ ids: [String]) -> [String] { ids.filter(library.contains) }
    func ids(createdFrom start: Date, to end: Date, videos: Bool) -> [String] { [] }
    func delete(_ ids: [String]) async throws {
        if let deletionError { throw deletionError }
        deleted += ids
        library.removeAll(where: ids.contains)
    }
}

private final class IndexHolder: @unchecked Sendable {
    var index: PhotoLibraryIndex?
}

/// Delete originals on an Event. Serialized: Protected
/// Events share `SealedMediaCache.shared`.
@Suite(.serialized)
@MainActor
struct DeleteOriginalsTests {
    /// A harness whose Photos saves record asset ids in its index, as `PhotoLibrary.save(photo:)` does.
    /// The fake camera's Shots are smaller than Large, so each Original Shot is the camera's file byte
    /// for byte: the Full-size case, where an Original Shot's digest is also the camera file's.
    private static func harness(_ configure: @escaping (inout Event) -> Void = { _ in }) -> (FlowHarness, composite: SavedItems, originals: SavedItems) {
        let compositeIDs = SavedItems(), originalIDs = SavedItems(), holder = IndexHolder()
        let h = FlowHarness(savePhoto: { [compositeIDs, holder] data in
            let id = "composite-\(UUID().uuidString)"
            compositeIDs.add(id)
            holder.index?.record(key: PhotoLibraryIndex.digest(data), assetID: id)
        }, saveOriginal: { [originalIDs, holder] data in
            let id = "original-\(UUID().uuidString)"
            originalIDs.add(id)
            holder.index?.record(key: PhotoLibraryIndex.digest(data), assetID: id)
        }) {
            $0.saveToPhotos = true
            $0.printingEnabled = false
            configure(&$0)
        }
        holder.index = h.photosIndex
        return (h, compositeIDs, originalIDs)
    }

    /// Runs a Photo Session and, with Save to Photos on, waits for its Composite's Photos copy.
    private static func runPhoto(_ h: FlowHarness) async throws -> Composite {
        let composite = try #require(await OriginalShotsTests.runPhoto(h))
        let key = try digest(composite)
        for _ in 0..<100 where h.store.event.saveToPhotos && h.photosIndex.assetIDs(forKey: key).isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        return composite
    }

    private static func digest(_ composite: Composite) throws -> String {
        PhotoLibraryIndex.digest(try Data(contentsOf: composite.fileURL))
    }

    private static func originalsFolder(_ h: FlowHarness, _ eventID: UUID? = nil) -> URL {
        h.store.directory(forEvent: eventID ?? h.store.event.id).appendingPathComponent("Originals")
    }

    @Test func everythingElseInTheEventSurvives() async throws {
        let (h, compositeCopies, originalCopies) = Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let first = try await Self.runPhoto(h)
        let second = try await Self.runPhoto(h)
        let gif = try h.store.saveGif(data: Data("gif".utf8), style: .stopMotion)
        let message = try h.store.importGuestbookMessage(GuestbookMessage(fileURL: URL(fileURLWithPath: "/nowhere/m.mov"), duration: 3))
        try h.store.addShareRecord(ShareRecord(email: "a@b.co", fileName: first.fileURL.lastPathComponent, kind: .photo,
                                               eventID: h.store.event.id))
        let compositeBytes = try [first, second].map { try Data(contentsOf: $0.fileURL) }
        let linked = [first, second].map { h.photosIndex.shotDigests(forComposite: $0.id) }
        #expect(h.store.originals(for: first).count == 3)
        #expect(originalCopies.all.count == 6)
        #expect(compositeCopies.all.count == 2)

        let photos = OriginalsPhotos()
        photos.library = compositeCopies.all + originalCopies.all + ["unrelated"]
        let deleter = EverywhereDeleter(store: h.store, printQueue: h.queue, index: h.photosIndex, photos: photos)
        let plan = await deleter.planOriginals(for: h.store.event)
        #expect(Set(plan.compositeIDs) == [first.id, second.id])
        try await deleter.deleteOriginals(plan)

        #expect(!FileManager.default.fileExists(atPath: Self.originalsFolder(h).path) ||
                ProtectedEventTests.files(in: Self.originalsFolder(h)).isEmpty)
        #expect(h.store.originals(for: first).isEmpty)
        #expect(h.store.originalsSize(forEvent: h.store.event.id) == 0)
        #expect(h.store.composites().map(\.id) == [first.id, second.id])
        #expect(try [first, second].map { try Data(contentsOf: $0.fileURL) } == compositeBytes)
        #expect(h.store.gifs().map(\.id) == [gif.id])
        #expect(h.store.guestbookMessages().map(\.id) == [message.id])
        #expect(h.store.shareRecords(forEvent: h.store.event.id).count == 1)
        // Only the Original Shots' Photos copies went: the Composites' own copies stay, still indexed,
        // and so do the Composites' Shot links Delete everywhere uses later.
        #expect(Set(photos.deleted) == Set(originalCopies.all))
        #expect(Set(photos.library) == Set(compositeCopies.all + ["unrelated"]))
        #expect(try [first, second].allSatisfy { !h.photosIndex.assetIDs(forKey: try Self.digest($0)).isEmpty })
        #expect([first, second].map { h.photosIndex.shotDigests(forComposite: $0.id) } == linked)
        #expect(h.store.lastError == nil)
        #expect(DeletionJournal(rootURL: h.store.rootURL).entries().isEmpty)
    }

    @Test func theSizeShownMatchesTheFilesAndIsWhatDeletingFrees() async throws {
        let (h, _, _) = Self.harness { $0.saveToPhotos = false }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let composite = try await Self.runPhoto(h)
        let files = ProtectedEventTests.files(in: Self.originalsFolder(h))
        #expect(files.count == 6) // a .jpg and a .json per Shot
        let allocated = try files.reduce(Int64(0)) {
            $0 + Int64(try $1.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize ?? 0)
        }
        let shown = h.store.originalsSize(forEvent: h.store.event.id)
        #expect(shown == allocated)
        #expect(shown >= Int64(try h.store.originals(for: composite).map { try Data(contentsOf: $0.fileURL).count }.reduce(0, +)))

        let before = h.store.summary(forEvent: h.store.event.id).bytesOnDisk
        let photos = OriginalsPhotos()
        let deleter = EverywhereDeleter(store: h.store, printQueue: h.queue, index: h.photosIndex, photos: photos)
        let plan = await deleter.planOriginals(for: h.store.event)
        #expect(plan.bytes == shown)
        try await deleter.deleteOriginals(plan)
        #expect(before - h.store.summary(forEvent: h.store.event.id).bytesOnDisk == shown)
        // Nothing went to Photos, so Photos access was never asked for.
        #expect(photos.authorizeCalls == 0)
    }

    @Test func withPhotosAccessOffTheCopiesStayFindableByDeleteEverywhere() async throws {
        let (h, _, originalCopies) = Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let composite = try await Self.runPhoto(h)
        let photos = OriginalsPhotos()
        photos.library = originalCopies.all
        photos.authorized = false
        let deleter = EverywhereDeleter(store: h.store, printQueue: h.queue, index: h.photosIndex, photos: photos)
        let plan = await deleter.planOriginals(for: h.store.event)
        #expect(!plan.photosAccess)
        try await deleter.deleteOriginals(plan)
        #expect(h.store.originals(for: composite).isEmpty)
        #expect(photos.deleted.isEmpty)

        photos.authorized = true
        let everywhere = await deleter.plan(for: .composite(composite))
        #expect(Set(everywhere.photos.filter { $0.role == .cameraOriginal }.map(\.id)) == Set(originalCopies.all))
    }

    /// Photos goes last: cancelling the iOS confirmation no longer keeps the Original Shots.
    @Test func cancellingPhotosDeletionStillRemovesTheOriginalShotsAndLeavesTheirCopies() async throws {
        let (h, compositeCopies, originalCopies) = Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let composite = try await Self.runPhoto(h)
        let linked = h.photosIndex.shotDigests(forComposite: composite.id)
        let photos = OriginalsPhotos()
        photos.library = compositeCopies.all + originalCopies.all
        photos.deletionError = CancellationError()
        let deleter = EverywhereDeleter(store: h.store, printQueue: h.queue, index: h.photosIndex, photos: photos)
        let plan = await deleter.planOriginals(for: h.store.event)
        let outcome = try await deleter.deleteOriginals(plan)

        #expect(outcome == .photosLeftBehind(originalCopies.all.count))
        #expect(h.store.originals(for: composite).isEmpty)
        #expect(h.store.originalsSize(forEvent: h.store.event.id) == 0)
        #expect(h.store.composites().map(\.id) == [composite.id])
        #expect(Set(photos.library) == Set(compositeCopies.all + originalCopies.all))
        // The entry lists the copies left behind; the deleted Original Shots' keys are forgotten, the link stays.
        let left = DeletionJournal(rootURL: h.store.rootURL).entries()
        #expect(left.count == 1)
        #expect(left.first?.localStepsDone == true)
        #expect(Set(left.first?.photosLeftBehind ?? []) == Set(originalCopies.all))
        #expect(plan.indexKeys.allSatisfy { h.photosIndex.assetIDs(forKey: $0).isEmpty })
        #expect(h.photosIndex.shotDigests(forComposite: composite.id) == linked)
        #expect(h.store.saveErrors.entries.contains { $0.message.contains("Photos items left behind") })
    }

    @Test func aSessionFinishingAfterPlanningMakesThePlanStale() async throws {
        let (h, _, _) = Self.harness { $0.saveToPhotos = false }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let first = try await Self.runPhoto(h)
        let deleter = EverywhereDeleter(store: h.store, printQueue: h.queue, index: h.photosIndex, photos: OriginalsPhotos())
        let plan = await deleter.planOriginals(for: h.store.event)
        let second = try await Self.runPhoto(h)
        await #expect(throws: EverywhereDeleter.DeletionError.self) { try await deleter.deleteOriginals(plan) }
        #expect(h.store.originals(for: first).count == 3)
        #expect(h.store.originals(for: second).count == 3)
        #expect(DeletionJournal(rootURL: h.store.rootURL).entries().isEmpty)
    }

    @Test func aPastEventsOriginalShotsCanBeDeleted() async throws {
        let (h, _, originalCopies) = Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let composite = try await Self.runPhoto(h)
        let past = h.store.event
        h.store.startNewEvent(named: "Next party")
        let photos = OriginalsPhotos()
        photos.library = originalCopies.all
        let deleter = EverywhereDeleter(store: h.store, printQueue: h.queue, index: h.photosIndex, photos: photos)
        let plan = await deleter.planOriginals(for: past)
        #expect(plan.compositeIDs == [composite.id])
        try await deleter.deleteOriginals(plan)
        #expect(h.store.originalsSize(forEvent: past.id) == 0)
        #expect(Set(photos.deleted) == Set(originalCopies.all))
        h.store.switchToEvent(id: past.id)
        #expect(h.store.composites().map(\.id) == [composite.id])
    }

    @Test func aProtectedEventMustBeUnlockedAndLosesItsSealedFilesAndUnlockedCopies() async throws {
        let (h, _) = try await ProtectedEventTests.protectedHarness { $0.printingEnabled = false }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let composite = try #require(await OriginalShotsTests.runPhoto(h))
        #expect(ProtectedEventTests.files(in: Self.originalsFolder(h)).count == 3)
        let photos = OriginalsPhotos()
        let deleter = EverywhereDeleter(store: h.store, printQueue: h.queue, index: h.photosIndex, photos: photos)

        // Locked: refused, nothing removed.
        let lockedPlan = await deleter.planOriginals(for: h.store.event)
        await #expect(throws: EverywhereDeleter.DeletionError.self) { try await deleter.deleteOriginals(lockedPlan) }
        #expect(ProtectedEventTests.files(in: Self.originalsFolder(h)).count == 3)
        #expect(DeletionJournal(rootURL: h.store.rootURL).entries().isEmpty)

        try await h.store.unlock(password: ProtectedEventTests.password)
        #expect(h.store.originals(for: composite).count == 3)
        let opened = h.store.unlockedCacheURL.appendingPathComponent(OriginalShot.folder(for: composite.id))
        #expect(!ProtectedEventTests.files(in: opened).isEmpty)
        let plan = await deleter.planOriginals(for: h.store.event)
        try await deleter.deleteOriginals(plan)
        #expect(ProtectedEventTests.files(in: Self.originalsFolder(h)).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: opened.path))
        #expect(h.store.originals(for: composite).isEmpty)
        #expect(h.store.composites().map(\.id) == [composite.id])
        #expect(photos.authorizeCalls == 0)
    }
}
