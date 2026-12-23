import Foundation
import ImageIO
import Observation
import UIKit

/// Where a Remote Gallery gets its listing, thumbnails and full-size files: the booth's link, or a
/// fake in unit tests and `-screen` previews.
@MainActor
protocol RemoteGallerySource: AnyObject {
    /// A Gallery request; nil when there's no connection or no answer came in time.
    func request(_ query: RemoteMediaQuery) async -> RemoteMediaResult?
    /// A Composite's or GIF's full-size file in a temp file (`RemoteClient.download`).
    func download(id: UUID, progress: @MainActor (_ received: Int, _ total: Int) -> Void) async throws -> RemoteDownload
    /// A command (Reprint, Delete everywhere); nil when there's no connection or no reply came in time.
    func send(_ command: RemoteCommand) async -> RemoteResult?
}

extension BoothLink: RemoteGallerySource {}

/// The Remote's Gallery while its screen is open: the booth's items newest first, paged as the
/// Operator scrolls, their thumbnails and the item open in the viewer.
///
/// Nothing from a guest stays on the phone: thumbnails
/// live only in `thumbnails`, which the screen drops with this object, and a full-size download is
/// deleted when the viewer closes or the screen goes (`close()`).
@Observable
@MainActor
final class RemoteGallery {
    enum Filter: String, CaseIterable, Identifiable, Sendable {
        case all, photos, gifs, messages

        var id: Self { self }

        var title: String {
            switch self {
            case .all: return "All"
            case .photos: return "Photos"
            case .gifs: return "GIFs"
            case .messages: return "Messages"
            }
        }

        func includes(_ item: RemoteMediaItem) -> Bool {
            switch self {
            case .all: return true
            case .photos: return item.kind == .composite
            case .gifs: return item.kind == .gif
            case .messages: return item.kind == .message
            }
        }
    }

    enum Phase: Equatable, Sendable {
        /// The first page hasn't come yet.
        case loading
        case loaded
        /// A Protected Event that's locked at the booth: nothing is listed.
        case locked
        /// The booth didn't answer the listing.
        case noAnswer
    }

    /// The item open in the viewer, and its download.
    struct Viewer: Identifiable {
        var item: RemoteMediaItem
        var id: UUID { item.id }
        var received = 0
        var total = 0
        /// The full-size file, once it's all here. Deleted when the viewer closes.
        var download: RemoteDownload?
        /// A Composite drawn at screen size (a GIF plays from `download`).
        var image: UIImage?
        var error: String?

        var fraction: Double { total > 0 ? min(Double(received) / Double(total), 1) : 0 }
    }

    /// Items the booth has listed so far, newest first.
    private(set) var items: [RemoteMediaItem] = []
    /// Everything in the booth's Gallery.
    private(set) var total = 0
    private(set) var phase: Phase = .loading
    var filter: Filter = .all
    /// Thumbnails fetched this visit, in memory only.
    private(set) var thumbnails: [UUID: UIImage] = [:]
    /// Items whose thumbnail the booth couldn't make (a Guestbook Message without a poster frame).
    private(set) var missingThumbnails: Set<UUID> = []
    private(set) var viewer: Viewer?

    /// The booth's answer to the last Reprint or Delete everywhere.
    struct Outcome: Equatable, Sendable {
        var text: String
        /// `RemoteDashboard.outcomeValue`, for UI tests.
        var value: String
        var isOK: Bool
    }

    private(set) var outcome: Outcome?
    /// A Reprint or Delete everywhere is waiting for the booth; the buttons wait with it.
    private(set) var isSending = false

    let pageSize: Int
    /// Most thumbnail requests in flight at once: the booth makes them one at a time, and a fast
    /// scroll shouldn't queue requests there that time out.
    static let maxThumbnailsInFlight = 3
    /// How long a cell stays in view before its thumbnail is asked for.
    static let thumbnailSettle: Duration = .milliseconds(150)

    /// Pages listed so far (the grid's end asks for the next one each time this changes).
    private(set) var pagesLoaded = 0

    @ObservationIgnored private let source: any RemoteGallerySource
    @ObservationIgnored private var listing = false
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var thumbnailsInFlight = 0
    @ObservationIgnored private var thumbnailsRequested: Set<UUID> = []
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var closed = false

    @ObservationIgnored private let downloadFolder: URL

    /// - Parameter downloadFolder: where the source writes full-size files; emptied when the Gallery closes.
    init(source: any RemoteGallerySource, pageSize: Int = 30, downloadFolder: URL = RemoteDownload.defaultFolder) {
        self.source = source
        self.downloadFolder = downloadFolder
        self.pageSize = min(max(pageSize, 1), RemoteHost.maxPageSize)
    }

    /// The items the filter shows.
    var visibleItems: [RemoteMediaItem] { items.filter(filter.includes) }

    /// More pages wait at the booth.
    var hasMore: Bool { phase == .loaded && pagesLoaded * pageSize < total }

    // MARK: - Listing

    /// The first page, if it isn't here yet (the screen appearing, or Try again).
    func start() async {
        closed = false
        guard pagesLoaded == 0, !listing else { return }
        phase = .loading
        await loadNextPage()
    }

    /// The next page, when the end of the grid comes into view. Items already listed are skipped,
    /// since new Sessions push older items down a page.
    @discardableResult
    func loadNextPage() async -> Bool {
        guard !listing, !closed, pagesLoaded == 0 || hasMore else { return false }
        listing = true
        defer { listing = false }
        guard let page = await listPage(pagesLoaded) else { return false }
        let known = Set(items.map(\.id))
        items += page.items.filter { !known.contains($0.id) }
        total = page.total
        pagesLoaded += 1
        phase = .loaded
        await finishPendingRefresh()
        return true
    }

    /// Asks for the next page while the end of the grid stays in view, trying again every couple of
    /// seconds if the booth doesn't answer. Ends when a page comes, or when the view goes (cancelled).
    func loadNextPageWhileShown() async {
        while hasMore, !Task.isCancelled {
            if await loadNextPage() { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }

    /// Lists again every page already shown, when the booth reports a new Session. Items keep
    /// their ids (and thumbnails), so the grid keeps the Operator's place; deleted items go.
    func refresh() async {
        guard !closed, phase != .loading else { return }
        guard !listing else {
            refreshAgain = true
            return
        }
        listing = true
        defer { listing = false }
        var fresh: [RemoteMediaItem] = []
        var seen = Set<UUID>()
        var newTotal = 0
        for index in 0..<max(pagesLoaded, 1) {
            guard let page = await listPage(index) else { return }
            for item in page.items where seen.insert(item.id).inserted { fresh.append(item) }
            newTotal = page.total
            if page.items.count < pageSize { break }
        }
        items = fresh
        total = newTotal
        pagesLoaded = max(pagesLoaded, 1)
        phase = .loaded
        thumbnails = thumbnails.filter { seen.contains($0.key) }
        missingThumbnails.formIntersection(seen)
        await finishPendingRefresh()
    }

    private func finishPendingRefresh() async {
        guard refreshAgain else { return }
        refreshAgain = false
        listing = false
        await refresh()
    }

    /// One page, or nil after setting why there isn't one.
    private func listPage(_ index: Int) async -> RemoteMediaPage? {
        let result = await source.request(.listMedia(page: index, pageSize: pageSize))
        guard !closed else { return nil }
        switch result {
        case .page(let page): return page
        case .locked: lock()
        case nil:
            // Scrolling on while the booth is away keeps what's shown.
            if items.isEmpty { phase = .noAnswer }
        default:
            if items.isEmpty { phase = .noAnswer }
        }
        return nil
    }

    private func lock() {
        phase = .locked
        items = []
        total = 0
        pagesLoaded = 0
        thumbnails = [:]
        missingThumbnails = []
        closeViewer()
    }

    // MARK: - Thumbnails

    /// Fetches an item's thumbnail into memory, unless it's here already. Cancelling (the cell
    /// scrolled away) gives up its place in line.
    func loadThumbnail(_ id: UUID) async {
        guard thumbnails[id] == nil, !missingThumbnails.contains(id), !thumbnailsRequested.contains(id), !closed else { return }
        thumbnailsRequested.insert(id)
        defer { thumbnailsRequested.remove(id) }
        // A cell that only flashes past in a fast scroll never asks: the booth would still build
        // its thumbnail after the phone gave up, and the next page's listing would wait behind it.
        do { try await Task.sleep(for: Self.thumbnailSettle) } catch { return }
        while thumbnailsInFlight >= Self.maxThumbnailsInFlight {
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
        }
        guard !Task.isCancelled, !closed else { return }
        thumbnailsInFlight += 1
        defer { thumbnailsInFlight -= 1 }
        let result = await source.request(.thumbnail(id: id))
        guard !closed else { return }
        switch result {
        case .thumbnail(let jpeg):
            if let image = UIImage(data: jpeg) { thumbnails[id] = image } else { missingThumbnails.insert(id) }
        case .notFound:
            missingThumbnails.insert(id)
        case .locked:
            lock()
        default:
            // No answer: the cell asks again when it next appears.
            break
        }
    }

    // MARK: - Viewer

    /// Opens a Composite or GIF full size: downloads it with progress, for the viewer and share sheet.
    /// A Guestbook Message has no full size, so nothing opens.
    func open(_ item: RemoteMediaItem) {
        guard item.canFetchFullSize, !closed else { return }
        closeViewer()
        viewer = Viewer(item: item)
        downloadTask = Task { [weak self, source] in
            do {
                let download = try await source.download(id: item.id) { received, total in
                    guard let self, self.viewer?.id == item.id else { return }
                    self.viewer?.received = received
                    self.viewer?.total = total
                }
                // The viewer closed as the last chunk came in.
                guard let self, !Task.isCancelled, self.viewer?.id == item.id else {
                    download.discard()
                    return
                }
                let image = item.kind == .composite ? await Self.screenImage(download.url) : nil
                guard !Task.isCancelled, self.viewer?.id == item.id else {
                    download.discard()
                    return
                }
                self.viewer?.download = download
                self.viewer?.image = image
                self.viewer?.received = download.size
                self.viewer?.total = download.size
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.viewer?.id == item.id else { return }
                self.viewer?.error = (error as? RemoteDownloadError)?.message ?? "The download didn't finish"
            }
        }
    }

    /// Closes the viewer (and with it the share sheet): stops a download and deletes the file.
    func closeViewer() {
        showsQRCode = false
        downloadTask?.cancel()
        downloadTask = nil
        viewer?.download?.discard()
        viewer = nil
    }

    // MARK: - Reprint and Delete everywhere

    /// Asks the booth to queue a Composite again. The booth decides; its answer is `outcome`.
    @discardableResult
    func reprint(_ item: RemoteMediaItem, copies: Int) async -> RemoteResult? {
        await send(.reprint(mediaID: item.id, copies: copies))
    }

    /// Asks the booth to delete an item everywhere, once the Operator has confirmed twice on the phone.
    /// The booth plans and checks it all again. Once it's gone the viewer closes and the Gallery lists
    /// again, so the item and its thumbnail leave the phone.
    @discardableResult
    func deleteEverywhere(_ item: RemoteMediaItem) async -> RemoteResult? {
        let result = await send(.deleteEverywhere(mediaID: item.id))
        guard !closed else { return result }
        switch result {
        case .deleted?:
            if viewer?.id == item.id { closeViewer() }
            items.removeAll { $0.id == item.id }
            total = max(total - 1, 0)
            thumbnails[item.id] = nil
            missingThumbnails.remove(item.id)
            await refresh()
        case .refused(let refusal)? where refusal.kind == .itemNotFound:
            await refresh()
        case nil:
            // It may have finished at the booth after the phone stopped waiting.
            await refresh()
        default:
            break
        }
        return result
    }

    /// Asks the booth to upload a Composite for its QR code. On success the
    /// item keeps its link here too, so the viewer's QR code page opens and the grid shows the badge.
    @discardableResult
    func uploadForQRCode(_ item: RemoteMediaItem) async -> URL? {
        let result = await send(.uploadForQRCode(mediaID: item.id))
        guard !closed, case .shareLink(let url)? = result else { return nil }
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index].shareURL = url
            items[index].canUploadForQRCode = false
        }
        if viewer?.id == item.id {
            viewer?.item.shareURL = url
            viewer?.item.canUploadForQRCode = false
            outcome = nil
            showsQRCode = true
        }
        return url
    }

    /// The viewer's QR code page is open (set once Get QR code succeeds; Back clears it).
    var showsQRCode = false

    /// Forgets the last answer (its banner was dismissed).
    func clearOutcome() { outcome = nil }

    // MARK: - Unlock

    /// An unlock is waiting for the booth.
    private(set) var isUnlocking = false

    /// Sends the Event's password for this connection's Gallery. The password is only in this call:
    /// nothing on the phone keeps it. On success (or no answer: it may have worked) the Gallery lists
    /// again; otherwise the booth's refusal (a wrong password with tries left, or the lockout) comes back.
    func unlock(password: String) async -> RemoteResult? {
        guard !isUnlocking, !closed, !password.isEmpty else { return nil }
        isUnlocking = true
        defer { isUnlocking = false }
        let result = await source.send(.unlockEvent(password: RemotePassword(password)))
        guard !closed else { return result }
        switch result {
        case .ok?, nil:
            pagesLoaded = 0
            phase = .loading
            await loadNextPage()
            // No page and no lock: say so rather than spin.
            if phase == .loading { phase = .noAnswer }
        default:
            break
        }
        return result
    }

    private func send(_ command: RemoteCommand) async -> RemoteResult? {
        guard !isSending, !closed else { return nil }
        isSending = true
        defer { isSending = false }
        let result = await source.send(command)
        guard !closed else { return result }
        outcome = Outcome(text: RemoteDashboard.outcome(of: command, result), value: RemoteDashboard.outcomeValue(result),
                          isOK: result?.isDone == true)
        return result
    }

    /// Leaving the Gallery: stops everything and drops every thumbnail and file.
    func close() {
        closed = true
        outcome = nil
        closeViewer()
        // Also anything an earlier run left when the app was killed with the viewer open.
        RemoteDownload.removeLeftovers(in: downloadFolder)
        thumbnails = [:]
        missingThumbnails = []
        items = []
        total = 0
        pagesLoaded = 0
        phase = .loading
    }

    /// A Composite decoded at about screen size, off the main actor.
    private nonisolated static func screenImage(_ url: URL) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let file = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(file, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: 2400,
                  ] as CFDictionary)
            else { return nil }
            return UIImage(cgImage: image)
        }.value
    }
}

// MARK: - Screen previews (-screen remoteGallery…)

/// What `-screen remoteGallery`, `remoteGalleryLocked` and `remoteGalleryViewer` show: the demo
/// booth's sample items with drawn thumbnails, or a locked Event. It never connects.
@MainActor
final class RemoteGalleryPreviewSource: RemoteGallerySource {
    /// Nil for a locked Protected Event.
    private let page: RemoteMediaPage?

    init(locked: Bool) {
        page = locked ? nil : RemoteDemoBooth.sampleMedia()
    }

    func request(_ query: RemoteMediaQuery) async -> RemoteMediaResult? {
        if case .eventSetup = query { return .eventSetup(RemoteDemoBooth.sampleEventSetup()) }
        if case .liveFrame(let feed) = query {
            let size = feed == .camera ? CGSize(width: 640, height: 360) : CGSize(width: 360, height: 480)
            return .liveFrame(RemoteLiveFrame(feed: feed, jpeg: PartyScene.shotJPEG(size: size, variant: 2),
                                              unavailable: nil, nextAfterMilliseconds: 1000))
        }
        guard let page else { return .locked }
        switch query {
        case .listMedia:
            return .page(page)
        case .thumbnail(let id):
            guard let index = page.items.firstIndex(where: { $0.id == id }) else { return .notFound }
            // The first Composite is a portrait strip; the rest are landscape, like the Shots.
            let size = index == 0 ? CGSize(width: 200, height: 300) : CGSize(width: 300, height: 200)
            return .thumbnail(PartyScene.shotJPEG(size: size, variant: index + 1))
        case .fetchMedia, .printPreview:
            return .notFound
        case .eventSetup, .liveFrame:
            return .notFound  // Answered above.
        }
    }

    func download(id: UUID, progress: @MainActor (_ received: Int, _ total: Int) -> Void) async throws -> RemoteDownload {
        let jpeg = PartyScene.shotJPEG(size: CGSize(width: 1200, height: 1800), variant: 1)
        let writer = try RemoteDownload.Writer(in: RemoteDownload.defaultFolder, contentType: "image/jpeg")
        do {
            try writer.append(jpeg)
        } catch {
            writer.discard()
            throw error
        }
        progress(jpeg.count, jpeg.count)
        return try writer.finish(contentType: "image/jpeg", size: jpeg.count)
    }

    /// Previews show the buttons; nothing is sent.
    func send(_ command: RemoteCommand) async -> RemoteResult? { nil }
}
