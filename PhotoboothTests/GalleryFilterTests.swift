import Foundation
import Testing
@testable import PhotoboothPOC

/// The Gallery's Retaken filter.
@Suite(.serialized)
@MainActor
struct GalleryFilterTests {
    @Test func theDefaultListLeavesRetakenItemsOutAndTheFilterShowsOnlyThem() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("GalleryFilter-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root, defaults: UserDefaults(suiteName: "GalleryFilter-\(UUID().uuidString)")!,
                               defaultEventName: "Jess")
        let jpeg = PartyScene.shotJPEG(size: CGSize(width: 300, height: 200), variant: 2)
        let first = try store.saveComposite(jpegData: jpeg, layout: store.singleLayout)
        let saved = try store.saveComposite(jpegData: jpeg, layout: store.singleLayout)
        let retaken = try #require(try store.markRetaken(saved, jpeg: jpeg))
        let last = try store.saveComposite(jpegData: jpeg, layout: store.singleLayout)
        let all = store.composites(includingRetaken: true)

        // Newest first, as the Gallery shows them.
        #expect(GalleryFilter.photos.composites(from: all).map(\.id) == [last.id, first.id])
        #expect(GalleryFilter.retaken.composites(from: all).map(\.id) == [retaken.id])
        #expect(GalleryFilter.retaken.title(retakenCount: 1) == "Retaken (1)")
        #expect(GalleryFilter.photos.title(retakenCount: 1) == "Photos")
        // Nothing retaken: Retaken is empty and Photos is everything.
        let none = store.composites()
        #expect(GalleryFilter.retaken.composites(from: none).isEmpty)
        #expect(GalleryFilter.photos.composites(from: none).count == 2)
    }
}
