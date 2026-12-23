import Foundation
import Testing
@testable import PhotoboothPOC

// QR codes from the Gallery, after the fact. No network: a scripted uploader.

/// Answers each upload from a script (success, or a failure for the listed call numbers) and counts them.
final class ScriptedUploader: PhotoUploading, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private let failing: Set<Int>
    private let error: PhotoUploadError

    init(failing: Set<Int> = [], error: PhotoUploadError = .unreachable) {
        self.failing = failing
        self.error = error
    }

    var count: Int { lock.withLock { calls } }

    func upload(jpeg: Data) async throws(PhotoUploadError) -> PhotoUpload {
        let n = lock.withLock { calls += 1; return calls }
        if failing.contains(n) { throw error }
        return PhotoUpload(id: "id\(n)", url: URL(string: "https://photos.example.com/p/id\(n)")!,
                           imageUrl: URL(string: "https://photos.example.com/i/id\(n).jpg")!)
    }

    func checkToken() async throws(PhotoUploadError) {}
}

@Suite(.serialized)
@MainActor
struct GalleryQRUploadTests {
    private func makeStore() -> EventStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("GalleryQR-\(UUID().uuidString)")
        return EventStore(rootURL: root, defaults: UserDefaults(suiteName: "GalleryQR-\(UUID().uuidString)")!, defaultEventName: "Jess")
    }

    private func save(_ store: EventStore, variant: Int = 1) throws -> Composite {
        try store.saveComposite(jpegData: PartyScene.shotJPEG(size: CGSize(width: 300, height: 200), variant: variant),
                                layout: store.singleLayout)
    }

    private func failure(_ work: () async throws -> Void) async -> CompositeShareUpload.Failure? {
        do { try await work(); return nil } catch let error as CompositeShareUpload.Failure { return error } catch { return nil }
    }

    @Test func getQRCodeUploadsTheSavedJPEGAndKeepsTheLink() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let composite = try save(store)
        let uploader = ScriptedUploader()
        let kept = try await CompositeShareUpload(store: store, uploader: uploader, isSetUp: { true }).upload(composite)
        #expect(kept.shareURL == URL(string: "https://photos.example.com/p/id1"))
        #expect(store.composites().first { $0.id == composite.id }?.shareURL == kept.shareURL, "kept on disk")
        // Already has one: nothing goes up again.
        _ = try await CompositeShareUpload(store: store, uploader: uploader, isSetUp: { true }).upload(kept)
        #expect(uploader.count == 1)
    }

    @Test func offeredWithATokenWhetherOrNotReviewShowsQRCodes() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        #expect(!store.event.qrCodeOnReview)
        #expect(CompositeShareUpload(store: store, uploader: ScriptedUploader(), isSetUp: { true }).isOffered)
        #expect(!CompositeShareUpload(store: store, uploader: ScriptedUploader(), isSetUp: { false }).isOffered)
    }

    @Test func refusedWithoutAToken() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let composite = try save(store)
        let uploader = ScriptedUploader()
        let error = await failure { _ = try await CompositeShareUpload(store: store, uploader: uploader, isSetUp: { false }).upload(composite) }
        #expect(error == .notSetUp)
        #expect(uploader.count == 0)
    }

    @Test func aProtectedEventIsNeverOffered() {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        var event = store.event
        event.isProtected = true
        #expect(!CompositeShareUpload.offers(event: event, isSetUp: true))
    }

    @Test func aRetakenCompositeUploadsToo() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let jpeg = PartyScene.shotJPEG(size: CGSize(width: 300, height: 200), variant: 2)
        let saved = try store.saveComposite(jpegData: jpeg, layout: store.singleLayout)
        let retaken = try #require(try store.markRetaken(saved, jpeg: jpeg))
        let kept = try await CompositeShareUpload(store: store, uploader: ScriptedUploader(), isSetUp: { true }).upload(retaken)
        #expect(kept.shareURL != nil)
        #expect(kept.retaken)
    }

    @Test func aMissingFileIsNotFound() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let stray = Composite(layoutID: "single", layoutName: "Single",
                              fileURL: store.rootURL.appendingPathComponent("gone/\(UUID().uuidString).jpg"))
        let error = await failure { _ = try await CompositeShareUpload(store: store, uploader: ScriptedUploader(), isSetUp: { true }).upload(stray) }
        #expect(error == .notFound)
    }

    @Test func uploadAllSkipsLinkedPhotosAndKeepsGoingPastAFailure() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let first = try save(store, variant: 1)
        _ = try store.recordShareURL(URL(string: "https://photos.example.com/p/already")!, for: first)
        for variant in 2...4 { _ = try save(store, variant: variant) }
        let uploader = ScriptedUploader(failing: [2])
        let batch = ShareUploadBatch()
        let summary = await batch.run(store.composites(), with: CompositeShareUpload(store: store, uploader: uploader, isSetUp: { true }))
        #expect(uploader.count == 3, "the linked one is skipped")
        #expect(summary.uploaded == 2)
        #expect(summary.failed == 1)
        #expect(summary.lastFailure == .upload(.unreachable))
        #expect(store.composites().filter { $0.shareURL == nil }.count == 1)
        #expect(!batch.isRunning)
        #expect(summary.notice.hasPrefix("Uploaded 2 photos, 1 couldn't upload."))
    }

    @Test func uploadAllStopsAtOnceWithoutAToken() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        for variant in 1...3 { _ = try save(store, variant: variant) }
        let summary = await ShareUploadBatch().run(store.composites(), with: CompositeShareUpload(store: store, uploader: ScriptedUploader(), isSetUp: { false }))
        #expect(summary.failed == 1)
        #expect(summary.uploaded == 0)
    }
}
