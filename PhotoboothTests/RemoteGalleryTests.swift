import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// The Remote's Gallery screen model against a fake booth: paging, the filter, refreshing on a new
/// Session, the locked Event, and that nothing from a guest stays on the phone afterwards.
@MainActor
struct RemoteGalleryTests {
    /// A booth's Gallery in memory. Downloads are written by the real `RemoteDownload.Writer` into
    /// this test's own folder, so the test can look at the disk.
    @MainActor
    final class FakeBooth: RemoteGallerySource {
        var items: [RemoteMediaItem]
        var locked = false
        var answers = true
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RemoteGalleryTests-\(UUID().uuidString)")
        private(set) var queries: [RemoteMediaQuery] = []
        /// When set, a download waits here after its first chunk until the test resumes it.
        var holdDownload: CheckedContinuation<Void, Never>?
        var holdsDownloads = false
        private(set) var partialFiles: [URL] = []

        init(items: [RemoteMediaItem]) { self.items = items }

        func request(_ query: RemoteMediaQuery) async -> RemoteMediaResult? {
            queries.append(query)
            guard answers else { return nil }
            if locked { return .locked }
            switch query {
            case .listMedia(let page, let pageSize):
                let start = min(page * pageSize, items.count)
                return .page(RemoteMediaPage(page: page, pageSize: pageSize, items: Array(items[start..<min(start + pageSize, items.count)]),
                                             total: items.count))
            case .thumbnail(let id):
                guard let item = items.first(where: { $0.id == id }) else { return .notFound }
                if item.kind == .message { return .notFound }
                return .thumbnail(PartyScene.shotJPEG(size: CGSize(width: 30, height: 20), variant: 1))
            case .fetchMedia, .eventSetup, .liveFrame, .printPreview:
                return .notFound
            }
        }

        func download(id: UUID, progress: @MainActor (_ received: Int, _ total: Int) -> Void) async throws -> RemoteDownload {
            queries.append(.fetchMedia(id: id, offset: 0, length: RemoteMediaChunk.maxLength))
            guard let item = items.first(where: { $0.id == id }) else { throw RemoteDownloadError.notFound }
            guard item.canFetchFullSize else { throw RemoteDownloadError.refused(.noFullSize) }
            let jpeg = PartyScene.shotJPEG(size: CGSize(width: 300, height: 200), variant: 2)
            let half = jpeg.count / 2
            let writer = try RemoteDownload.Writer(in: folder, contentType: "image/jpeg")
            partialFiles.append(writer.url)
            do {
                try writer.append(jpeg.prefix(half))
                progress(half, jpeg.count)
                if holdsDownloads {
                    await withCheckedContinuation { holdDownload = $0 }
                }
                // As `RemoteClient.download` does before each chunk.
                try Task.checkCancellation()
                try writer.append(jpeg.suffix(from: half))
                progress(jpeg.count, jpeg.count)
                return try writer.finish(contentType: "image/jpeg", size: jpeg.count)
            } catch {
                writer.discard()
                throw error
            }
        }

        private(set) var commands: [RemoteCommand] = []
        /// The booth's answer to a command; by default it reprints, and deletes leaving `photosLeft` copies.
        var refusal: RemoteRefusal?
        var photosLeft = 0
        /// What unlocks this fake booth's Protected Event.
        var unlockPassword = "open sesame"

        func send(_ command: RemoteCommand) async -> RemoteResult? {
            commands.append(command)
            guard answers else { return nil }
            if let refusal { return .refused(refusal) }
            switch command {
            case .deleteEverywhere(let id):
                items.removeAll { $0.id == id }
                return .deleted(photosCopiesLeft: photosLeft)
            case .unlockEvent(let given):
                guard given.revealed == unlockPassword else { return .refused(.wrongPassword(triesLeft: 4)) }
                locked = false
                return .ok
            default:
                return .ok
            }
        }

        var filesOnDisk: Int { RemoteDownload.filesOnDisk(in: folder) }

        func resumeDownload() {
            holdDownload?.resume()
            holdDownload = nil
        }

        var listings: [Int] {
            queries.compactMap { if case .listMedia(let page, _) = $0 { return page } else { return nil } }
        }
    }

    private static func items(_ count: Int, kinds: [RemoteMediaItem.Kind] = [.composite], from start: Date = Date()) -> [RemoteMediaItem] {
        (0..<count).map { index in
            let kind = kinds[index % kinds.count]
            return RemoteMediaItem(id: UUID(), kind: kind, createdAt: start.addingTimeInterval(-Double(index) * 60),
                                   layoutName: kind == .composite ? "Single" : nil,
                                   canFetchFullSize: kind != .message, canReprint: kind == .composite)
        }
    }

    /// Waits for the main actor's other work (the download task) to catch up.
    private func settle(until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - Listing

    @Test func pagesInAsTheGridAsksAndStopsAtTheEnd() async {
        let booth = FakeBooth(items: Self.items(25))
        let gallery = RemoteGallery(source: booth, pageSize: 10, downloadFolder: booth.folder)
        await gallery.start()
        #expect(gallery.phase == .loaded)
        #expect(gallery.items.map(\.id) == booth.items.prefix(10).map(\.id))
        #expect(gallery.total == 25)
        #expect(gallery.hasMore)

        await gallery.loadNextPage()
        await gallery.loadNextPage()
        #expect(gallery.items.map(\.id) == booth.items.map(\.id))
        #expect(!gallery.hasMore)
        // Nothing more is asked for once every page is here.
        await gallery.loadNextPage()
        #expect(booth.listings == [0, 1, 2])
    }

    @Test func theEndOfTheGridAsksAgainWhenTheBoothMissesAPage() async {
        let booth = FakeBooth(items: Self.items(25))
        let gallery = RemoteGallery(source: booth, pageSize: 10, downloadFolder: booth.folder)
        await gallery.start()
        booth.answers = false
        let asking = Task { await gallery.loadNextPageWhileShown() }
        await settle { booth.listings.count >= 2 }
        booth.answers = true
        await asking.value
        #expect(gallery.pagesLoaded == 2)
        #expect(gallery.items.count == 20)
        #expect(gallery.phase == .loaded)
    }

    @Test func aNewSessionBetweenPagesDoesNotRepeatAnItem() async {
        let booth = FakeBooth(items: Self.items(20))
        let gallery = RemoteGallery(source: booth, pageSize: 10, downloadFolder: booth.folder)
        await gallery.start()
        // Two new items push the next page down by two.
        booth.items.insert(contentsOf: Self.items(2, from: Date().addingTimeInterval(60)), at: 0)
        await gallery.loadNextPage()
        #expect(Set(gallery.items.map(\.id)).count == gallery.items.count)
        await gallery.loadNextPage()
        #expect(!gallery.hasMore)
        // Every item listed once; the two new ones come with the next refresh.
        #expect(gallery.items.map(\.id) == booth.items.suffix(20).map(\.id))
    }

    @Test func theFilterShowsOneKind() async {
        let booth = FakeBooth(items: Self.items(9, kinds: [.composite, .gif, .message]))
        let gallery = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await gallery.start()
        gallery.filter = .gifs
        #expect(gallery.visibleItems.count == 3)
        #expect(gallery.visibleItems.allSatisfy { $0.kind == .gif })
        gallery.filter = .messages
        #expect(gallery.visibleItems.allSatisfy { $0.kind == .message })
        gallery.filter = .photos
        #expect(gallery.visibleItems.allSatisfy { $0.kind == .composite })
        gallery.filter = .all
        #expect(gallery.visibleItems.count == 9)
    }

    @Test func refreshAddsNewItemsAndDropsDeletedOnesKeepingTheRest() async {
        let booth = FakeBooth(items: Self.items(15))
        let gallery = RemoteGallery(source: booth, pageSize: 10, downloadFolder: booth.folder)
        await gallery.start()
        await gallery.loadNextPage()
        let kept = booth.items[3]
        await gallery.loadThumbnail(kept.id)
        let deleted = booth.items[1]
        await gallery.loadThumbnail(deleted.id)

        let new = Self.items(1, from: Date().addingTimeInterval(60))
        booth.items.removeAll { $0.id == deleted.id }
        booth.items.insert(contentsOf: new, at: 0)
        await gallery.refresh()

        #expect(gallery.items.map(\.id) == booth.items.map(\.id))
        #expect(gallery.total == 15)
        // The kept item's thumbnail stays in memory; the deleted item's goes.
        #expect(gallery.thumbnails[kept.id] != nil)
        #expect(gallery.thumbnails[deleted.id] == nil)
    }

    @Test func aLockedEventShowsLockedAndNothingElse() async {
        let booth = FakeBooth(items: Self.items(3))
        booth.locked = true
        let gallery = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await gallery.start()
        #expect(gallery.phase == .locked)
        #expect(gallery.items.isEmpty)

        // Locked at the booth while browsing.
        booth.locked = false
        let browsing = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await browsing.start()
        booth.locked = true
        await browsing.loadThumbnail(booth.items[0].id)
        #expect(browsing.phase == .locked)
        #expect(browsing.items.isEmpty)
        #expect(browsing.thumbnails.isEmpty)
    }

    /// The locked screen's password goes to the booth once; a wrong one keeps the
    /// Gallery locked with the booth's message, the right one lists it.
    @Test func unlockingSendsThePasswordOnceAndListsOnSuccess() async {
        let booth = FakeBooth(items: Self.items(3))
        booth.locked = true
        let gallery = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await gallery.start()
        #expect(gallery.phase == .locked)

        #expect(await gallery.unlock(password: "nope") == .refused(.wrongPassword(triesLeft: 4)))
        #expect(gallery.phase == .locked)
        #expect(gallery.items.isEmpty)
        #expect(gallery.outcome == nil)

        #expect(await gallery.unlock(password: "") == nil)
        #expect(await gallery.unlock(password: "open sesame") == .ok)
        #expect(gallery.phase == .loaded)
        #expect(gallery.items.count == 3)
        #expect(!gallery.isUnlocking)
        let sent = booth.commands.compactMap { if case .unlockEvent(let password) = $0 { password.revealed } else { nil } }
        #expect(sent == ["nope", "open sesame"])

        // The booth's lockout comes back as is.
        booth.locked = true
        booth.refusal = .tooManyTries(minutesLeft: 10)
        let later = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await later.start()
        #expect(await later.unlock(password: "open sesame") == .refused(.tooManyTries(minutesLeft: 10)))
        #expect(later.phase == .locked)
    }

    @Test func noAnswerOffersTryAgain() async {
        let booth = FakeBooth(items: Self.items(3))
        booth.answers = false
        let gallery = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await gallery.start()
        #expect(gallery.phase == .noAnswer)
        booth.answers = true
        await gallery.start()
        #expect(gallery.phase == .loaded)
        #expect(gallery.items.count == 3)
    }

    // MARK: - Thumbnails

    @Test func thumbnailsLiveInMemoryOnlyAndGoWithTheScreen() async {
        let booth = FakeBooth(items: Self.items(3, kinds: [.composite, .message]))
        let gallery = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await gallery.start()
        for item in booth.items { await gallery.loadThumbnail(item.id) }
        #expect(gallery.thumbnails.count == 2)
        // A Message without a poster frame shows a placeholder and isn't asked for again.
        #expect(gallery.missingThumbnails == [booth.items[1].id])
        let asked = booth.queries.count
        for item in booth.items { await gallery.loadThumbnail(item.id) }
        #expect(booth.queries.count == asked)

        gallery.close()
        #expect(gallery.thumbnails.isEmpty)
        #expect(gallery.items.isEmpty)
        #expect(booth.filesOnDisk == 0)
    }

    // MARK: - Viewer

    @Test func aCompositeDownloadsForTheViewerAndIsDeletedWhenItCloses() async throws {
        let booth = FakeBooth(items: Self.items(2))
        let gallery = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await gallery.start()
        gallery.open(booth.items[0])
        await settle { gallery.viewer?.download != nil }

        let viewer = try #require(gallery.viewer)
        let download = try #require(viewer.download)
        #expect(FileManager.default.fileExists(atPath: download.url.path))
        #expect(viewer.fraction == 1)
        #expect(viewer.image != nil)
        #expect(booth.filesOnDisk == 1)

        gallery.closeViewer()
        #expect(gallery.viewer == nil)
        #expect(!FileManager.default.fileExists(atPath: download.url.path))
        #expect(booth.filesOnDisk == 0)
    }

    @Test func leavingMidDownloadStopsItAndLeavesNoFile() async throws {
        let booth = FakeBooth(items: Self.items(2))
        booth.holdsDownloads = true
        let gallery = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await gallery.start()
        gallery.open(booth.items[0])
        await settle { booth.holdDownload != nil }
        #expect(gallery.viewer?.received ?? 0 > 0)
        #expect(booth.filesOnDisk == 1)

        gallery.close()
        booth.resumeDownload()
        await settle { booth.filesOnDisk == 0 }
        #expect(booth.filesOnDisk == 0)
        #expect(gallery.viewer == nil)
    }

    @Test func aDownloadThatFinishesAfterTheViewerClosedIsDeleted() async throws {
        let booth = FakeBooth(items: Self.items(2))
        booth.holdsDownloads = true
        let gallery = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await gallery.start()
        gallery.open(booth.items[0])
        await settle { booth.holdDownload != nil }
        // Another item opens: the first download's task is cancelled, its file removed.
        gallery.open(booth.items[1])
        booth.resumeDownload()
        await settle { booth.holdDownload != nil }
        booth.resumeDownload()
        await settle { gallery.viewer?.download != nil }
        #expect(gallery.viewer?.item.id == booth.items[1].id)
        #expect(booth.filesOnDisk == 1)
        gallery.close()
        #expect(booth.filesOnDisk == 0)
    }

    @Test func closingTheGalleryClearsWhatAKilledAppLeftBehind() async throws {
        let booth = FakeBooth(items: Self.items(1))
        try FileManager.default.createDirectory(at: booth.folder, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: booth.folder.appendingPathComponent("left-behind.jpg"))
        let gallery = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await gallery.start()
        gallery.close()
        #expect(booth.filesOnDisk == 0)
    }

    @Test func aGuestbookMessageHasNoFullSize() async {
        let booth = FakeBooth(items: Self.items(2, kinds: [.message, .composite]))
        let gallery = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await gallery.start()
        gallery.open(booth.items[0])
        #expect(gallery.viewer == nil)
        #expect(!booth.queries.contains { if case .fetchMedia = $0 { return true } else { return false } })
    }

    @Test func aFailedDownloadSaysWhy() async {
        let booth = FakeBooth(items: Self.items(1))
        let gallery = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await gallery.start()
        let gone = booth.items[0]
        booth.items = []
        gallery.open(gone)
        await settle { gallery.viewer?.error != nil }
        #expect(gallery.viewer?.error == RemoteDownloadError.notFound.message)
        #expect(booth.filesOnDisk == 0)
    }

    // MARK: - Reprint and Delete everywhere

    @Test func aReprintSendsTheCopiesAndShowsTheBoothsAnswer() async {
        let booth = FakeBooth(items: Self.items(2))
        let gallery = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await gallery.start()
        let result = await gallery.reprint(booth.items[0], copies: 2)
        #expect(result == .ok)
        #expect(booth.commands == [.reprint(mediaID: booth.items[0].id, copies: 2)])
        #expect(gallery.outcome == .init(text: "Sent 2 copies to the Print Queue", value: "ok", isOK: true))

        booth.refusal = .sessionInProgress
        await gallery.reprint(booth.items[0], copies: 1)
        #expect(gallery.outcome == .init(text: "Refused: A Session is in progress", value: "refused:sessionInProgress", isOK: false))
        #expect(gallery.items.count == 2)
    }

    @Test func aDeletedItemLeavesThePhoneAtOnce() async throws {
        let booth = FakeBooth(items: Self.items(3))
        let gallery = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await gallery.start()
        let doomed = booth.items[1]
        await gallery.loadThumbnail(doomed.id)
        gallery.open(doomed)
        await settle { gallery.viewer?.download != nil }
        let download = try #require(gallery.viewer?.download)

        let result = await gallery.deleteEverywhere(doomed)

        #expect(result == .deleted(photosCopiesLeft: 0))
        #expect(gallery.viewer == nil)
        #expect(!FileManager.default.fileExists(atPath: download.url.path))
        #expect(!gallery.items.contains { $0.id == doomed.id })
        #expect(gallery.total == 2)
        #expect(gallery.thumbnails[doomed.id] == nil)
        #expect(gallery.outcome == .init(text: "Removed everywhere", value: "deleted:0", isOK: true))
    }

    @Test func photosCopiesLeftAtTheBoothAreNamed() async {
        let booth = FakeBooth(items: Self.items(2))
        booth.photosLeft = 2
        let gallery = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await gallery.start()
        await gallery.deleteEverywhere(booth.items[0])
        #expect(gallery.outcome?.text == "Removed. Photos copies wait for a tap at the booth")
        #expect(gallery.outcome?.value == "deleted:2")
    }

    @Test func aRefusedDeleteKeepsTheItemAndSaysWhy() async {
        let booth = FakeBooth(items: Self.items(2))
        booth.refusal = .eventLocked
        let gallery = RemoteGallery(source: booth, downloadFolder: booth.folder)
        await gallery.start()
        let item = booth.items[0]
        let result = await gallery.deleteEverywhere(item)
        #expect(result == .refused(.eventLocked))
        #expect(gallery.items.contains { $0.id == item.id })
        #expect(gallery.outcome?.text == "Refused: This Event is locked at the booth")
    }

    @Test func theConfirmListsWhatGoesForEachKind() {
        let composite = RemoteDeleteConfirmView.whatGoes(.composite)
        #expect(composite.contains("Its Original Shots on the booth"))
        #expect(composite.contains("Its Prints in the Print Queue"))
        #expect(composite.contains("Collages made from its Shots"))
        #expect(composite.contains("\"Email me\" requests for it"))
        #expect(composite.contains("Its copies in the iPad's Photos app"))
        #expect(!RemoteDeleteConfirmView.whatGoes(.gif).contains { $0.contains("Original Shots") || $0.contains("Prints") })
    }
}
