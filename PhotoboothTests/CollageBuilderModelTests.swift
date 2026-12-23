import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// The collage builder screen's model: which Shot
/// fills each photo, the preview, and saving.
@Suite(.serialized)
@MainActor
struct CollageBuilderModelTests {
    /// A builder over `h` with two Sessions' Original Shots: the newer has 2, the older 3.
    static func harness() async throws -> (FlowHarness, CollageBuilderModel, older: Composite, newer: Composite) {
        let h = FlowHarness()
        h.store.event.saveToPhotos = false
        let older = try await OriginalShotCatalogTests.session(h.store, shots: 3)
        let newer = try await OriginalShotCatalogTests.session(h.store, shots: 2)
        let model = CollageBuilderModel(store: h.store, builder: CollageBuilderTests.builder(h))
        await model.load()
        return (h, model, older, newer)
    }

    @Test func itOpensOnTheEventsCollageLayoutWithTheSessionsNewestFirst() async throws {
        let (h, model, older, newer) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        #expect(model.layout.id == h.store.collageLayout.id)
        #expect(model.phase == .ready)
        #expect(model.groups.map(\.id) == [newer.id, older.id])
        #expect(model.copies == h.store.event.copiesPerSession)
        #expect(!model.isComplete)
    }

    @Test func aShotFillsOnePhotoUnlessTheLayoutRepeatsItsShotIndex() async throws {
        let (h, model, _, _) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        model.choose(BuiltInLayouts.stripOfThree)
        let shot = model.groups[1].shots[0]
        await model.pick(shot, for: 0)
        #expect(model.picks[0] == shot)
        #expect(!model.canPick(shot, for: 1))
        await model.pick(shot, for: 1)
        #expect(model.picks[1] == nil)
        #expect(model.index(using: shot, otherThan: 1) == 0)
        // Choosing it again for the same photo is fine.
        #expect(model.canPick(shot, for: 0))

        // Photo strip pair shows each of its three Shot indices twice: one pick fills both slots.
        model.choose(BuiltInLayouts.stripPair)
        #expect(model.shotIndices == 0..<3)
        #expect(model.slotCount(for: 0) == 2)
        #expect(model.picks[0] == shot)
    }

    @Test func changingLayoutKeepsThePicksItStillHas() async throws {
        let (h, model, _, _) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        model.choose(BuiltInLayouts.classicFourUp)
        for index in 0..<4 { await model.pick(model.groups[index % 2].shots[index / 2], for: index) }
        #expect(model.isComplete)
        model.choose(BuiltInLayouts.twoUp)
        #expect(model.shotIndices == 0..<2)
        #expect(model.picks.keys.sorted() == [0, 1])
        #expect(model.isComplete)
    }

    @Test func thePreviewDrawsBeforeEveryPhotoIsChosen() async throws {
        let (h, model, _, _) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        model.choose(BuiltInLayouts.stripOfThree)
        let empty = model.previewKey
        await model.renderPreview()
        let first = try #require(model.preview)
        let expected = BuiltInLayouts.stripOfThree.canvasSize.width * model.previewScale
        #expect(abs(first.size.width * first.scale - expected) <= 2)
        await model.pick(model.groups[0].shots[0], for: 1)
        #expect(model.previewKey != empty)
        await model.renderPreview()
        #expect(model.preview !== first)
        #expect(model.error == nil)
    }

    // MARK: - Sharp preview

    @Test func theScaleFollowsThePaneAtTheScreensScale() {
        let canvas = CGSize(width: 1800, height: 1200)
        // 600×400 pt at 2× is 1200×800 px of a 1800×1200 print.
        let scale = CollageBuilderModel.previewScale(pane: CGSize(width: 600, height: 400), displayScale: 2, canvas: canvas)
        #expect(abs(scale - 1200.0 / 1800.0) < 0.0001)
        // The tighter side fits, as scaledToFit does.
        let tall = CollageBuilderModel.previewScale(pane: CGSize(width: 900, height: 200), displayScale: 2, canvas: canvas)
        #expect(abs(tall - 400.0 / 1200.0) < 0.0001)
        // Never below today's 0.25, never above the print.
        #expect(CollageBuilderModel.previewScale(pane: CGSize(width: 40, height: 30), displayScale: 2, canvas: canvas) == 0.25)
        #expect(CollageBuilderModel.previewScale(pane: .zero, displayScale: 3, canvas: canvas) == 0.25)
        #expect(CollageBuilderModel.previewScale(pane: CGSize(width: 3000, height: 2000), displayScale: 3, canvas: canvas) == 1)
    }

    @Test func thePreviewIsDrawnAtThePanesSizeAndAgainWhenItChanges() async throws {
        let (h, model, _, _) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let canvas = model.layout.canvasSize
        let before = model.previewKey
        model.setPreviewPane(CGSize(width: 600, height: 400), displayScale: 2)
        #expect(model.previewKey != before, "a new pane size draws the preview again")
        #expect(abs(model.previewScale - 1200.0 / 1800.0) < 0.05 + 0.0001)
        await model.renderPreview()
        let sharp = try #require(model.preview)
        #expect(abs(sharp.size.width * sharp.scale - canvas.width * model.previewScale) <= 2)
        #expect(sharp.size.width * sharp.scale > canvas.width * CollageBuilderModel.minimumPreviewScale + 100)

        // A pixel of jitter doesn't, a different pane does.
        let key = model.previewKey
        model.setPreviewPane(CGSize(width: 600.4, height: 399.6), displayScale: 2)
        #expect(model.previewKey == key)
        model.setPreviewPane(CGSize(width: 300, height: 200), displayScale: 2)
        #expect(model.previewKey != key)
    }

    // MARK: - Full size (03)

    @Test func theFullSizeRenderIsTheLayoutsWholeCanvas() async throws {
        let (h, model, _, _) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        for layout in [h.store.collageLayout, BuiltInLayouts.stripOfThree] {
            model.choose(layout)
            await model.pick(model.groups[0].shots[0], for: 0)
            let image = try #require(await model.renderFullSize())
            #expect(image.size.width * image.scale == layout.canvasSize.width)
            #expect(image.size.height * image.scale == layout.canvasSize.height)
        }
        #expect(model.error == nil)
    }

    // MARK: - Picking several (02)

    @Test func tappingShotsFillsThePhotosInTapOrder() async throws {
        let (h, model, _, _) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        model.choose(BuiltInLayouts.stripOfThree)
        let shots = [model.groups[1].shots[2], model.groups[0].shots[0], model.groups[1].shots[0]]
        for (order, shot) in shots.enumerated() { #expect(await model.tap(shot) == .picked(order)) }
        #expect(model.picks[0] == shots[0])
        #expect(model.picks[1] == shots[1])
        #expect(model.picks[2] == shots[2])
        #expect(model.isComplete)
    }

    @Test func takingTheFirstShotOutMovesTheOthersUp() async throws {
        let (h, model, _, _) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        model.choose(BuiltInLayouts.stripOfThree)
        let shots = [model.groups[1].shots[2], model.groups[0].shots[0], model.groups[1].shots[0]]
        for shot in shots { _ = await model.tap(shot) }
        #expect(await model.tap(shots[0]) == .removed(0))
        #expect(model.picks[0] == shots[1])
        #expect(model.picks[1] == shots[2])
        #expect(model.picks[2] == nil)
        // The next tap goes to the end of the order.
        #expect(await model.tap(shots[0]) == .picked(2))
        #expect(model.picks[2] == shots[0])
    }

    @Test func aShotBeyondTheLayoutsPhotosIsRefused() async throws {
        let (h, model, _, _) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        model.choose(BuiltInLayouts.stripOfThree)
        for shot in model.groups[1].shots { _ = await model.tap(shot) }
        let fourth = model.groups[0].shots[0]
        #expect(await model.tap(fourth) == .full)
        #expect(model.picks.count == 3)
        #expect(!model.picks.values.contains(fourth))
    }

    @Test func aTapFillsTheFirstGapAPerPhotoPickLeft() async throws {
        let (h, model, _, _) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        model.choose(BuiltInLayouts.stripOfThree)
        let shots = model.groups[1].shots
        await model.pick(shots[0], for: 1)
        #expect(await model.tap(shots[1]) == .picked(0))
        #expect(await model.tap(shots[2]) == .picked(2))
        // Taking out photo 1 closes the gap behind it.
        model.deselect(0)
        #expect(model.picks[0] == shots[0])
        #expect(model.picks[1] == shots[2])
        #expect(model.picks[2] == nil)
    }

    @Test func changingLayoutAfterPickingSeveralKeepsThePicksUpToItsShotCount() async throws {
        let (h, model, _, _) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        model.choose(BuiltInLayouts.classicFourUp)
        let shots = Array(model.groups[1].shots) + Array(model.groups[0].shots.prefix(1))
        for shot in shots { _ = await model.tap(shot) }
        #expect(model.picks.count == 4)
        model.choose(BuiltInLayouts.stripOfThree)
        #expect(model.picks.keys.sorted() == [0, 1, 2])
        #expect(model.picks[2] == shots[2])
        model.choose(BuiltInLayouts.twoUp)
        #expect(model.picks.keys.sorted() == [0, 1])
        #expect(model.picks[0] == shots[0])
    }

    @Test func clearAllEmptiesEveryPhoto() async throws {
        let (h, model, _, _) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        model.choose(BuiltInLayouts.twoUp)
        for shot in model.groups[1].shots.prefix(2) { _ = await model.tap(shot) }
        #expect(model.isComplete)
        model.clearAll()
        #expect(model.picks.isEmpty)
    }

    // MARK: - Swapping (05)

    @Test func swappingTwoFilledPhotosExchangesTheirShots() async throws {
        let (h, model, _, _) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        model.choose(BuiltInLayouts.stripOfThree)
        let shots = Array(model.groups[1].shots)
        for shot in shots { _ = await model.tap(shot) }
        let key = model.previewKey
        #expect(model.swap(0, 2))
        #expect(model.picks[0] == shots[2])
        #expect(model.picks[1] == shots[1])
        #expect(model.picks[2] == shots[0])
        #expect(model.previewKey != key, "the preview is drawn again")
        // Swapping a photo with itself does nothing.
        #expect(!model.swap(1, 1))
        #expect(model.picks[1] == shots[1])
    }

    @Test func swappingWithAnEmptyPhotoMovesTheShotThere() async throws {
        let (h, model, _, _) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        model.choose(BuiltInLayouts.stripOfThree)
        let shot = model.groups[0].shots[0]
        await model.pick(shot, for: 0)
        #expect(model.swap(0, 2))
        #expect(model.picks[0] == nil)
        #expect(model.picks[2] == shot)
        // Two empty photos, or one that isn't in the Layout, change nothing.
        #expect(!model.swap(0, 1))
        #expect(!model.swap(2, 3))
        #expect(model.picks.count == 1)
    }

    @Test func aPointOnTheCanvasFindsTheSlotUnderIt() {
        // Hero and two: the big photo on the left, two small ones stacked on the right.
        let layout = BuiltInLayouts.heroAndTwo
        #expect(CollageBuilderModel.shotIndex(atUnit: CGPoint(x: 0.3, y: 0.3), in: layout) == 0)
        #expect(CollageBuilderModel.shotIndex(atUnit: CGPoint(x: 0.8, y: 0.2), in: layout) == 1)
        #expect(CollageBuilderModel.shotIndex(atUnit: CGPoint(x: 0.8, y: 0.5), in: layout) == 2)
        #expect(CollageBuilderModel.shotIndex(atUnit: CGPoint(x: 0.5, y: 0.95), in: layout) == nil, "the caption isn't a photo")
    }

    @Test func theOverlayNoteFollowsTheLayoutsOrientation() async throws {
        let (h, _, _, _) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        try h.store.setOverlay(pngData: CollageBuilderTests.overlayPNG(canvas: h.store.collageLayout.canvasSize))
        let model = CollageBuilderModel(store: h.store, builder: CollageBuilderTests.builder(h))
        #expect(!h.store.collageLayout.isPortrait)
        #expect(!model.overlayLeftOff)
        model.choose(BuiltInLayouts.stripOfThree)
        #expect(model.overlayLeftOff)
        model.choose(BuiltInLayouts.classicFourUp)
        #expect(!model.overlayLeftOff)
    }

    @Test func savingMakesANewGalleryItemFromBothSessions() async throws {
        let (h, model, older, newer) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        model.choose(BuiltInLayouts.stripOfThree)
        #expect(await model.save(print: false) == nil, "nothing saves until every photo is chosen")
        await model.pick(model.groups[1].shots[2], for: 0)
        await model.pick(model.groups[0].shots[0], for: 1)
        await model.pick(model.groups[1].shots[0], for: 2)
        let before = h.store.composites().count

        let outcome = try #require(await model.save(print: false))
        let composite = try #require(outcome.composite)
        #expect(h.store.composites().count == before + 1)
        #expect(h.store.composites().contains { $0.id == composite.id })
        #expect(composite.sourceCompositeIDs == [older.id, newer.id])
        #expect(composite.layoutID == BuiltInLayouts.stripOfThree.id)
        #expect(outcome.print == nil)
        #expect(h.queue.items.isEmpty)
        #expect(outcome.notice == "Saved the collage to the Gallery.")
        // The sources are untouched.
        #expect(h.store.originals(for: older).count == 3)
        #expect(h.store.originals(for: newer).count == 2)
    }

    @Test func saveAndPrintQueuesTheChosenCopies() async throws {
        let (h, model, _, _) = try await Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        model.choose(BuiltInLayouts.twoUp)
        await model.pick(model.groups[0].shots[1], for: 0)
        await model.pick(model.groups[1].shots[1], for: 1)
        model.copies = 3

        let outcome = try #require(await model.save(print: true))
        let composite = try #require(outcome.composite)
        #expect(h.queue.items.count == 1)
        #expect(h.queue.items.first?.copies == 3)
        #expect(h.queue.items.first?.composite.id == composite.id)
        #expect(outcome.notice == "Saved the collage to the Gallery and sent 3 copies to the Print Queue.")
    }

    @Test func anEventWithNoOriginalShotsSaysWhy() async throws {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let model = CollageBuilderModel(store: h.store, builder: CollageBuilderTests.builder(h))
        h.store.event.keepOriginals = false
        await model.load()
        #expect(model.phase == .empty(.keepOriginalsOff))
        h.store.event.keepOriginals = true
        await model.load()
        #expect(model.phase == .empty(.noneYet))
        #expect(model.groups.isEmpty)
    }
}
