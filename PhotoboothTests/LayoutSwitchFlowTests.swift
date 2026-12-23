import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// A guest switching Review's Layout: fake devices on a manual clock.
@Suite(.serialized)
@MainActor
struct LayoutSwitchFlowTests {
    /// Runs a Collage to Review.
    private func toReview(_ h: FlowHarness, isTest: Bool = false) async {
        if isTest { h.flow.startPhoto(isTest: true) } else { h.flow.start(.collage) }
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
    }

    /// The first Layout on offer besides the Event's own.
    private func alternative(_ h: FlowHarness) throws -> Layout {
        let choices = h.flow.layoutChoices
        #expect(choices.first?.id == h.flow.eventLayout.id)
        return try #require(choices.dropFirst().first)
    }

    private func awaitIndex(_ h: FlowHarness) async {
        await h.flow.photosIndexWork?.value
    }

    private func digests(_ h: FlowHarness) -> [String] {
        h.flow.shots.map { PhotoLibraryIndex.digest($0.imageData) }
    }

    /// The real render, for a `renderOverride` that changes only some of them.
    private static func realRender(_ recipe: CompositeRecipe, _ datas: [Data]) -> (image: UIImage, jpeg: Data) {
        recipe.renderJPEG(shots: datas.compactMap { UIImage(data: $0) })
    }

    // MARK: Replacing the Composite

    @Test func aSwitchReplacesTheSavedCompositeAndKeepsTheShots() async throws {
        let h = FlowHarness { $0.guestLayoutSwitch = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        let eventLayoutID = h.store.event.layoutID
        let old = try #require(h.flow.currentComposite)
        let oldImage = h.flow.compositeImage
        try h.store.addShareRecord(ShareRecord(email: "a@b.co", fileName: old.fileURL.lastPathComponent,
                                               kind: .photo, eventID: h.store.event.id))
        await awaitIndex(h)
        #expect(h.photosIndex.shotDigests(forComposite: old.id) == digests(h))
        let shotsBefore = h.flow.shots.map(\.imageData)
        let taken = h.camera.shotsTaken
        let alt = try alternative(h)

        h.flow.switchLayout(to: alt)
        await h.clock.settle()

        let new = try #require(h.flow.currentComposite)
        #expect(h.flow.screen == .review)
        #expect(new.id != old.id)
        #expect(new.layoutID == alt.id)
        #expect(h.flow.chosenLayout?.id == alt.id)
        #expect(h.flow.currentLayout.id == alt.id)
        #expect(h.flow.compositeImage !== oldImage)
        // The old version and its "Email me" requests are gone; the new one is saved.
        #expect(!FileManager.default.fileExists(atPath: old.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: new.fileURL.path))
        #expect(h.store.composites().map(\.id) == [new.id])
        #expect(h.store.shareRecords(forEvent: h.store.event.id).isEmpty)
        // The Photos-index link moves to the new one.
        await awaitIndex(h)
        #expect(h.photosIndex.shotDigests(forComposite: old.id).isEmpty)
        #expect(h.photosIndex.shotDigests(forComposite: new.id) == digests(h))
        // Same Shots, none taken again, and the Event keeps its own Layout.
        #expect(h.flow.shots.map(\.imageData) == shotsBefore)
        #expect(h.camera.shotsTaken == taken)
        #expect(h.store.event.layoutID == eventLayoutID)
        #expect(h.queue.items.isEmpty, "nothing prints before Review ends")

        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.map(\.composite.id) == [new.id])
        #expect(h.queue.items.first?.composite.layoutID == alt.id)
        #expect(h.store.eventLog.entries().contains { $0.kind == .layoutSwitch && $0.detail == alt.id })
    }

    @Test func aRetakeKeepsTheChosenLayoutAndTheNextSessionStartsFromTheEvents() async throws {
        let h = FlowHarness { $0.guestLayoutSwitch = true; $0.firstShotCountdown = 1; $0.betweenShotsCountdown = 1 }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        let eventLayout = h.flow.eventLayout
        let alt = try alternative(h)
        h.flow.switchLayout(to: alt)
        await h.clock.settle()
        #expect(h.flow.canRetake)
        h.flow.retake()
        await h.clock.settle()
        #expect(h.store.composites().isEmpty, "the switched version is set aside as a Retaken Composite")
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        #expect(h.flow.currentComposite?.layoutID == alt.id)
        #expect(h.flow.currentLayout.id == alt.id)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.first?.composite.layoutID == alt.id)
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(30)))

        h.flow.start(.collage)
        #expect(h.flow.chosenLayout == nil)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        #expect(h.flow.currentComposite?.layoutID == eventLayout.id)
        #expect(h.store.event.layoutID == eventLayout.id)
    }

    @Test func doneDuringARenderTakesTheNewComposite() async throws {
        let h = FlowHarness { $0.guestLayoutSwitch = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        let old = try #require(h.flow.currentComposite)
        let alt = try alternative(h)
        let clock = h.clock
        h.flow.renderOverride = { recipe, datas in
            if recipe.layout.id == alt.id { try? await clock.sleep(for: .seconds(2)) }
            return Self.realRender(recipe, datas)
        }
        h.flow.switchLayout(to: alt)
        await h.clock.advance(by: .milliseconds(500))
        #expect(h.flow.isSwitchingLayout)
        #expect(h.flow.currentComposite?.id == old.id, "still rendering")
        #expect(!h.flow.canRetake)
        h.flow.beginGuestHold()
        #expect(!h.flow.isGuestHolding, "no sharing a Composite about to be replaced")
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .thankYou }, limit: .seconds(5)))
        #expect(!h.flow.isSwitchingLayout)
        #expect(h.queue.items.count == 1)
        #expect(h.queue.items.first?.composite.layoutID == alt.id)
        #expect(!FileManager.default.fileExists(atPath: old.fileURL.path))
    }

    // MARK: Review's wait

    @Test func aSwitchRestartsReviewsWait() async throws {
        let h = FlowHarness { $0.guestLayoutSwitch = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        let alt = try alternative(h)
        await h.clock.advance(by: h.flow.reviewDuration - .seconds(2))
        h.flow.switchLayout(to: alt)
        await h.clock.settle()
        #expect(h.flow.reviewTouches == 1)
        #expect(h.flow.reviewWait == h.flow.timings.reviewTouchWait)
        await h.clock.advance(by: .seconds(9))
        #expect(h.flow.screen == .review)
        await h.clock.advance(by: .seconds(1))
        #expect(h.flow.screen == .thankYou)
    }

    @Test func switchingNeverKeepsReviewUpPastTheHoldCap() async throws {
        let h = FlowHarness { $0.guestLayoutSwitch = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        let choices = h.flow.layoutChoices
        #expect(choices.count >= 2)
        let start = h.clock.elapsed
        var switches = 0
        while h.flow.screen == .review, h.clock.elapsed - start < .seconds(200) {
            await h.clock.advance(by: .seconds(5))
            // Back and forth between the Event's Layout and the first alternative.
            h.flow.switchLayout(to: choices[(switches + 1) % 2])
            switches += 1
            await h.clock.settle()
        }
        #expect(h.flow.screen == .thankYou)
        #expect(h.clock.elapsed - start <= .seconds(65))
        #expect(h.clock.elapsed - start >= h.flow.timings.reviewHoldCap)
        #expect(h.queue.items.count == 1)
        #expect(h.store.composites().count == 1)
    }

    // MARK: Refusals

    @Test func refusedWhenTheEventDoesNotOfferIt() async throws {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        #expect(h.flow.layoutChoices.isEmpty)
        let old = h.flow.currentComposite
        h.flow.switchLayout(to: BuiltInLayouts.oliveTriptych)
        await h.clock.settle()
        #expect(h.flow.currentComposite?.id == old?.id)
        #expect(h.flow.chosenLayout == nil)
        #expect(h.flow.reviewTouches == 0)
        #expect(!h.flow.isSwitchingLayout)
    }

    @Test func refusedForALayoutNotOnOffer() async throws {
        let excluded = BuiltInLayouts.oliveTriptych
        let h = FlowHarness { $0.guestLayoutSwitch = true; $0.guestLayoutExcludedIDs = [excluded.id] }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        #expect(!h.flow.layoutChoices.contains { $0.id == excluded.id })
        let old = h.flow.currentComposite
        // Unticked by the Operator, the other way up, and a different Shot count.
        for layout in [excluded, BuiltInLayouts.stripOfThree, BuiltInLayouts.twoUp] {
            h.flow.switchLayout(to: layout)
            await h.clock.settle()
        }
        #expect(h.flow.currentComposite?.id == old?.id)
        #expect(h.flow.chosenLayout == nil)
        #expect(h.flow.reviewTouches == 0)
        #expect(h.store.composites().map(\.id) == [old?.id].compactMap { $0 })
    }

    @Test func refusedDuringAGuestHold() async throws {
        let h = FlowHarness { $0.guestLayoutSwitch = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        let alt = try alternative(h)
        let old = h.flow.currentComposite
        h.flow.beginGuestHold()
        h.flow.switchLayout(to: alt)
        await h.clock.settle()
        #expect(h.flow.isGuestHolding)
        #expect(!h.flow.isSwitchingLayout)
        #expect(h.flow.currentComposite?.id == old?.id)
        #expect(h.flow.chosenLayout == nil)
    }

    // MARK: Failures

    @Test func aFailedRenderKeepsTheOldComposite() async throws {
        let h = FlowHarness { $0.guestLayoutSwitch = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        let old = try #require(h.flow.currentComposite)
        let oldImage = h.flow.compositeImage
        let alt = try alternative(h)
        h.flow.renderOverride = { recipe, datas in
            recipe.layout.id == alt.id ? (image: UIImage(), jpeg: Data()) : Self.realRender(recipe, datas)
        }
        h.flow.switchLayout(to: alt)
        await h.clock.settle()
        #expect(h.flow.screen == .review)
        #expect(!h.flow.isSwitchingLayout)
        #expect(h.flow.currentComposite?.id == old.id)
        #expect(h.flow.compositeImage === oldImage)
        #expect(h.flow.chosenLayout == nil)
        #expect(FileManager.default.fileExists(atPath: old.fileURL.path))
        #expect(h.store.composites().map(\.id) == [old.id])
        await awaitIndex(h)
        #expect(h.photosIndex.shotDigests(forComposite: old.id) == digests(h))
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.map(\.composite.id) == [old.id])
    }

    @Test func aFailedSaveKeepsTheOldCompositeAndRescuesTheNewOne() async throws {
        let h = FlowHarness { $0.guestLayoutSwitch = true }
        let composites = h.store.compositesDirectory
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: composites.path)
            try? FileManager.default.removeItem(at: h.store.rootURL)
        }
        await toReview(h)
        let old = try #require(h.flow.currentComposite)
        let alt = try alternative(h)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: composites.path)
        h.flow.switchLayout(to: alt)
        await h.clock.settle()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: composites.path)
        #expect(h.flow.currentComposite?.id == old.id)
        #expect(h.flow.chosenLayout == nil)
        #expect(FileManager.default.fileExists(atPath: old.fileURL.path))
        let error = try #require(h.store.lastError)
        #expect(error.contains("switched Composite"))
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.map(\.composite.id) == [old.id])
    }

    // MARK: Test Sessions and Protected Events

    @Test func aTestSessionCanSwitchButNothingReachesPhotosOrTheLog() async throws {
        let h = FlowHarness { $0.guestLayoutSwitch = true; $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h, isTest: true)
        let alt = try alternative(h)
        h.flow.switchLayout(to: alt)
        await h.clock.settle()
        let new = try #require(h.flow.currentComposite)
        #expect(new.isTest)
        #expect(new.layoutID == alt.id)
        #expect(h.store.composites(includingTests: true).map(\.id) == [new.id])
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(30)))
        await h.clock.settle()
        #expect(h.saved.all.isEmpty)
        #expect(h.store.eventLog.entries().isEmpty)
    }

    @Test func aProtectedEventsSwitchLeavesNoPlaintextAndNoIndexEntry() async throws {
        let (h, _) = try await ProtectedEventTests.protectedHarness { $0.guestLayoutSwitch = true; $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        let old = try #require(h.flow.currentComposite)
        let alt = try alternative(h)
        h.flow.switchLayout(to: alt)
        await h.clock.settle()
        let new = try #require(h.flow.currentComposite)
        #expect(new.id != old.id)
        #expect(new.layoutID == alt.id)
        // During Review only the new version is in plaintext (the Session scratch) or sealed.
        let scratch = ProtectedEventTests.files(in: h.store.sessionScratchURL).map(\.lastPathComponent)
        #expect(scratch == [new.fileURL.lastPathComponent])
        let sealed = ProtectedEventTests.files(in: h.store.compositesDirectory).map(\.lastPathComponent)
        #expect(sealed == ["\(new.id.uuidString).sealed"])
        #expect(SealedMediaCache.shared.data(for: h.store.compositesDirectory.appendingPathComponent("\(old.id.uuidString).sealed")) == nil)

        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(30)))
        await h.clock.settle()
        await awaitIndex(h)
        #expect(h.queue.items.first?.composite.fileURL.lastPathComponent == "\(new.id.uuidString).sealed")
        #expect(!FileManager.default.fileExists(atPath: h.store.sessionScratchURL.path))
        #expect(ProtectedEventTests.plainMedia(in: [h.store.rootURL], allowing: { _ in false }).isEmpty)
        #expect(h.photosIndex.shotDigests(forComposite: old.id).isEmpty)
        #expect(h.photosIndex.shotDigests(forComposite: new.id).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: h.store.rootURL.appendingPathComponent("photos-index.json").path))
        #expect(h.saved.all.isEmpty)
    }
}
