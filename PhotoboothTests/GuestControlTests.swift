import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// Start over, Retake, print-on-approval, Review hold, Thank you skip, the PIN pad over a Session,
/// Hang on's Start over, the print line and the local event log.
@Suite(.serialized)
@MainActor
struct GuestControlTests {
    private func isCountdown(_ flow: SessionFlow, shot: Int? = nil) -> Bool {
        if case .countdown(let n, _) = flow.screen { return shot == nil || n == shot }
        return false
    }

    /// Starts a Collage and runs to Review.
    private func toReview(_ h: FlowHarness, _ preset: SessionPreset = .collage) async {
        h.flow.start(preset)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
    }

    // MARK: Start over

    @Test(arguments: [3.0, 6.0])
    func guestCanCancelDuringCountdownAndShotMoment(seconds: Double) async {
        let h = FlowHarness()
        h.flow.start(.collage)
        await h.clock.advance(by: .seconds(seconds))
        #expect(h.flow.canCancelByGuest)
        h.flow.cancelByGuest()
        #expect(h.flow.screen == .attract)
        #expect(h.flow.activeSession == nil)
        await h.clock.advance(by: .seconds(120))
        #expect(h.flow.screen == .attract)
        #expect(h.queue.items.isEmpty)
        #expect(h.store.composites().isEmpty)
        #expect(h.saved.all.count == 0)
    }

    @Test func cancelByGuestIsRefusedOnReviewAndWhenIdle() async {
        let h = FlowHarness()
        h.flow.cancelByGuest()
        #expect(h.flow.screen == .attract)
        await toReview(h)
        #expect(!h.flow.canCancelByGuest)
        h.flow.cancelByGuest()
        #expect(h.flow.screen == .review)
    }

    @Test func canStartAgainRightAfterStartingOver() async {
        let h = FlowHarness { $0.extraSessions = [.single] }
        h.flow.start(.collage)
        await h.clock.advance(by: .seconds(2))
        h.flow.cancelByGuest()
        h.flow.start(.single)
        #expect(h.flow.activeSession == .photo)
        #expect(h.flow.photoStyle == .single)
    }

    // MARK: Retake and print on approval

    @Test func nothingPrintsWhileReviewIsUp() async {
        let h = FlowHarness()
        await toReview(h)
        #expect(h.queue.items.isEmpty)
        #expect(h.flow.currentPrint == nil)
        #expect(h.saved.all.count == 0)
        await h.clock.advance(by: .seconds(9))
        #expect(h.flow.screen == .review)
        #expect(h.queue.items.isEmpty)
    }

    @Test func doneReleasesThePrintAndSavesToPhotos() async {
        let h = FlowHarness()
        await toReview(h)
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .thankYou }, limit: .seconds(1)))
        #expect(h.queue.items.count == 1)
        #expect(h.flow.currentPrint != nil)
        await h.clock.advance(by: .seconds(1))
        #expect(h.saved.all.count == 1)
    }

    @Test func walkOffAutoAdvanceStillPrints() async {
        let h = FlowHarness()
        await toReview(h)
        await h.clock.advance(by: h.flow.reviewDuration)
        #expect(h.flow.screen == .thankYou)
        #expect(h.queue.items.count == 1)
        #expect(await h.clock.advance(until: { h.printer.printedCount == 1 }, limit: .seconds(60)))
    }

    @Test func retakeRedoesTheShotsAndPrintsOnlyTheFinalVersion() async {
        let h = FlowHarness { $0.betweenShotsCountdown = 1; $0.firstShotCountdown = 1 }
        await toReview(h)
        let first = h.flow.currentComposite
        #expect(h.flow.canRetake)
        h.flow.retake()
        await h.clock.settle()
        #expect(isCountdown(h.flow, shot: 1))
        #expect(h.flow.shots.isEmpty)
        #expect(h.queue.items.isEmpty)
        #expect(h.store.composites().isEmpty, "the first version is dropped")
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        #expect(h.flow.currentComposite?.id != first?.id)
        #expect(h.flow.shots.count == h.flow.shotCount)
        #expect(!h.flow.canRetake, "one retake per Session")
        h.flow.retake()
        #expect(h.flow.screen == .review)
        h.flow.finishReview()
        await h.clock.advance(by: .seconds(1))
        #expect(h.queue.items.count == 1)
        #expect(h.queue.items.first?.composite.id == h.flow.currentComposite?.id)
        #expect(h.store.composites().count == 1)
        #expect(h.saved.all.count == 1)
        #expect(await h.clock.advance(until: { h.printer.printedCompositeIDs.count == 1 }, limit: .seconds(60)))
        #expect(h.printer.printedCompositeIDs == [h.flow.currentComposite?.id])
    }

    @Test func retakeDropsEmailRequestsForTheOldVersion() async throws {
        let h = FlowHarness()
        await toReview(h)
        let composite = try #require(h.flow.currentComposite)
        try h.store.addShareRecord(ShareRecord(email: "a@b.co", fileName: composite.fileURL.lastPathComponent,
                                               kind: .photo, eventID: h.store.event.id))
        h.flow.retake()
        await h.clock.settle()
        #expect(h.store.shareRecords(forEvent: h.store.event.id).isEmpty)
    }

    @Test func allowRetakeOffHidesIt() async {
        let h = FlowHarness { $0.allowRetake = false }
        await toReview(h)
        #expect(!h.flow.canRetake)
        h.flow.retake()
        #expect(h.flow.screen == .review)
    }

    @Test func retakeIsPhotoOnly() async {
        let h = FlowHarness()
        h.flow.start(.boomerang)
        #expect(await h.clock.advance(until: { h.flow.screen == .gifReview }, limit: .seconds(60)))
        #expect(!h.flow.canRetake)
    }

    @Test func operatorWalkingInOnReviewStillReleasesThePrint() async {
        let h = FlowHarness()
        await toReview(h)
        h.flow.cancelSession()
        #expect(h.queue.items.count == 1)
    }

    @Test func eventDecodesAllowRetakeDefaultOn() throws {
        let event = try JSONDecoder().decode(Event.self, from: Data("{\"name\":\"Old\"}".utf8))
        #expect(event.allowRetake)
        #expect(event.reviewSeconds == Event.defaultReviewSeconds)
    }

    @Test func eventReviewSecondsRoundTripsAndClampsInvalidValues() throws {
        var event = Event(name: "Party", reviewSeconds: 45)
        let back = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(back.reviewSeconds == 45)
        let zero = try JSONDecoder().decode(Event.self, from: Data(#"{"name":"Party","reviewSeconds":0}"#.utf8))
        #expect(zero.reviewSeconds == 1)
        event.reviewSeconds = 15
        #expect(event.reviewSeconds == 15)
    }

    @Test(arguments: [5, 15, 60])
    func reviewDurationFollowsEventSettingForPhotos(seconds: Int) async {
        let h = FlowHarness { $0.reviewSeconds = seconds }
        await toReview(h)
        #expect(h.flow.reviewDuration == .seconds(seconds))
        await h.clock.advance(by: .seconds(seconds - 1))
        #expect(h.flow.screen == .review)
        await h.clock.advance(by: .seconds(1))
        #expect(h.flow.screen == .thankYou)
    }

    @Test func reviewDurationFollowsEventSettingForGifs() async {
        let h = FlowHarness { $0.sessionKinds = .all; $0.reviewSeconds = 15 }
        h.flow.start(.boomerang)
        #expect(await h.clock.advance(until: { h.flow.screen == .gifReview }, limit: .seconds(30)))
        await h.clock.advance(by: .seconds(14))
        #expect(h.flow.screen == .gifReview)
        await h.clock.advance(by: .seconds(1))
        #expect(h.flow.screen == .thankYou)
    }

    @Test func earlyTouchNeverShortensLongReview() async {
        let h = FlowHarness { $0.reviewSeconds = 30 }
        await toReview(h)
        await h.clock.advance(by: .seconds(5))
        h.flow.noteReviewTouch()
        await h.clock.settle()
        #expect(h.flow.reviewTouches == 1)
        #expect(h.flow.reviewWait == .seconds(25))
        await h.clock.advance(by: .seconds(24))
        #expect(h.flow.screen == .review)
        await h.clock.advance(by: .seconds(1))
        #expect(h.flow.screen == .thankYou)
    }

    @Test func sixtySecondReviewStillAllowsTouchExtensionUpToItsCap() async {
        let h = FlowHarness { $0.reviewSeconds = 60 }
        await toReview(h)
        let start = h.clock.elapsed
        await h.clock.advance(by: .seconds(55))
        h.flow.noteReviewTouch()
        await h.clock.settle()
        #expect(h.flow.reviewWait == h.flow.timings.reviewTouchWait)
        while h.flow.screen == .review, h.clock.elapsed - start < .seconds(200) {
            await h.clock.advance(by: .seconds(5))
            h.flow.noteReviewTouch()
            await h.clock.settle()
        }
        #expect(h.flow.screen == .thankYou)
        #expect(h.clock.elapsed - start >= .seconds(90))
        #expect(h.clock.elapsed - start <= .seconds(95))
    }

    @Test func shortTimeoutsOverrideEventReviewSeconds() async {
        let h = FlowHarness(timings: ShortTimeouts.sessionFlow) { $0.reviewSeconds = 45 }
        await toReview(h)
        #expect(h.flow.reviewDuration == .seconds(3))
        await h.clock.advance(by: .seconds(3))
        #expect(h.flow.screen == .thankYou)
    }

    // MARK: Review hold

    @Test func guestHoldLimitIs45Seconds() {
        #expect(SessionFlow.Timings().guestHoldLimit == .seconds(45))
    }

    @Test func touchOnReviewRestartsTheAutoAdvance() async {
        let h = FlowHarness()
        await toReview(h)
        await h.clock.advance(by: h.flow.reviewDuration - .seconds(2))
        h.flow.noteReviewTouch()
        await h.clock.settle()
        #expect(h.flow.reviewTouches == 1)
        await h.clock.advance(by: .seconds(9))
        #expect(h.flow.screen == .review)
        await h.clock.advance(by: .seconds(1))
        #expect(h.flow.screen == .thankYou)
    }

    @Test func reviewNeverStaysUpPast60Seconds() async {
        let h = FlowHarness()
        await toReview(h)
        let start = h.clock.elapsed
        while h.flow.screen == .review, h.clock.elapsed - start < .seconds(200) {
            await h.clock.advance(by: .seconds(5))
            h.flow.noteReviewTouch()
            await h.clock.settle()
        }
        #expect(h.flow.screen == .thankYou)
        #expect(h.clock.elapsed - start <= .seconds(65))
        #expect(h.clock.elapsed - start >= .seconds(60))
    }

    @Test func touchWhileSharingDoesNotRestartTheWait() async {
        let h = FlowHarness()
        await toReview(h)
        h.flow.beginGuestHold()
        h.flow.noteReviewTouch()
        await h.clock.settle()
        #expect(h.flow.reviewTouches == 0)
        #expect(h.flow.isGuestHolding)
    }

    @Test func touchOnGifReviewHoldsToo() async {
        let h = FlowHarness()
        h.flow.start(.boomerang)
        #expect(await h.clock.advance(until: { h.flow.screen == .gifReview }, limit: .seconds(60)))
        await h.clock.advance(by: .seconds(9))
        h.flow.noteReviewTouch()
        await h.clock.advance(by: .seconds(5))
        #expect(h.flow.screen == .gifReview)
    }

    // MARK: Thank you

    @Test(arguments: [SessionPreset.collage, .boomerang, .message])
    func tapOnThankYouGoesStraightToStart(preset: SessionPreset) async {
        let h = FlowHarness()
        h.flow.start(preset)
        #expect(await h.clock.advance(until: {
            if preset == .message, case .recording = h.flow.screen { h.flow.finishRecording() }
            return h.flow.screen == .thankYou
        }, limit: .seconds(90)))
        h.flow.skipThankYou()
        await h.clock.settle()
        #expect(h.flow.screen == .attract)
        h.flow.start(.collage)
        #expect(h.flow.activeSession == .photo)
    }

    // MARK: PIN pad over a Session

    @Test func pinPadCancelsARunningSession() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        h.flow.start(.collage)
        await h.clock.advance(by: .seconds(2))
        router.requestOperatorMode()
        #expect(router.mode == .operatorPin)
        #expect(h.flow.screen == .attract)
        #expect(h.flow.activeSession == nil)
        await h.clock.advance(by: .seconds(10))
        #expect(h.camera.shotsTaken == 0)
        #expect(h.flow.screen == .attract)
        router.cancelPIN()
        #expect(h.flow.screen == .attract)
    }

    @Test func pinPadOverReviewStillPrints() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        await toReview(h)
        router.requestOperatorMode()
        #expect(h.queue.items.count == 1)
        #expect(h.flow.screen == .attract)
    }

    // MARK: Idle showcase

    @Test func aTapOnTheShowcaseLandsOnAUsableStartScreen() async throws {
        let clock = TestClock()
        let model = AttractRecentsModel(clock: clock, loader: { _ in RecentMedia(frames: [UIImage()]) })
        model.apply(showRecents: true, showcase: true)
        let c = Composite(layoutPreset: .heroAndTwo, fileURL: URL(fileURLWithPath: "/tmp/x.jpg"))
        await model.refresh(composites: [c], gifs: [])
        let task = Task { await model.run() }
        defer { task.cancel() }
        await clock.advance(by: .seconds(60))
        #expect(model.showcaseActive)
        model.touched()
        #expect(!model.showcaseActive)
        let h = FlowHarness()
        h.flow.start(try #require(h.flow.primaryPreset))
        #expect(h.flow.activeSession == .photo)
    }

    // MARK: Hang on

    @Test func hangOnOffersStartOverAfter20Seconds() async {
        let h = FlowHarness()
        h.flow.start(.collage)
        await h.clock.advance(by: .seconds(2))
        h.camera.simulateDrop()
        #expect(await h.clock.advance(until: { h.flow.screen == .hangOn }, limit: .seconds(10)))
        #expect(!h.flow.hangOnStartOverAvailable)
        await h.clock.advance(by: .seconds(19))
        #expect(!h.flow.hangOnStartOverAvailable)
        await h.clock.advance(by: .seconds(2))
        #expect(h.flow.hangOnStartOverAvailable)
        #expect(h.flow.canCancelByGuest)
        h.flow.cancelByGuest()
        #expect(h.flow.screen == .breather || h.flow.screen == .attract)
        #expect(!h.flow.hangOnStartOverAvailable)
        #expect(h.flow.activeSession == nil)
    }

    @Test func hangOnFlagResetsWhenTheCameraComesBack() async {
        let h = FlowHarness()
        h.flow.start(.collage)
        await h.clock.advance(by: .seconds(2))
        h.camera.simulateDrop()
        #expect(await h.clock.advance(until: { h.flow.screen == .hangOn }, limit: .seconds(10)))
        await h.clock.advance(by: .seconds(21))
        #expect(h.flow.hangOnStartOverAvailable)
        h.camera.simulateReconnect()
        #expect(await h.clock.advance(until: { h.flow.screen != .hangOn }, limit: .seconds(5)))
        #expect(!h.flow.hangOnStartOverAvailable)
    }

    // MARK: Print line

    @Test func printQueuePositionAndWait() async {
        let h = FlowHarness()
        h.printer.simulateOffline()
        let c = { Composite(layoutPreset: .heroAndTwo, fileURL: URL(fileURLWithPath: "/tmp/\(UUID()).jpg")) }
        #expect(h.queue.nextPosition == 1)
        #expect(h.queue.estimatedWaitIfEnqueued(copies: 1) == .seconds(PrintQueue.secondsPerSheet))
        let a = h.queue.enqueue(c(), copies: 1)
        let b = h.queue.enqueue(c(), copies: 2)
        let third = h.queue.enqueue(c(), copies: 1)
        #expect(h.queue.position(of: a.id) == 1)
        #expect(h.queue.position(of: third.id) == 3)
        #expect(h.queue.estimatedWait(of: a.id) == .seconds(PrintQueue.secondsPerSheet))
        #expect(h.queue.estimatedWait(of: b.id) == .seconds(3 * PrintQueue.secondsPerSheet))
        #expect(h.queue.estimatedWait(of: third.id) == .seconds(4 * PrintQueue.secondsPerSheet))
        #expect(h.queue.nextPosition == 4)
        #expect(h.queue.estimatedWaitIfEnqueued(copies: 1) == .seconds(5 * PrintQueue.secondsPerSheet))
        h.queue.cancel(a.id)
        #expect(h.queue.position(of: a.id) == nil)
        #expect(h.queue.position(of: third.id) == 2)
    }

    @Test func reviewKnowsItsPlaceInLine() async {
        let h = FlowHarness()
        // Paused on purpose, so Prints queue and wait (an offline printer would make the Session digital).
        h.printer.simulateOffline()
        h.queue.pause()
        let c = { Composite(layoutPreset: .heroAndTwo, fileURL: URL(fileURLWithPath: "/tmp/\(UUID()).jpg")) }
        h.queue.enqueue(c(), copies: 1)
        h.queue.enqueue(c(), copies: 1)
        await toReview(h)
        #expect(h.flow.printLine == SessionFlow.PrintLine(position: 3, wait: .seconds(3 * PrintQueue.secondsPerSheet)))
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.flow.currentPrint.flatMap { h.queue.position(of: $0.id) } == 3)
    }

    @Test func printLineIsNilWhenPrintingIsOff() async {
        let h = FlowHarness { $0.printingEnabled = false }
        await toReview(h)
        #expect(h.flow.printLine == nil)
    }

    // MARK: Event log

    @Test func logRecordsSessionsRetakesPrintsAndAbandons() async {
        let h = FlowHarness { $0.betweenShotsCountdown = 1; $0.firstShotCountdown = 1; $0.extraSessions = [.single] }
        h.flow.start(.single)
        await h.clock.advance(by: .milliseconds(500))
        h.flow.cancelByGuest()
        await toReview(h)
        h.flow.retake()
        await h.clock.settle()
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(10)))
        #expect(await h.clock.advance(until: { h.printer.printedCount == 1 }, limit: .seconds(60)))
        let entries = h.store.eventLog.entries()
        #expect(entries.map(\.kind) == [.sessionStart, .abandon, .sessionStart, .retake, .printEnqueued,
                                        .sessionFinish, .printFinished])
        #expect(entries[0].session == "single")
        #expect(entries[1].screen == "countdown")
        #expect(entries[2].session == "collage")
        let summary = h.store.eventLog.summary()
        #expect(summary.sessions == 2 && summary.retakes == 1 && summary.abandoned == 1 && summary.printsFinished == 1)
        #expect(summary.line() == "Today: 2 Sessions · 1 retake · 1 print")
    }

    @Test func logRecordsCameraRecoveriesAndSkipsTestSessions() async {
        let h = FlowHarness()
        h.flow.start(.collage)
        await h.clock.advance(by: .seconds(2))
        h.camera.simulateDrop()
        await h.clock.advance(by: .seconds(2))
        h.camera.simulateReconnect()
        await h.clock.advance(by: .seconds(1))
        #expect(h.store.eventLog.summary().cameraRecoveries == 1)

        let t = FlowHarness(hardwareTestMode: true)
        t.flow.startPhoto()
        await t.clock.advance(by: .seconds(60))
        #expect(t.store.eventLog.entries().isEmpty)
    }

    @Test func logIsAppendOnlyJSONLinesInTheEventFolder() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("log-\(UUID().uuidString)")
        let log = EventLog(url: dir.appendingPathComponent(EventLog.fileName))
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        log.append(.init(at: t0, kind: .sessionStart, session: "collage", screen: nil, detail: nil))
        log.append(.init(at: t0.addingTimeInterval(100), kind: .retake, session: "collage", screen: nil, detail: nil))
        let text = (try? String(contentsOf: log.url, encoding: .utf8)) ?? ""
        #expect(text.split(separator: "\n").count == 2)
        #expect(log.entries().count == 2)
        #expect(log.summary(since: t0.addingTimeInterval(50)).retakes == 1)
        #expect(log.summary(since: t0.addingTimeInterval(50)).sessions == 0)
    }

    @Test func boothDayStartsAt6am() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let at1am = calendar.date(from: DateComponents(year: 2026, month: 10, day: 4, hour: 1))!
        let start = EventLog.startOfBoothDay(at1am, calendar: calendar)
        #expect(calendar.dateComponents([.day, .hour], from: start) == DateComponents(day: 3, hour: 6))
        let noon = calendar.date(from: DateComponents(year: 2026, month: 10, day: 4, hour: 12))!
        #expect(calendar.dateComponents([.day, .hour], from: EventLog.startOfBoothDay(noon, calendar: calendar)) == DateComponents(day: 4, hour: 6))
    }

    @Test func exportCarriesTheLog() throws {
        let h = FlowHarness()
        h.store.eventLog.append(.init(at: Date(), kind: .sessionStart, session: "collage", screen: nil, detail: nil))
        // The export zips the whole Event folder, so the log rides along.
        #expect(FileManager.default.fileExists(atPath: h.store.eventDirectory.appendingPathComponent("log.jsonl").path))
        _ = try h.store.exportArchive(forEvent: h.store.event.id)
    }
}
