import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// Collage Sessions taking turns with the Layouts in the Event's cycle: fake devices
/// on a manual clock.
@Suite(.serialized)
@MainActor
struct LayoutCycleFlowTests {
    /// A 3-Shot portrait strip, a 1-Shot Polaroid and a 4-up grid.
    private static let cycle = ["stripOfThree", "polaroid", "classicFourUp"]
    private static let shotCounts = ["stripOfThree": 3, "polaroid": 1, "classicFourUp": 4]

    private func harness(_ cycle: [String] = cycle, seed: UInt64 = 5, _ more: (inout Event) -> Void = { _ in }) -> FlowHarness {
        let h = FlowHarness {
            $0.layoutCycleIDs = cycle
            $0.firstShotCountdown = 1
            $0.betweenShotsCountdown = 1
            more(&$0)
        }
        h.flow.layoutCycleGenerator = SeededGenerator(seed: seed)
        return h
    }

    /// The order a seeded cycle gives, worked out without the flow.
    private func expectedOrder(_ count: Int, cycle: [String] = cycle, seed: UInt64 = 5) -> [String] {
        var generator = SeededGenerator(seed: seed)
        var round = ShuffledRound<String>()
        return (0..<count).compactMap { _ in
            LayoutCycle.next(set: cycle, available: Set(cycle), round: round, random: &generator).map { round = $0.round; return $0.id }
        }
    }

    private func toReview(_ h: FlowHarness, test: Bool = false) async {
        if test { h.flow.startPhoto(isTest: true) } else { h.flow.start(.collage) }
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
    }

    private func finish(_ h: FlowHarness) async {
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(120)))
    }

    // MARK: Sessions take turns

    @Test func threeSessionsTakeTheShuffledLayoutsAndTheirShotCounts() async throws {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let expected = expectedOrder(3)
        #expect(Set(expected) == Set(Self.cycle))
        var seenShots: [Int] = []
        for id in expected {
            await toReview(h)
            #expect(h.flow.eventLayout.id == id)
            #expect(h.flow.currentLayout.id == id)
            #expect(h.flow.shotCount == Self.shotCounts[id])
            #expect(h.flow.shots.count == Self.shotCounts[id], "the Session took one Shot per photo")
            #expect(h.flow.currentComposite?.layoutID == id)
            seenShots.append(h.flow.shots.count)
            // The Event's own Collage Layout never changes.
            #expect(h.store.event.layoutID == "heroAndTwo")
            await finish(h)
        }
        #expect(seenShots == expected.map { Self.shotCounts[$0]! })
    }

    @Test func cyclingOffUsesTheEventsLayout() async {
        for cycle in [[], ["polaroid"], ["polaroid", "polaroid"]] {
            let h = harness(cycle)
            await toReview(h)
            #expect(h.flow.eventLayout.id == "heroAndTwo")
            #expect(h.flow.cycledLayout == nil)
            #expect(h.flow.shots.count == 3)
            try? FileManager.default.removeItem(at: h.store.rootURL)
        }
    }

    @Test func aSingleSessionKeepsItsOwnLayout() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.startPhoto(style: .single)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        #expect(h.flow.currentLayout.id == "polaroid")
        #expect(h.flow.cycledLayout == nil)
        #expect(h.store.event.layoutCycleRound == ShuffledRound())
    }

    @Test func aRelaunchBetweenSessionsCarriesTheRoundOn() async throws {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let expected = expectedOrder(3)
        var used: [String] = []
        for _ in 0..<2 {
            await toReview(h)
            used.append(h.flow.currentLayout.id)
            await finish(h)
        }
        #expect(used == Array(expected.prefix(2)))
        // A new store and flow over the same folder, as after a relaunch.
        let store = EventStore(rootURL: h.store.rootURL, defaults: UserDefaults(suiteName: "CycleRelaunch-\(UUID().uuidString)")!)
        #expect(store.event.layoutCycleRound == h.store.event.layoutCycleRound)
        let flow = SessionFlow(camera: h.camera, recorder: h.recorder, printQueue: h.queue, store: store, clock: h.clock,
                               renderInBackground: false, savePhoto: { _ in }, saveVideo: { _ in }, saveGif: { _ in },
                               saveOriginal: { _ in }, photosIndex: h.photosIndex)
        flow.layoutCycleGenerator = SeededGenerator(seed: 99)
        flow.start(.collage)
        #expect(await h.clock.advance(until: { flow.screen == .review }, limit: .seconds(60)))
        #expect(flow.currentLayout.id == expected[2], "the third Layout of the round, not a fresh shuffle")
        #expect(Set(used + [flow.currentLayout.id]) == Set(Self.cycle))
    }

    @Test func aRoundEndsAndAnotherNeverRepeatsTheLastLayout() async throws {
        let h = harness(["twoUp", "polaroid"])
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        var used: [String] = []
        for _ in 0..<5 {
            await toReview(h)
            used.append(h.flow.currentLayout.id)
            await finish(h)
        }
        for pair in zip(used, used.dropFirst()) { #expect(pair.0 != pair.1) }
    }

    // MARK: Retake and Test Sessions

    @Test func retakeKeepsTheSessionsLayoutAndDoesntAdvance() async throws {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let expected = expectedOrder(2)
        await toReview(h)
        let id = h.flow.currentLayout.id
        #expect(id == expected[0])
        let round = h.store.event.layoutCycleRound
        h.flow.retake()
        await h.clock.settle()
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        #expect(h.flow.currentLayout.id == id)
        #expect(h.flow.shots.count == Self.shotCounts[id])
        #expect(h.flow.currentComposite?.layoutID == id)
        #expect(h.store.event.layoutCycleRound == round)
        await finish(h)
        await toReview(h)
        #expect(h.flow.currentLayout.id == expected[1], "the next Session moves on")
    }

    @Test func aTestSessionShowsTheNextLayoutWithoutTakingItsTurn() async throws {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let expected = expectedOrder(3)
        await toReview(h, test: true)
        #expect(h.flow.isTestSession)
        #expect(h.flow.currentLayout.id == expected[0])
        await finish(h)
        await toReview(h, test: true)
        #expect(h.flow.currentLayout.id == expected[0], "still the next one")
        await finish(h)
        for id in expected {
            await toReview(h)
            #expect(h.flow.currentLayout.id == id)
            await finish(h)
        }
    }

    @Test func reviewSwitchOffersAlternativesToTheCycledLayout() async throws {
        let h = harness(["classicFourUp", "galleryFour"]) { $0.guestLayoutSwitch = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        let base = h.flow.eventLayout
        #expect(h.flow.layoutChoices.first?.id == base.id)
        let others = h.flow.layoutChoices.dropFirst()
        #expect(!others.isEmpty)
        for other in others {
            #expect(other.shotCount == base.shotCount && other.isPortrait == base.isPortrait)
        }
    }

    @Test func aLayoutDeletedFromTheLibraryIsSkipped() async throws {
        let h = harness(["missing-layout", "polaroid", "twoUp"])
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        var used: [String] = []
        for _ in 0..<4 {
            await toReview(h)
            used.append(h.flow.currentLayout.id)
            await finish(h)
        }
        #expect(Set(used) == ["polaroid", "twoUp"])
    }

    @Test func theSetIsSavedWithTheEvent() throws {
        let h = harness(["heroAndTwo", "polaroid", "twoUp"])
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let reloaded = EventStore(rootURL: h.store.rootURL, defaults: UserDefaults(suiteName: "CycleSaved-\(UUID().uuidString)")!)
        #expect(reloaded.event.layoutCycleIDs == ["heroAndTwo", "polaroid", "twoUp"])
    }

    // MARK: Overlay

    @Test func aPortraitLayoutInALandscapeEventsCycleRendersWithoutTheOverlay() async throws {
        let h = harness(["stripOfThree", "heroAndTwo"])
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        try h.store.importOverlay(pngData: OverlayTemplate.png(for: h.store.collageLayout, eventName: "Old"))
        #expect(h.store.overlayImage() != nil)
        var withOverlay: [String: Bool] = [:]
        for _ in 0..<2 {
            await toReview(h)
            let layout = h.flow.currentLayout
            let recipe = h.flow.compositeRecipe(for: layout, event: h.store.event)
            withOverlay[layout.id] = recipe.overlay != nil
            #expect(h.flow.currentComposite?.layoutID == layout.id)
            await finish(h)
        }
        #expect(withOverlay == ["stripOfThree": false, "heroAndTwo": true])
        #expect(h.store.event.overlayFileName != nil, "the Event keeps its Overlay")
    }
}
