import Foundation
import Testing
@testable import PhotoboothPOC

@MainActor
private final class LeftBehindPhotos: PhotosLibraryAccess {
    var library: [String]
    var access = true
    var deleted: [[String]] = []
    var deletionError: Error?
    var beforeDelete: (() async -> Void)?

    init(_ library: [String]) { self.library = library }

    func authorize() async -> Bool { access }
    func existing(_ ids: [String]) -> [String] { access ? ids.filter(library.contains) : [] }
    func ids(createdFrom start: Date, to end: Date, videos: Bool) -> [String] { [] }
    func delete(_ ids: [String]) async throws {
        deleted.append(ids)
        await beforeDelete?()
        if let deletionError { throw deletionError }
        library.removeAll(where: ids.contains)
    }
}

/// Status → Photos items left behind: the Operator finishes or keeps
/// the Photos copies of a deletion that finished on the device.
@MainActor
struct PhotosLeftBehindTests {
    @MainActor
    private struct Fixture {
        let store: EventStore
        let gif: Gif
        let key: String
        let index: PhotoLibraryIndex

        var root: URL { store.rootURL }
        var journal: DeletionJournal { DeletionJournal(rootURL: root) }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }
    }

    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LeftBehind-\(UUID().uuidString)")
        let store = EventStore(rootURL: root, defaults: UserDefaults(suiteName: "LeftBehind-\(UUID().uuidString)")!,
                               defaultEventName: "Jess")
        let data = Data("gif-\(UUID())".utf8)
        let gif = try store.saveGif(data: data, style: .stopMotion)
        let key = PhotoLibraryIndex.digest(data)
        let index = PhotoLibraryIndex(url: root.appendingPathComponent("idx.json"))
        index.record(key: key, assetID: "copy-1")
        index.record(key: key, assetID: "copy-2")
        try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: gif.fileURL.lastPathComponent,
                                            kind: .gif, eventID: store.event.id))
        return Fixture(store: store, gif: gif, key: key, index: index)
    }

    private func deleter(_ f: Fixture, photos: LeftBehindPhotos) -> EverywhereDeleter {
        EverywhereDeleter(store: f.store, printQueue: PrintQueue(printer: FakePhotoPrinter(clock: TestClock())),
                          index: f.index, photos: photos)
    }

    /// Deletes the GIF everywhere with both copies selected, and the Operator cancels the iOS confirmation.
    private func leaveCopiesBehind(_ f: Fixture) async throws {
        let photos = LeftBehindPhotos(["copy-1", "copy-2", "unrelated"])
        photos.deletionError = CocoaError(.userCancelled)
        let deleter = deleter(f, photos: photos)
        let outcome = try await deleter.delete(await deleter.plan(for: .gif(f.gif)), photoIDs: ["copy-1", "copy-2"])
        #expect(outcome == .photosLeftBehind(2))
    }

    // MARK: From an interruption fixture

    @Test func aKillDuringThePhotosConfirmationIsListedAndDeleteFromPhotosFinishesIt() async throws {
        let f = try makeFixture()
        defer { f.cleanUp() }
        let snapshot = FileManager.default.temporaryDirectory.appendingPathComponent("LeftBehind-snapshot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: snapshot) }
        // The app is killed while iOS shows the confirmation: the snapshot is the disk at that moment.
        let live = LeftBehindPhotos(["copy-1", "copy-2", "unrelated"])
        live.beforeDelete = {
            try? FileManager.default.removeItem(at: snapshot)
            try? FileManager.default.copyItem(at: f.root, to: snapshot)
        }
        let deleter = deleter(f, photos: live)
        try await deleter.delete(await deleter.plan(for: .gif(f.gif)), photoIDs: ["copy-1", "copy-2"])

        // Relaunch from the snapshot. The library is as it was when the app was killed.
        let relaunched = EventStore(rootURL: snapshot, defaults: UserDefaults(suiteName: "LeftBehind-\(UUID().uuidString)")!)
        let index = PhotoLibraryIndex(url: snapshot.appendingPathComponent("idx.json"))
        #expect(relaunched.replayDeletionJournal(index: index).problems.isEmpty)
        #expect(relaunched.gifs().isEmpty)
        #expect(relaunched.shareRecords(forEvent: relaunched.event.id).isEmpty)
        #expect(index.assetIDs(forKey: f.key).isEmpty)

        let photos = LeftBehindPhotos(["copy-1", "copy-2", "unrelated"])
        let model = PhotosLeftBehind(journal: DeletionJournal(rootURL: snapshot), photos: photos)
        let listing = await model.list()
        #expect(listing.photosAccess)
        #expect(listing.items.map(\.id) == [f.gif.id])
        #expect(listing.items.first?.copies == ["copy-1", "copy-2"])
        #expect(listing.items.first?.entry.noun == "GIF")
        #expect(listing.items.first?.entry.eventID == relaunched.event.id)

        let left = try await model.deleteFromPhotos(f.gif.id)

        #expect(left == 0)
        #expect(photos.deleted == [["copy-1", "copy-2"]])
        #expect(photos.library == ["unrelated"])
        #expect(DeletionJournal(rootURL: snapshot).entries().isEmpty)
        #expect(await model.list().items.isEmpty)
    }

    // MARK: Delete from Photos and Keep them

    @Test func aDeclinedRetryKeepsTheEntry() async throws {
        let f = try makeFixture()
        defer { f.cleanUp() }
        try await leaveCopiesBehind(f)
        let photos = LeftBehindPhotos(["copy-1", "copy-2"])
        photos.deletionError = CocoaError(.userCancelled)
        let model = PhotosLeftBehind(journal: f.journal, photos: photos)

        let left = try await model.deleteFromPhotos(f.gif.id)

        #expect(left == 2)
        #expect(photos.deleted == [["copy-1", "copy-2"]])
        #expect(photos.library == ["copy-1", "copy-2"])
        #expect(f.journal.entries().first?.photosLeftBehind == ["copy-1", "copy-2"])
        #expect(await model.list().items.map(\.copies) == [["copy-1", "copy-2"]])
        // Still blocks nothing: it waits only on Photos.
        #expect(!f.journal.blocksDeletion(ofItem: f.gif.id))
    }

    @Test func keepThemRemovesTheEntryAndLeavesTheLibraryUntouched() async throws {
        let f = try makeFixture()
        defer { f.cleanUp() }
        try await leaveCopiesBehind(f)
        let photos = LeftBehindPhotos(["copy-1", "copy-2", "unrelated"])
        let model = PhotosLeftBehind(journal: f.journal, photos: photos)
        #expect(await model.list().items.count == 1)

        try model.keep(f.gif.id)

        #expect(photos.deleted.isEmpty)
        #expect(photos.library == ["copy-1", "copy-2", "unrelated"])
        #expect(f.journal.entries().isEmpty)
        #expect(await model.list().items.isEmpty)
        #expect(throws: PhotosLeftBehind.LeftBehindError.notLeftBehind) { try model.keep(f.gif.id) }
    }

    @Test func aCopyAlreadyDeletedElsewhereIsntCounted() async throws {
        let f = try makeFixture()
        defer { f.cleanUp() }
        try await leaveCopiesBehind(f)
        // The Operator deleted one copy in the Photos app meanwhile.
        let photos = LeftBehindPhotos(["copy-2", "unrelated"])
        let model = PhotosLeftBehind(journal: f.journal, photos: photos)

        #expect(await model.list().items.map(\.copies) == [["copy-2"]])
        let left = try await model.deleteFromPhotos(f.gif.id)

        #expect(left == 0)
        #expect(photos.deleted == [["copy-2"]])
        #expect(photos.library == ["unrelated"])
        #expect(f.journal.entries().isEmpty)
    }

    @Test func everyCopyDeletedElsewhereRemovesTheEntryWithoutAsking() async throws {
        let f = try makeFixture()
        defer { f.cleanUp() }
        try await leaveCopiesBehind(f)
        let photos = LeftBehindPhotos(["unrelated"])
        let model = PhotosLeftBehind(journal: f.journal, photos: photos)

        #expect(await model.list().items.isEmpty)

        #expect(photos.deleted.isEmpty)
        #expect(f.journal.entries().isEmpty)
    }

    @Test func withPhotosAccessOffTheEntriesStay() async throws {
        let f = try makeFixture()
        defer { f.cleanUp() }
        try await leaveCopiesBehind(f)
        let photos = LeftBehindPhotos(["copy-1", "copy-2"])
        photos.access = false
        let model = PhotosLeftBehind(journal: f.journal, photos: photos)

        let listing = await model.list()

        #expect(!listing.photosAccess)
        #expect(listing.items.map(\.id) == [f.gif.id])
        await #expect(throws: PhotosLeftBehind.LeftBehindError.noPhotosAccess) { try await model.deleteFromPhotos(f.gif.id) }
        #expect(photos.deleted.isEmpty)
        #expect(f.journal.entries().first?.photosLeftBehind == ["copy-1", "copy-2"])
    }

    @Test func anEntryWithLocalStepsLeftIsntListedOrDismissed() throws {
        let f = try makeFixture()
        defer { f.cleanUp() }
        let entry = DeletionJournal.Entry(itemID: f.gif.id, eventID: f.store.event.id, noun: "GIF", steps: [
            .init(action: .files(paths: [try f.journal.relativePath(for: f.gif.fileURL)])),
            .init(action: .photos(assetIDs: ["copy-1"])),
        ])
        try f.journal.save(entry)
        let model = PhotosLeftBehind(journal: f.journal, photos: LeftBehindPhotos(["copy-1"]))

        #expect(model.entries().isEmpty)
        #expect(throws: PhotosLeftBehind.LeftBehindError.notLeftBehind) { try model.keep(f.gif.id) }
        #expect(f.journal.entries().map(\.itemID) == [f.gif.id])
    }

    @Test func titlesUseTheOperatorsWords() {
        #expect(PhotosLeftBehind.title(forNoun: "photo") == "Composite")
        #expect(PhotosLeftBehind.title(forNoun: "GIF") == "GIF")
        #expect(PhotosLeftBehind.title(forNoun: "message") == "Guestbook Message")
        #expect(PhotosLeftBehind.title(forNoun: "Original Shots") == "Original Shots")
    }
}
