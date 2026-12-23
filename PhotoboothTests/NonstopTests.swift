import Foundation
import Testing
@testable import PhotoboothPOC

/// Nonstop: back-to-back Singles, each its own Session, chained without the Attract Screen.
@Suite(.serialized)
@MainActor
struct NonstopTests {
    private func harness(_ configure: @escaping (inout Event) -> Void = { _ in }) -> FlowHarness {
        // The harness Event prints; Nonstop must not.
        FlowHarness { event in
            event.extraSessions = [.nonstop]
            configure(&event)
        }
    }

    /// Advances until the quick review shows, noting every screen on the way.
    private func toQuickReview(_ h: FlowHarness, seen: inout Set<String>) async -> Bool {
        var names: Set<String> = []
        let reached = await h.clock.advance(until: {
            names.insert(h.flow.screen.name)
            return h.flow.screen == .quickReview
        }, limit: .seconds(30))
        seen.formUnion(names)
        return reached
    }

    @Test func againThreeTimesThenDoneSavesFourSinglesAndPrintsNothing() async throws {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        #expect(h.store.event.printingEnabled)
        h.flow.start(.nonstop)
        #expect(h.flow.activeSession == .photo)
        #expect(h.flow.activePreset == .nonstop)
        // The Session's task paints the first countdown; until then Attract is still up.
        await h.clock.settle()
        guard case .countdown(1, _) = h.flow.screen else {
            Issue.record("Nonstop should start on the countdown, not \(h.flow.screen.name)")
            return
        }
        var seen: Set<String> = []
        for item in 1...4 {
            #expect(await toQuickReview(h, seen: &seen), "photo \(item)")
            #expect(h.flow.chain?.item == item)
            #expect(h.flow.photoStyle == .single)
            #expect(h.flow.printLine == nil)
            #expect(!h.flow.isDigitalOnly)
            if item < 4 { h.flow.again() } else { h.flow.finishReview() }
            await h.clock.settle()
            if item < 4 {
                #expect(h.flow.activeSession == .photo)
                guard case .countdown(1, _) = h.flow.screen else {
                    Issue.record("Again should go straight to the countdown, not \(h.flow.screen.name)")
                    return
                }
            }
        }
        #expect(h.flow.screen == .thankYou)
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(10)))
        #expect(h.flow.chain == nil)
        #expect(h.flow.activeSession == nil)
        // Never the Attract Screen, Making your print or Review between Singles.
        #expect(!seen.contains("attract") && !seen.contains("makingPrint") && !seen.contains("review"), "\(seen)")
        let composites = h.store.composites()
        #expect(composites.count == 4)
        #expect(composites.allSatisfy { $0.layoutID == h.store.singleLayout.id })
        let summary = h.store.eventLog.summary()
        #expect(summary.sessions == 4)
        #expect(summary.finished == 4)
        #expect(summary.printsEnqueued == 0)
        #expect(h.queue.items.isEmpty)
        #expect(h.store.eventLog.entries().filter { $0.kind == .sessionStart }.allSatisfy { $0.session == "nonstop" })
    }

    @Test func idleOnTheQuickReviewStartsTheNextPhoto() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.start(.nonstop)
        var seen: Set<String> = []
        #expect(await toQuickReview(h, seen: &seen))
        #expect(!h.flow.isNonstopCheckIn)
        await h.clock.advance(by: .milliseconds(2500))
        #expect(h.flow.screen == .quickReview)
        await h.clock.advance(by: .seconds(1))
        guard case .countdown(1, _) = h.flow.screen else {
            Issue.record("No touch should start the next countdown, not \(h.flow.screen.name)")
            return
        }
        #expect(h.flow.chain?.item == 2)
        #expect(h.store.composites().count == 1)
        #expect(h.queue.items.isEmpty)
    }

    @Test func aTouchKeepsTheQuickReviewUp() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.start(.nonstop)
        var seen: Set<String> = []
        #expect(await toQuickReview(h, seen: &seen))
        await h.clock.advance(by: .seconds(2))
        h.flow.noteReviewTouch()
        await h.clock.advance(by: .milliseconds(2500))
        #expect(h.flow.screen == .quickReview)
        #expect(h.flow.reviewTouches == 1)
        await h.clock.advance(by: .milliseconds(1000))
        #expect(h.flow.chain?.item == 2, "after the held review, the next photo still starts by itself")
    }

    /// Runs the chain with no touch until "Still going?" shows; false if it never does.
    private func toCheckIn(_ h: FlowHarness) async -> Bool {
        await h.clock.advance(until: { h.flow.isNonstopCheckIn }, limit: .seconds(240))
    }

    @Test func tenUntouchedPhotosAskStillGoingAndNothingEndsTheChain() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.start(.nonstop)
        #expect(await toCheckIn(h))
        #expect(h.flow.screen == .quickReview)
        #expect(h.flow.chain?.item == h.store.event.nonstopCheckInEvery)
        #expect(h.flow.reviewWait == h.flow.timings.nonstopCheckIn)
        await h.clock.advance(by: .milliseconds(5500))
        #expect(h.flow.screen == .quickReview)
        await h.clock.advance(by: .milliseconds(750))
        #expect(h.flow.screen == .thankYou)
        #expect(!h.flow.isNonstopCheckIn)
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(10)))
        #expect(h.flow.chain == nil)
        #expect(h.store.composites().count == h.store.event.nonstopCheckInEvery)
        #expect(h.queue.items.isEmpty)
    }

    @Test func aTapAtTheCheckInKeepsGoingAndStartsTheCountAgain() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.start(.nonstop)
        #expect(await toCheckIn(h))
        let first = h.flow.chain?.item ?? 0
        h.flow.noteReviewTouch()
        await h.clock.settle()
        #expect(h.flow.chain?.item == first + 1, "a tap answers at once")
        #expect(!h.flow.isNonstopCheckIn)
        #expect(await toCheckIn(h))
        #expect(h.flow.chain?.item == first + h.store.event.nonstopCheckInEvery)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.flow.screen == .thankYou)
    }

    @Test func aThumbsUpAtTheCheckInKeepsGoingAndIsWatchedForOnlyThere() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let thumbs = FakeThumbsUp(clock: h.clock)
        h.flow.thumbsUpSource = thumbs
        h.flow.start(.nonstop)
        #expect(await toCheckIn(h))
        #expect(thumbs.watches == 1, "only the check-in watches")
        let item = h.flow.chain?.item ?? 0
        await h.clock.advance(by: .seconds(2))
        thumbs.raise()
        await h.clock.advance(by: .milliseconds(500))
        guard case .countdown(1, _) = h.flow.screen else {
            Issue.record("A thumbs-up should start the next countdown at once, not \(h.flow.screen.name)")
            return
        }
        #expect(h.flow.chain?.item == item + 1)
        #expect(!h.flow.isNonstopCheckIn)
        #expect(!thumbs.isWatching)
        // A thumbs-up on the next quick review (a pose, not an answer) changes nothing.
        var seen: Set<String> = []
        #expect(await toQuickReview(h, seen: &seen))
        #expect(thumbs.watches == 1)
    }

    @Test func operatorModeCancelsTheChainAndKeepsTheSavedSingles() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        h.flow.start(.nonstop)
        var seen: Set<String> = []
        #expect(await toQuickReview(h, seen: &seen))
        h.flow.again()
        await h.clock.settle()
        #expect(h.flow.chain?.item == 2)
        // Mid-countdown of the second Single.
        await h.clock.advance(by: .seconds(1))
        router.requestOperatorMode()
        #expect(h.flow.activeSession == nil)
        #expect(h.flow.chain == nil)
        #expect(h.flow.screen == .attract)
        #expect(h.store.composites().count == 1)
        await h.clock.advance(by: .seconds(15))
        #expect(h.flow.screen == .attract)
        #expect(h.store.composites().count == 1)
        let summary = h.store.eventLog.summary()
        #expect(summary.sessions == 2)
        #expect(summary.finished == 1)
        #expect(summary.abandoned == 1)
    }

    @Test func operatorModeOnTheQuickReviewKeepsThatPhoto() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        h.flow.start(.nonstop)
        var seen: Set<String> = []
        #expect(await toQuickReview(h, seen: &seen))
        router.requestOperatorMode()
        #expect(h.flow.chain == nil)
        #expect(h.flow.screen == .attract)
        #expect(h.store.composites().count == 1)
        #expect(h.queue.items.isEmpty)
    }

    @Test func noPoseHintRepeatsAcrossAFourShotChain() async throws {
        let pool = PoseHintCatalog.hints(kind: .pose, audience: .anyone)
        try #require(pool.count >= 4)
        let h = harness { $0.poseHints = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.poseHintPicker = PoseHintPicker(seed: 7)
        let source = FakeGroupSizeSource(bucket: nil)
        h.flow.groupSizeSource = source
        h.flow.start(.nonstop)
        var hints: [String] = []
        for item in 1...4 {
            #expect(await h.clock.advance(until: {
                if case .countdown = h.flow.screen, let hint = h.flow.currentPoseHint, hints.count < item {
                    hints.append(hint.id)
                }
                return h.flow.screen == .quickReview
            }, limit: .seconds(30)))
            if item < 4 { h.flow.again() } else { h.flow.finishReview() }
            await h.clock.settle()
            // Sensing runs across the chain: started once, never stopped between Singles.
            if item < 4 {
                #expect(source.isSensing)
                #expect(source.startCount == 1)
                #expect(source.stopCount == 0)
            }
        }
        #expect(hints.count == 4)
        #expect(Set(hints).count == 4, "\(hints)")
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(10)))
        #expect(!source.isSensing)
        #expect(source.stopCount == 1)
    }

    @Test func aNonstopSingleCanBeScared() async {
        let h = harness { $0.jumpScare = .remoteOnly }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        var scares = 0
        h.flow.onScare = { scares += 1 }
        #expect(h.flow.armScare())
        h.flow.start(.nonstop)
        var seen: Set<String> = []
        #expect(await toQuickReview(h, seen: &seen))
        #expect(scares == 1)
        #expect(!h.flow.isScareArmed)
        h.flow.again()
        #expect(await toQuickReview(h, seen: &seen))
        // Remote only: nothing armed for the second Single.
        #expect(scares == 1)
    }

    @Test func theCameraGoingAtAgainEndsTheChainOnTheBreather() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.start(.nonstop)
        var seen: Set<String> = []
        #expect(await toQuickReview(h, seen: &seen))
        h.camera.connection = .gone
        h.flow.again()
        await h.clock.settle()
        #expect(h.flow.screen == .breather)
        #expect(h.flow.activeSession == nil)
        #expect(h.flow.chain == nil)
        let summary = h.store.eventLog.summary()
        #expect(summary.sessions == 1)
        #expect(summary.finished == 1)
    }

    @Test func singleStillPrintsAndShowsMakingYourPrint() async {
        let h = FlowHarness { $0.extraSessions = [.single, .nonstop] }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.start(.single)
        #expect(h.flow.activePreset == .single)
        #expect(await h.clock.advance(until: { h.flow.screen == .makingPrint }, limit: .seconds(30)))
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(10)))
        #expect(h.queue.items.count == 1)
    }

    // MARK: The Remote

    @Test func theRemoteSeesThePhotoNumberAndCantStartAnotherSession() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        let host = RemoteHost(router: router, flow: h.flow, queue: h.queue, store: h.store, health: { DeviceHealth() },
                              photosIndex: h.photosIndex, clock: h.clock)
        #expect(host.snapshot().offered.contains(.nonstop))
        #expect(!host.snapshot().offeredPresets.contains(.nonstop))
        #expect(host.handle(RemoteRequest(command: .startSession(.nonstop))).result == .ok)
        var seen: Set<String> = []
        #expect(await toQuickReview(h, seen: &seen))
        h.flow.again()
        await h.clock.settle()
        var snapshot = host.snapshot()
        #expect(snapshot.now.shownPreset == .nonstop)
        #expect(snapshot.now.preset == .single)
        #expect(snapshot.now.chainItem == 2)
        #expect(snapshot.sessionCount == 2)
        #expect(snapshot.sessionBlocker == .sessionInProgress)
        #expect(RemoteDashboard.now(snapshot).hasPrefix("Nonstop singles, photo 2 · Countdown"))
        #expect(host.handle(RemoteRequest(command: .startSession(.collage))).result == .refused(.sessionInProgress))
        #expect(await toQuickReview(h, seen: &seen))
        snapshot = host.snapshot()
        #expect(snapshot.sessionBlocker == .sessionInProgress)
        #expect(snapshot.finishAction == .done)
        // At a printing Event the Remote still says nothing is printed.
        #expect(RemoteDashboard.finishConfirmation(snapshot)?.message.hasPrefix("The photo is saved,") == true)
        #expect(host.handle(RemoteRequest(command: .finishSession)).result == .ok)
        await h.clock.settle()
        // One tap: no Thank you.
        #expect(h.flow.screen == .attract)
        #expect(h.flow.chain == nil)
        #expect(h.store.composites().count == 2)
        #expect(h.queue.items.isEmpty)
        #expect(host.snapshot().now.chainItem == nil)
    }

    @Test func theChainItemTravelsAndAnOlderSnapshotHasNone() throws {
        var snapshot = UnknownPresetTests.snapshot()
        snapshot.now.setPreset(.nonstop)
        snapshot.now.chainItem = 5
        let message = BoothToRemote.snapshot(snapshot)
        guard case .message(.snapshot(let decoded)) = RemoteWire.decode(BoothToRemote.self, from: try RemoteWire.encode(message)) else {
            Issue.record("Didn't decode")
            return
        }
        #expect(decoded.now.chainItem == 5)
        #expect(decoded.now.shownPreset == .nonstop)
        let plain = try JSONDecoder().decode(BoothSnapshot.Now.self,
                                            from: Data(#"{"screen":"attract","isTest":false,"shot":0}"#.utf8))
        #expect(plain.chainItem == nil)
    }

    // MARK: A v6 phone

    /// Only the Presets protocol 6 started with, decoded strictly as a v6 phone does.
    private enum V6Preset: String, Decodable { case collage, single, stopMotion, boomerang, message }
    private struct V6Snapshot: Decodable {
        struct Now: Decodable { var preset: V6Preset?; var shot: Int }
        var offeredPresets: [V6Preset]
        var now: Now
    }
    private struct V6Message: Decodable {
        struct Body: Decodable { struct Wrapped: Decodable { var _0: V6Snapshot }; var snapshot: Wrapped }
        var v: Int
        var body: Body
    }

    @Test func aV6PhoneStillReadsTheBoothDuringAChain() async throws {
        let h = harness { $0.primarySession = .nonstop; $0.extraSessions = [.collage] }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        let host = RemoteHost(router: router, flow: h.flow, queue: h.queue, store: h.store, health: { DeviceHealth() },
                              photosIndex: h.photosIndex, clock: h.clock)
        func asV6() throws -> V6Message {
            try JSONDecoder().decode(V6Message.self, from: RemoteWire.encode(BoothToRemote.snapshot(host.snapshot())))
        }
        // Protocol 7 ends v6 phones with "Update the app"; the stand-ins stay, so
        // a snapshot keeps the shape v6 decoded.
        #expect(RemoteProtocol.version >= 6)
        var old = try asV6()
        #expect(old.v == RemoteProtocol.version)
        #expect(old.body.snapshot._0.offeredPresets == [.collage])
        #expect(host.snapshot().offered == [.nonstop, .collage])
        h.flow.start(.nonstop)
        var seen: Set<String> = []
        #expect(await toQuickReview(h, seen: &seen))
        h.flow.again()
        await h.clock.settle()
        old = try asV6()
        // Build 32 sees a Single in progress.
        #expect(old.body.snapshot._0.now.preset == .single)
        // A booth offering only v6 Presets sends no extra list.
        let plain = FlowHarness { $0.extraSessions = [.single] }
        defer { try? FileManager.default.removeItem(at: plain.store.rootURL) }
        let plainHost = RemoteHost(router: KioskRouter(flow: plain.flow, store: plain.store, clock: plain.clock), flow: plain.flow,
                                   queue: plain.queue, store: plain.store, health: { DeviceHealth() },
                                   photosIndex: plain.photosIndex, clock: plain.clock)
        #expect(plainHost.snapshot().allOfferedPresets == nil)
    }
}

extension NonstopTests {
    private func harness2(_ configure: @escaping (inout Event) -> Void) -> FlowHarness {
        FlowHarness { event in
            event.extraSessions = [.nonstop]
            configure(&event)
        }
    }

    @Test func laterPhotosCountDownFromBetweenShots() async {
        let h = harness2 { $0.firstShotCountdown = 5; $0.betweenShotsCountdown = 2 }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.start(.nonstop)
        await h.clock.settle()
        #expect(h.flow.countdownTotal == 5, "photo 1 uses First Shot")
        #expect(await h.clock.advance(until: { h.flow.screen == .quickReview }, limit: .seconds(30)))
        h.flow.again()
        await h.clock.settle()
        guard case .countdown(1, _) = h.flow.screen else {
            Issue.record("Again should go straight to the countdown, not \(h.flow.screen.name)")
            return
        }
        #expect(h.flow.chain?.item == 2)
        #expect(h.flow.countdownTotal == 2, "photo 2 uses Between Shots")
    }

    @Test func previewOffGoesStraightToTheNextCountdownAndStillSaves() async {
        let h = harness2 { $0.nonstopReviewSeconds = 0; $0.nonstopCheckInEvery = 0 }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.start(.nonstop)
        var seen: Set<String> = []
        #expect(await h.clock.advance(until: {
            seen.insert(h.flow.screen.name)
            return (h.flow.chain?.item ?? 0) >= 3
        }, limit: .seconds(60)))
        #expect(!seen.contains("quickReview"), "\(seen)")
        #expect(h.store.composites().count >= 2)
        #expect(h.queue.items.isEmpty)
        #expect(h.flow.activeSession == .photo)
    }

    @Test func aLongerPreviewHoldsThePhotoThatLong() async {
        let h = harness2 { $0.nonstopReviewSeconds = 5 }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.start(.nonstop)
        var seen: Set<String> = []
        #expect(await toQuickReview(h, seen: &seen))
        await h.clock.advance(by: .milliseconds(4500))
        #expect(h.flow.screen == .quickReview)
        await h.clock.advance(by: .seconds(1))
        #expect(h.flow.chain?.item == 2)
    }

    @Test func checkInEveryFiveAsksAfterFivePhotos() async {
        let h = harness2 { $0.nonstopCheckInEvery = 5 }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.start(.nonstop)
        #expect(await h.clock.advance(until: { h.flow.isNonstopCheckIn }, limit: .seconds(240)))
        #expect(h.flow.chain?.item == 5)
    }

    @Test func checkInNeverKeepsGoingPastTenPhotos() async {
        let h = harness2 { $0.nonstopCheckInEvery = 0 }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.start(.nonstop)
        #expect(await h.clock.advance(until: { (h.flow.chain?.item ?? 0) >= 12 }, limit: .seconds(400)))
        #expect(!h.flow.isNonstopCheckIn)
        #expect(h.flow.activeSession == .photo)
    }

    @Test func previewOffStillAsksStillGoingWhenDue() async {
        let h = harness2 { $0.nonstopReviewSeconds = 0; $0.nonstopCheckInEvery = 3 }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.start(.nonstop)
        #expect(await h.clock.advance(until: { h.flow.isNonstopCheckIn }, limit: .seconds(120)))
        #expect(h.flow.screen == .quickReview)
        #expect(h.flow.chain?.item == 3)
    }

    @Test func oldEventsDecodeWithTheOriginalPace() throws {
        let decoded = try JSONDecoder().decode(Event.self, from: Data(#"{"name":"Old"}"#.utf8))
        #expect(decoded.nonstopReviewSeconds == 3)
        #expect(decoded.nonstopCheckInEvery == 10)
        var event = Event(name: "New")
        event.nonstopReviewSeconds = 0
        event.nonstopCheckInEvery = 20
        let round = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(round.nonstopReviewSeconds == 0)
        #expect(round.nonstopCheckInEvery == 20)
    }
}

/// A thumbs-up the test raises by hand; it counts how often it was watched for.
@MainActor
private final class FakeThumbsUp: ThumbsUpSource {
    private let clock: TestClock
    private var raised = false
    private(set) var watches = 0
    private(set) var isWatching = false

    init(clock: TestClock) { self.clock = clock }

    func raise() { raised = true }

    func waitForThumbsUp() async {
        watches += 1
        isWatching = true
        defer { isWatching = false; raised = false }
        while !raised, !Task.isCancelled {
            do { try await clock.sleep(for: .milliseconds(100)) } catch { return }
        }
    }
}
