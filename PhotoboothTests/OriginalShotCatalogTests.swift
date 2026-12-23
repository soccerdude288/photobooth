import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// The catalog of an Event's Original Shots for the collage builder.
/// Serialized: Protected Events share
/// `SealedMediaCache.shared`.
@Suite(.serialized)
@MainActor
struct OriginalShotCatalogTests {
    static func makeStore() -> EventStore {
        EventStore(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("Catalog-\(UUID())"),
                   defaults: UserDefaults(suiteName: "Catalog-\(UUID())")!)
    }

    /// A Composite in the current Event with `count` Original Shots saved the way a Session saves them.
    static func session(_ store: EventStore, shots count: Int) async throws -> Composite {
        let composite = try store.saveComposite(jpegData: OriginalShotsTests.jpeg(width: 600, height: 400), layout: BuiltInLayouts.polaroid)
        let shots = try (0..<count).map { _ in Shot(imageData: try OriginalShotsTests.jpeg(width: 900, height: 600), takenAt: Date()) }
        #expect(await store.saveOriginals(shots, for: composite).count == count)
        return composite
    }

    /// Writes one Original Shot straight into `compositeID`'s folder, as nothing in the app would.
    static func plant(_ store: EventStore, compositeID: UUID) throws {
        let id = UUID()
        let url = store.eventDirectory.appendingPathComponent(OriginalShot.folder(for: compositeID))
            .appendingPathComponent("\(id.uuidString).jpg")
        let original = OriginalShot(id: id, compositeID: compositeID, position: 1, takenAt: Date(), cardFilename: nil,
                                    size: .large, fileURL: url)
        try EventStore.writeOriginal(original, data: OriginalShotsTests.jpeg(width: 300, height: 200), sealingKey: nil)
    }

    @Test func groupsAreNewestFirstWithShotsInPositionOrder() async throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let older = try await Self.session(store, shots: 3)
        let newer = try await Self.session(store, shots: 2)

        let groups = await store.originalShotGroups().groups
        #expect(groups.map(\.composite.id) == [newer.id, older.id])
        #expect(groups.map(\.date) == [newer.createdAt, older.createdAt])
        #expect(groups[0].shots.map(\.position) == [1, 2])
        #expect(groups[1].shots.map(\.position) == [1, 2, 3])
        #expect(groups[0].shots == store.originals(for: newer))
        #expect(groups[1].shots == store.originals(for: older))
        #expect(groups.allSatisfy { group in group.shots.allSatisfy { $0.compositeID == group.id } })
    }

    @Test func aDeletedCompositesLeftoverFolderIsSkipped() async throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let kept = try await Self.session(store, shots: 3)
        let deleted = try await Self.session(store, shots: 3)
        store.deleteComposite(deleted)
        // A folder for a Composite that never existed here at all.
        let stray = UUID()
        try Self.plant(store, compositeID: stray)
        #expect(Set(store.originalsCompositeIDs(forEvent: store.event.id)) == [kept.id, deleted.id, stray])

        let groups = await store.originalShotGroups().groups
        #expect(groups.map(\.composite.id) == [kept.id])
    }

    @Test func testSessionCompositesNeverAppear() async throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let guest = try await Self.session(store, shots: 1)
        let test = try store.saveComposite(jpegData: OriginalShotsTests.jpeg(width: 600, height: 400),
                                           layout: BuiltInLayouts.polaroid, isTest: true)
        // A Session never keeps a Test Session's; plant one so the catalog itself has to leave it out.
        try Self.plant(store, compositeID: test.id)
        #expect(store.originalsCompositeIDs(forEvent: store.event.id).contains(test.id))

        let groups = await store.originalShotGroups().groups
        #expect(groups.map(\.composite.id) == [guest.id])
        #expect(groups.allSatisfy { !$0.composite.isTest })
    }

    @Test func anEventWithNothingKeptSaysWhy() async throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        #expect(await store.originalShotGroups() == .empty(.noneYet))
        // A Session that kept nothing doesn't count.
        _ = try store.saveComposite(jpegData: OriginalShotsTests.jpeg(width: 600, height: 400), layout: BuiltInLayouts.polaroid)
        #expect(await store.originalShotGroups() == .empty(.noneYet))
        store.event.keepOriginals = false
        #expect(await store.originalShotGroups() == .empty(.keepOriginalsOff))
    }

    @Test func shotsKeptBeforeTheSettingWasTurnedOffStillAppear() async throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let earlier = try await Self.session(store, shots: 2)
        store.event.keepOriginals = false
        #expect(await store.originalShotGroups().groups.map(\.id) == [earlier.id])
    }

    // MARK: - Thumbnails and bytes

    @Test func aFullShotsThumbnailIsNoLargerThanMaxPixelAndUpright() async throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        store.event.originalsSize = .full
        let composite = try store.saveComposite(jpegData: OriginalShotsTests.jpeg(width: 600, height: 400), layout: BuiltInLayouts.polaroid)
        // A7 III size, held sideways: landscape pixels with a "rotate 90°" tag.
        let camera = try OriginalShotsTests.jpeg(width: 6000, height: 4000, orientation: 6)
        #expect(await store.saveOriginals([Shot(imageData: camera, takenAt: Date(), cardFilename: "DSC00001.JPG")], for: composite).count == 1)
        let shot = try #require(await store.originalShotGroups().groups.first?.shots.first)
        #expect(shot.size == .full)

        let thumbnail = try #require(await store.originalShotThumbnail(shot, maxPixel: 400))
        let image = try #require(thumbnail.cgImage)
        #expect(max(image.width, image.height) <= 400)
        #expect(max(image.width, image.height) >= 300)
        #expect(image.height > image.width)
        // Cached: the same image comes back without decoding again.
        #expect(await store.originalShotThumbnail(shot, maxPixel: 400) === thumbnail)
        #expect(store.originalShotThumbnails.count == 1)

        #expect(try await store.originalShotData(shot) == camera)
    }

    @Test func theThumbnailCacheKeepsOnlyTheLastHandful() {
        let cache = OriginalShotThumbnailCache()
        let image = UIImage()
        let ids = (0..<(OriginalShotThumbnailCache.limit + 5)).map { _ in UUID() }
        for id in ids { cache.insert(image, for: id, maxPixel: 400) }
        #expect(cache.count == OriginalShotThumbnailCache.limit)
        #expect(cache.image(for: ids[0], maxPixel: 400) == nil)
        #expect(cache.image(for: ids.last!, maxPixel: 400) != nil)
    }

    @Test func aDeletedShotsBytesAreMissing() async throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let composite = try await Self.session(store, shots: 1)
        let shot = try #require(store.originals(for: composite).first)
        try store.deleteOriginals(forComposite: composite.id)
        await #expect(throws: OriginalShotReadError.self) { try await store.originalShotData(shot) }
        #expect(await store.originalShotThumbnail(shot) == nil)
    }

    // MARK: - Protected Events

    @Test func aProtectedEventsCatalogNeedsItUnlockedAndLeavesNothingPlain() async throws {
        let (h, _) = try await ProtectedEventTests.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        // The whole app container; only files this test makes count, since other suites share it.
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let before = Set(ProtectedEventTests.files(in: home).map(\.path))
        let first = try #require(await OriginalShotsTests.runPhoto(h))
        let second = try #require(await OriginalShotsTests.runPhoto(h))

        #expect(await h.store.originalShotGroups() == .locked)

        try await h.store.unlock(password: ProtectedEventTests.password)
        let catalog = await h.store.originalShotGroups()
        let groups = catalog.groups
        #expect(groups.map(\.composite.id) == [second.id, first.id])
        #expect(groups.allSatisfy { $0.shots.map(\.position) == [1, 2, 3] })
        // The same groups `originals(for:)` gives one Composite at a time.
        #expect(groups.map(\.shots) == [h.store.originals(for: second), h.store.originals(for: first)])
        #expect(await h.store.originalShotGroups() == catalog)

        let shot = try #require(groups.first?.shots.first)
        #expect(await h.store.originalShotThumbnail(shot) != nil)
        let data = try await h.store.originalShotData(shot)
        #expect(UIImage(data: data) != nil)
        // An emptied cache (a lock and unlock since) is read from the sealed file, in memory.
        try FileManager.default.removeItem(at: shot.fileURL)
        #expect(try await h.store.originalShotData(shot) == data)
        #expect(!FileManager.default.fileExists(atPath: shot.fileURL.path))

        h.store.lock()
        #expect(await h.store.originalShotGroups() == .locked)
        #expect(await h.store.originalShotThumbnail(shot) == nil)
        await #expect(throws: OriginalShotReadError.self) { try await h.store.originalShotData(shot) }
        #expect(h.store.originalShotThumbnails.count == 0)
        #expect(!FileManager.default.fileExists(atPath: h.store.unlockedRootURL.path))

        let new = Set(ProtectedEventTests.files(in: home).map(\.path)).subtracting(before)
        let leaks = ProtectedEventTests.plainMedia(in: [h.store.rootURL], allowing: { _ in false })
            + ProtectedEventTests.plainMedia(in: [home], allowing: { url in !new.contains(url.path) || url.path.hasPrefix(h.store.rootURL.path) })
        #expect(leaks.isEmpty, "Plain media left behind: \(leaks)")
    }
}
