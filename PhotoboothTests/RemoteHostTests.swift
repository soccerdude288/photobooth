import Foundation
import Observation
import UIKit
import Testing
@testable import PhotoboothPOC

/// A printer whose sheets each take 1 s and fail while `failing` is set.
@Observable
@MainActor
private final class RemoteTestPrinter: PhotoPrinter {
    var status: PrinterStatus = .ready
    var paperRemaining: Int? = 18
    var paperCapacity = 18
    var inkRemaining: Double? = 1
    var failing = false
    @ObservationIgnored let clock: TestClock
    init(clock: TestClock) { self.clock = clock }
    func paperReloaded() {}
    func print(_ composite: Composite, copies: Int) async throws {
        try await clock.sleep(for: .seconds(1))
        if failing { throw KioskError.notImplemented("Jam") }
    }
}

/// The booth's Photos library for a Remote's deletion: it counts every delete, which must never happen.
@MainActor
private final class RemoteFakePhotos: PhotosLibraryAccess {
    var library: [String] = []
    var nearby: [String] = []
    private(set) var authorizeCalls = 0
    private(set) var deleteCalls = 0
    func authorize() async -> Bool {
        authorizeCalls += 1
        return true
    }
    func existing(_ ids: [String]) -> [String] { ids.filter(library.contains) }
    func ids(createdFrom start: Date, to end: Date, videos: Bool) -> [String] { nearby }
    func delete(_ ids: [String]) async throws {
        deleteCalls += 1
        library.removeAll(where: ids.contains)
    }
}

/// The real router, Session flow and Print Queue on fake devices, with a Remote Host over them.
@MainActor
private final class HostHarness {
    let flow: FlowHarness
    let router: KioskRouter
    let host: RemoteHost
    let photos = RemoteFakePhotos()
    var logged: [String] = []

    init(queue: PrintQueue? = nil, flow: FlowHarness? = nil, configure: (inout Event) -> Void = { _ in }) {
        self.flow = flow ?? FlowHarness(configure: configure)
        router = KioskRouter(flow: self.flow.flow, store: self.flow.store, clock: self.flow.clock)
        host = RemoteHost(router: router, flow: self.flow.flow, queue: queue ?? self.flow.queue, store: self.flow.store,
                          health: { DeviceHealth() }, boothName: { "Booth A" }, appVersion: "1.0 (1)",
                          photosIndex: self.flow.photosIndex, clock: self.flow.clock)
        host.photosLibrary = photos
        host.photosAuthorized = { true }
        host.log = { [unowned self] in self.logged.append($0) }
    }

    func send(_ command: RemoteCommand) -> RemoteResult {
        host.handle(RemoteRequest(command: command), from: "Sam's iPhone").result
    }

    /// Any command, as `RemoteServer` sends it (Delete everywhere waits for its plan).
    func perform(_ command: RemoteCommand) async -> RemoteResult {
        await host.perform(RemoteRequest(command: command), from: "Sam's iPhone").result
    }

    func composite(isTest: Bool = false) -> Composite {
        Composite(layoutPreset: .heroAndTwo,
                  fileURL: flow.store.rootURL.appendingPathComponent("\(UUID()).jpg"), isTest: isTest)
    }
}

@Suite(.serialized)
@MainActor
struct RemoteHostTests {
    // MARK: Start Session

    @Test func startSessionStartsExactlyWhatAGuestTapStarts() async {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let result = h.send(.startSession(.collage))
        #expect(result == .ok)
        #expect(h.flow.flow.activeSession == .photo)
        #expect(h.flow.flow.activePreset == .collage)
        #expect(!h.flow.flow.isTestSession)
        #expect(h.logged == ["Remote Sam's iPhone: startSession(collage) → ok"])
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .review }, limit: .seconds(60)))
        h.flow.flow.finishReview()
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .attract }, limit: .seconds(30)))
        // It counts, saves and prints normally.
        #expect(h.flow.store.composites().count == 1)
        #expect(h.flow.queue.items.count == 1)
        #expect(h.host.snapshot().sessionCount == 1)
    }

    @Test func aRemoteStartCantInterruptASession() async {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.flow.flow.startPhoto()
        await h.flow.clock.advance(by: .seconds(1))
        let screen = h.flow.flow.screen
        #expect(h.send(.startSession(.single)) == .refused(.sessionInProgress))
        #expect(h.send(.startTestSession(.photo)) == .refused(.sessionInProgress))
        #expect(h.flow.flow.activeSession == .photo)
        #expect(h.flow.flow.activePreset == .collage)
        #expect(!h.flow.flow.isTestSession)
        #expect(h.flow.flow.screen == screen)
        #expect(h.logged.last == "Remote Sam's iPhone: startTestSession(photo) → refused: A Session is in progress")
    }

    @Test func aGuestChoosingCountsAsASessionInProgress() {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.flow.flow.offerGifChoice()
        #expect(h.send(.startTestSession(.gif)) == .refused(.sessionInProgress))
        #expect(h.flow.flow.screen == .gifChoice)
        #expect(h.flow.flow.activeSession == nil)
    }

    @Test func operatorModeAtTheBoothRefusesSessionCommandsAndStaysOpen() {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.router.openOperatorMode(.status)
        for kind in SessionKind.allCases {
            #expect(h.send(.startTestSession(kind)) == .refused(.operatorModeOpen))
        }
        #expect(h.send(.startSession(.collage)) == .refused(.operatorModeOpen))
        #expect(h.router.mode == .operatorMode)
        #expect(h.router.operatorSection == .status)
        #expect(h.flow.flow.activeSession == nil)
        // Queue commands still apply.
        #expect(h.send(.pauseQueue) == .ok)
        #expect(h.flow.queue.isPaused)
    }

    @Test func thePINPadAndSetupGuideRefuseSessionCommands() {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.router.requestOperatorMode()
        #expect(h.send(.startSession(.collage)) == .refused(.pinPadOpen))
        #expect(h.router.mode == .operatorPin)
        h.router.cancelPIN()
        h.router.startOnboarding()
        #expect(h.send(.startTestSession(.photo)) == .refused(.settingUp))
        #expect(h.router.mode == .onboarding)
    }

    @Test func noCameraRefusesSessions() {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.flow.camera.simulateDrop()
        #expect(h.send(.startSession(.collage)) == .refused(.noCamera))
        #expect(h.send(.startTestSession(.gif)) == .refused(.noCamera))
        #expect(h.flow.flow.activeSession == nil)
        #expect(h.host.snapshot().sessionBlocker == .noCamera)
    }

    @Test func aPresetTheEventDoesntOfferIsRefused() {
        let h = HostHarness {
            $0.primarySession = .collage
            $0.extraSessions = [.boomerang]
        }
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        #expect(h.send(.startSession(.single)) == .refused(.presetNotOffered))
        #expect(h.flow.flow.activeSession == nil)
        #expect(h.send(.startSession(.boomerang)) == .ok)
        #expect(h.flow.flow.activePreset == .boomerang)
    }

    @Test func aMessageNeedsTheGuestbook() {
        let h = HostHarness {
            $0.primarySession = .collage
            $0.extraSessions = [.message]
        }
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.flow.preview.isCaptureCardConnected = false
        #expect(h.send(.startSession(.message)) == .refused(.guestbookUnavailable))
        #expect(h.send(.startTestSession(.guestbook)) == .refused(.guestbookUnavailable))
        #expect(h.flow.flow.activeSession == nil)
        h.flow.preview.isCaptureCardConnected = true
        #expect(h.send(.startSession(.message)) == .ok)
        #expect(h.flow.flow.activeSession == .guestbook)
    }

    // MARK: Finish Session

    @Test func finishOnReviewIsTheGuestsDone() async {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.flow.flow.start(.collage)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .review }, limit: .seconds(60)))
        #expect(h.host.snapshot().finishAction == .done)
        #expect(h.host.snapshot().finishBlocker == nil)
        #expect(h.send(.finishSession) == .ok)
        #expect(h.logged.last == "Remote Sam's iPhone: finishSession → ok")
        // One tap: straight to Attract, no Thank you (its 3 s would overrun this limit).
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .attract }, limit: .milliseconds(500)))
        #expect(h.flow.store.composites().count == 1)
        #expect(h.flow.queue.items.count == 1)
    }

    @Test func finishOnGifReviewIsTheGuestsDone() async {
        let h = HostHarness {
            $0.primarySession = .boomerang
            $0.extraSessions = []
        }
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.flow.flow.start(.boomerang)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .gifReview }, limit: .seconds(60)))
        #expect(h.host.snapshot().finishAction == .done)
        #expect(h.send(.finishSession) == .ok)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .attract }, limit: .milliseconds(500)))
        #expect(h.flow.store.gifs().count == 1)
    }

    @Test func finishWithShareOpenClosesShareThenDone() async {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.flow.flow.start(.collage)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .review }, limit: .seconds(60)))
        h.flow.flow.beginGuestHold()
        await h.flow.clock.settle()
        #expect(h.host.snapshot().finishAction == .closeShareThenDone)
        #expect(h.send(.finishSession) == .ok)
        // Share closes (the share UI follows `isGuestHolding`) and Review ends at once.
        #expect(!h.flow.flow.isGuestHolding)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .attract }, limit: .milliseconds(500)))
        #expect(h.flow.store.composites().count == 1)
        #expect(h.flow.queue.items.count == 1)
    }

    @Test func finishWhileRecordingKeepsTheMessage() async {
        let h = HostHarness {
            $0.primarySession = .message
            $0.extraSessions = []
        }
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.flow.flow.start(.message)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .recording(elapsed: 2) }, limit: .seconds(30)))
        #expect(h.host.snapshot().finishAction == .keepMessage)
        #expect(h.send(.finishSession) == .ok)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .playback }, limit: .seconds(5)))
        #expect(h.flow.store.guestbookMessages().count == 1)
        // On Playback, Finish moves on too: the Message is already kept.
        #expect(h.host.snapshot().finishAction == .keepMessage)
        #expect(h.send(.finishSession) == .ok)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .attract }, limit: .milliseconds(500)))
    }

    @Test func finishBeforeReviewCancelsLikeStartOver() async {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.flow.flow.start(.collage)
        #expect(await h.flow.clock.advance(until: {
            if case .countdown = h.flow.flow.screen { return true }
            return false
        }, limit: .seconds(5)))
        #expect(h.host.snapshot().finishAction == .cancel)
        #expect(h.send(.finishSession) == .ok)
        #expect(h.flow.flow.screen == .attract)
        #expect(h.flow.flow.activeSession == nil)
        await h.flow.clock.advance(by: .seconds(30))
        #expect(h.flow.store.composites(includingTests: true).isEmpty)
        #expect(h.flow.queue.items.isEmpty)
        #expect(h.flow.store.eventLog.summary().abandoned == 1)
        // The booth can start again straight away.
        #expect(h.host.snapshot().sessionBlocker == nil)
    }

    @Test func everyScreenBeforeReviewCancels() async {
        // Countdown is covered above; exercise the other capture screens too.
        let h = HostHarness {
            $0.primarySession = .message
            $0.extraSessions = [.stopMotion, .collage]
        }
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let reached: [(SessionPreset, (GuestScreen) -> Bool)] = [
            (.collage, { if case .shotMoment = $0 { return true }; return false }),
            (.message, { if case .getReady = $0 { return true }; return false }),
            (.stopMotion, { if case .gifCountdown = $0 { return true }; return false }),
            (.stopMotion, { if case .gifCapture = $0 { return true }; return false }),
        ]
        for (preset, isScreen) in reached {
            h.flow.flow.start(preset)
            #expect(await h.flow.clock.advance(until: { isScreen(h.flow.flow.screen) }, limit: .seconds(30)))
            #expect(h.host.snapshot().finishAction == .cancel)
            #expect(h.send(.finishSession) == .ok)
            #expect(h.flow.flow.screen == .attract)
            await h.flow.clock.advance(by: .seconds(15))
        }
        #expect(h.flow.store.composites(includingTests: true).isEmpty)
        #expect(h.flow.store.guestbookMessages(includingTests: true).isEmpty)
        #expect(h.flow.store.gifs(includingTests: true).isEmpty)
        #expect(h.flow.queue.items.isEmpty)
    }

    @Test func finishCancelsOnHangOnAndWhileAGuestChooses() async {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.flow.flow.offerPhotoChoice()
        #expect(h.flow.flow.screen == .photoChoice)
        #expect(h.host.snapshot().finishAction == .cancel)
        #expect(h.send(.finishSession) == .ok)
        #expect(h.flow.flow.screen == .attract)

        h.flow.flow.startPhoto()
        await h.flow.clock.advance(by: .milliseconds(500))
        h.flow.camera.simulateDrop()
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .hangOn }, limit: .seconds(10)))
        #expect(h.host.snapshot().finishAction == .cancel)
        #expect(h.send(.finishSession) == .ok)
        #expect(h.flow.flow.activeSession == nil)
        #expect(h.flow.store.composites(includingTests: true).isEmpty)
    }

    @Test func finishWhileMakingThePrintDiscardsTheUnacceptedComposite() async {
        let h = HostHarness { $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.flow.flow.start(.collage)
        #expect(await h.flow.clock.advance(until: {
            h.flow.flow.screen == .makingPrint && h.flow.flow.currentComposite != nil
        }, step: .milliseconds(50), limit: .seconds(30)))
        #expect(h.flow.store.composites().count == 1)
        #expect(h.host.snapshot().finishAction == .cancel)
        #expect(h.send(.finishSession) == .ok)
        await h.flow.clock.advance(by: .seconds(30))
        #expect(h.flow.flow.screen == .attract)
        #expect(h.flow.store.composites(includingTests: true).isEmpty)
        #expect(h.flow.queue.items.isEmpty)
        #expect(h.flow.saved.all.isEmpty)
    }

    @Test func finishAsRecordingStartsKeepsTheMessage() async {
        let h = HostHarness {
            $0.primarySession = .message
            $0.extraSessions = []
        }
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.flow.flow.start(.message)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .recording(elapsed: 0) },
                                           step: .milliseconds(50), limit: .seconds(10)))
        #expect(!h.flow.recorder.isRecording)
        #expect(h.send(.finishSession) == .ok)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .playback }, limit: .seconds(3)))
        #expect(h.flow.store.guestbookMessages().count == 1)
    }

    @Test func finishOnThankYouGoesStraightToAttract() async {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.flow.flow.start(.collage)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .review }, limit: .seconds(60)))
        h.flow.flow.finishReview()
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .thankYou }, limit: .seconds(5)))
        #expect(h.host.snapshot().finishAction == .skipThankYou)
        #expect(h.send(.finishSession) == .ok)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .attract }, limit: .milliseconds(500)))
    }

    @Test func finishIsRefusedWithNothingToFinish() async {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        #expect(h.host.snapshot().finishBlocker == .noSession)
        #expect(h.send(.finishSession) == .refused(.noSession))
        #expect(h.logged.last == "Remote Sam's iPhone: finishSession → refused: No guest Session is running")
        h.flow.camera.simulateDrop()
        await h.flow.clock.advance(by: .seconds(2))
        #expect(h.send(.finishSession) == .refused(.noSession))
    }

    @Test func finishLeavesATestSessionAlone() async {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        #expect(h.send(.startTestSession(.photo)) == .ok)
        await h.flow.clock.advance(by: .seconds(1))
        let screen = h.flow.flow.screen
        #expect(h.host.snapshot().finishBlocker == .testSessionRunning)
        #expect(h.send(.finishSession) == .refused(.testSessionRunning))
        #expect(h.flow.flow.isTestSession)
        #expect(h.flow.flow.screen == screen)
    }

    @Test func finishIsRefusedWhileTheBoothIsInUse() {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.router.openOperatorMode(.status)
        #expect(h.send(.finishSession) == .refused(.operatorModeOpen))
        #expect(h.router.mode == .operatorMode)
        #expect(h.host.snapshot().finishBlocker == .operatorModeOpen)
        h.router.exitOperatorMode()
        h.router.requestOperatorMode()
        #expect(h.send(.finishSession) == .refused(.pinPadOpen))
        #expect(h.router.mode == .operatorPin)
        h.router.cancelPIN()
        h.router.startOnboarding()
        #expect(h.send(.finishSession) == .refused(.settingUp))
        #expect(h.router.mode == .onboarding)
    }

    // MARK: Test Session

    @Test func aRemoteTestSessionStaysOutOfTheGallery() async {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        #expect(h.send(.startTestSession(.photo)) == .ok)
        #expect(h.flow.flow.isTestSession)
        #expect(h.router.mode == .guest)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .review }, limit: .seconds(60)))
        h.flow.flow.finishReview()
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .attract }, limit: .seconds(30)))
        #expect(h.flow.store.composites().isEmpty)
        #expect(h.flow.store.composites(includingTests: true).count == 1)
        #expect(h.host.snapshot().sessionCount == 0)
    }

    @Test func eachTestSessionKindStarts() {
        for kind in SessionKind.allCases {
            let h = HostHarness()
            defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
            #expect(h.send(.startTestSession(kind)) == .ok)
            #expect(h.flow.flow.activeSession == kind)
            #expect(h.flow.flow.isTestSession)
        }
    }

    // MARK: Print Queue

    @Test func pauseAndResumeAreAlwaysAccepted() async {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        #expect(h.send(.pauseQueue) == .ok)
        #expect(h.send(.pauseQueue) == .ok)
        #expect(h.flow.queue.isPaused)
        #expect(h.host.snapshot().queue.isPaused)
        #expect(h.send(.resumeQueue) == .ok)
        #expect(h.send(.resumeQueue) == .ok)
        #expect(!h.flow.queue.isPaused)
        #expect(h.logged == ["pauseQueue", "pauseQueue", "resumeQueue", "resumeQueue"].map { "Remote Sam's iPhone: \($0) → ok" })
    }

    @Test func retryAndCancelFollowTheQueuesRules() async {
        let clock = TestClock()
        let printer = RemoteTestPrinter(clock: clock)
        let queue = PrintQueue(printer: printer, clock: clock)
        let h = HostHarness(queue: queue)
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        printer.failing = true
        let failed = queue.enqueue(h.composite(), copies: 1)
        #expect(await clock.advance(until: { !queue.failedItems.isEmpty }, limit: .seconds(10)))
        let waiting = queue.enqueue(h.composite(), copies: 2)

        #expect(h.send(.retryPrint(waiting.id)) == .refused(.printNotFailed))
        #expect(h.send(.retryPrint(UUID())) == .refused(.printNotFound))
        #expect(h.send(.cancelPrint(UUID())) == .refused(.printNotFound))

        let rows = h.host.snapshot().queue.prints
        #expect(rows.map(\.id) == [failed.id, waiting.id])
        #expect(rows.map(\.position) == [1, 2])
        #expect(rows.map(\.canRetry) == [true, false])
        #expect(rows[1].estimatedWaitSeconds == 3 * PrintQueue.secondsPerSheet)
        #expect(rows[1].copies == 2)

        printer.failing = false
        #expect(h.send(.retryPrint(failed.id)) == .ok)
        await clock.settle()
        #expect(queue.items.first?.status == .printing)
        #expect(h.send(.cancelPrint(failed.id)) == .refused(.printPrinting))
        #expect(h.send(.cancelPrint(waiting.id)) == .ok)
        #expect(queue.items.map(\.id) == [failed.id])
    }

    @Test func clearCancelsEverythingButThePrintAtThePrinter() async {
        let clock = TestClock()
        let printer = RemoteTestPrinter(clock: clock)
        let queue = PrintQueue(printer: printer, clock: clock)
        let h = HostHarness(queue: queue)
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let printing = queue.enqueue(h.composite(), copies: 1)
        await clock.settle()
        _ = queue.enqueue(h.composite(), copies: 1)
        _ = queue.enqueue(h.composite(), copies: 3)
        #expect(queue.items.first?.status == .printing)
        #expect(h.send(.clearQueue) == .ok)
        #expect(queue.items.map(\.id) == [printing.id])
        await clock.advance(by: .seconds(2))
        #expect(queue.items.allSatisfy { $0.status == .done })
        #expect(h.host.snapshot().queue.prints.isEmpty)
    }

    @Test func cancelPrintsCancelsTheChosenOnesAndLeavesTheRest() async {
        let clock = TestClock()
        let printer = RemoteTestPrinter(clock: clock)
        let queue = PrintQueue(printer: printer, clock: clock)
        let h = HostHarness(queue: queue)
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let printing = queue.enqueue(h.composite(), copies: 1)
        await clock.settle()
        let first = queue.enqueue(h.composite(), copies: 1)
        let kept = queue.enqueue(h.composite(), copies: 2)
        let third = queue.enqueue(h.composite(), copies: 1)
        #expect(queue.items.first?.status == .printing)

        // The one at the printer stays; the chosen waiting ones go; the one not chosen stays.
        #expect(h.send(.cancelPrints([printing.id, first.id, third.id])) == .ok)
        #expect(queue.items.map(\.id) == [printing.id, kept.id])
        #expect(h.send(.cancelPrints([printing.id])) == .refused(.printPrinting))
        #expect(h.send(.cancelPrints([UUID(), first.id])) == .refused(.printNotFound))
        #expect(queue.items.map(\.id) == [printing.id, kept.id])
    }

    // MARK: Snapshot

    @Test func theSnapshotDescribesTheBooth() async {
        let h = HostHarness {
            $0.name = "Jess's 30th"
            $0.primarySession = .collage
            $0.extraSessions = [.single, .boomerang]
        }
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        var snapshot = h.host.snapshot()
        #expect(snapshot.boothName == "Booth A")
        #expect(snapshot.appVersion == "1.0 (1)")
        #expect(snapshot.eventName == "Jess's 30th")
        #expect(snapshot.offeredPresets == [.collage, .single, .boomerang])
        #expect(snapshot.mode == .guest)
        #expect(snapshot.now == .init(screen: "attract", session: nil, preset: nil, isTest: false, shot: 0))
        #expect(snapshot.sessionBlocker == nil)
        #expect(snapshot.level == .green)
        #expect(snapshot.reason == nil)

        h.flow.flow.startPhoto(style: .single)
        await h.flow.clock.advance(by: .seconds(1))
        snapshot = h.host.snapshot()
        #expect(snapshot.now.session == .photo)
        #expect(snapshot.now.preset == .single)
        #expect(snapshot.now.shot == 1)
        #expect(snapshot.sessionBlocker == .sessionInProgress)
        #expect(snapshot.sessionCount == 1)

        h.router.openOperatorMode()
        #expect(h.host.snapshot().mode == .operatorMode)
    }

    @Test func theSnapshotCarriesTheStatusLightAndRespectsPrintingOff() {
        let flow = FlowHarness { $0.printingEnabled = false }
        defer { try? FileManager.default.removeItem(at: flow.store.rootURL) }
        let router = KioskRouter(flow: flow.flow, store: flow.store, clock: flow.clock)
        var health = DeviceHealth(printerStatus: .offline)
        let host = RemoteHost(router: router, flow: flow.flow, queue: flow.queue, store: flow.store, health: { health })
        // Printing is off, so an offline printer doesn't need the Operator.
        #expect(host.snapshot().level == .green)
        health.camera = .gone
        let snapshot = host.snapshot()
        #expect(snapshot.level == .red)
        #expect(snapshot.reason == "No camera is available")
        #expect(snapshot.health.camera == .gone)
    }
}

@MainActor
struct RemoteProtocolTests {
    private func sampleSnapshot() -> BoothSnapshot {
        let composite = Composite(layoutPreset: .heroAndTwo, fileURL: URL(fileURLWithPath: "/tmp/a.jpg"))
        let health = DeviceHealth(takenAt: Date(timeIntervalSince1970: 1_700_000_000), camera: .reconnecting,
                                  cameraUnavailableSince: Date(timeIntervalSince1970: 1_699_999_990),
                                  cameraBatteryPercent: 40, mainCameraConnection: .gone, cameraModel: "ILCE-7M4",
                                  previewSource: .usbLiveView, printerStatus: .outOfPaper,
                                  paperRemaining: 0, inkRemaining: 0.5, printQueueFailing: true, printQueuePending: 2,
                                  printQueuePaused: true, storageError: "Disk full", deviceStorageFreeBytes: 1_000,
                                  deviceStorageTotalBytes: 2_000, deviceBatteryLevel: 0.3, deviceCharging: true)
        return BoothSnapshot(
            boothName: "Booth A", appVersion: "1.0 (1)", eventName: "Jess's 30th",
            offeredPresets: [.collage, .message], sessionCount: 12, printingEnabled: true,
            health: health, level: .red, reason: "Printer is out of paper", mode: .operatorMode,
            now: .init(screen: "countdown", session: .photo, preset: .collage, isTest: true, shot: 2),
            queue: .init(isPaused: true, prints: [
                .init(id: UUID(), status: .failed(reason: "Jam"), copies: 2, position: 1, estimatedWaitSeconds: 90,
                      sessionAt: composite.createdAt, label: composite.layoutName, isTest: false, sentToPrinter: true,
                      canRetry: true, canCancel: true, compositeID: composite.id),
                .init(id: UUID(), status: .waiting, copies: 1, position: 2, estimatedWaitSeconds: 135,
                      sessionAt: composite.createdAt, label: "Single", isTest: true, sentToPrinter: false,
                      canRetry: false, canCancel: true),
            ]),
            sessionBlocker: .operatorModeOpen)
    }

    @Test func deviceHealthRoundTrips() throws {
        let health = sampleSnapshot().health
        let decoded = try JSONDecoder().decode(DeviceHealth.self, from: JSONEncoder().encode(health))
        #expect(decoded == health)
    }

    @Test func healthFromABoothWithoutTheNewerFieldsStillDecodes() throws {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sampleSnapshot().health)) as! [String: Any]
        json["mainCameraConnection"] = nil
        json["cameraModel"] = nil
        let decoded = try JSONDecoder().decode(DeviceHealth.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.mainCameraConnection == nil && decoded.cameraModel == nil)
        #expect(decoded.cameraBatteryPercent == 40)
    }

    @Test func aPrintRowFromABoothWithoutCompositeIDsStillDecodes() throws {
        var row = sampleSnapshot().queue.prints[0]
        row.compositeID = UUID()
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(row)) as! [String: Any]
        json["compositeID"] = nil
        let decoded = try JSONDecoder().decode(BoothSnapshot.PrintRow.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.compositeID == nil)
        #expect(decoded.id == row.id)
    }

    @Test func theSnapshotRoundTrips() throws {
        let message = BoothToRemote.snapshot(sampleSnapshot())
        let data = try RemoteWire.encode(message)
        guard case .message(let decoded) = RemoteWire.decode(BoothToRemote.self, from: data) else {
            Issue.record("Didn't decode")
            return
        }
        #expect(decoded == message)
    }

    @Test func everyCommandRoundTrips() throws {
        let commands: [RemoteCommand] = [.startSession(.boomerang), .startTestSession(.guestbook), .pauseQueue, .resumeQueue,
                                         .retryPrint(UUID()), .cancelPrint(UUID()), .cancelPrints([UUID(), UUID()]), .clearQueue, .finishSession,
                                         .armScare, .disarmScare]
        for command in commands {
            let message = RemoteToBooth.command(RemoteRequest(command: command))
            guard case .message(let decoded) = RemoteWire.decode(RemoteToBooth.self, from: try RemoteWire.encode(message)) else {
                Issue.record("Didn't decode \(command)")
                continue
            }
            #expect(decoded == message)
        }
        let reply = BoothToRemote.reply(RemoteReply(requestID: UUID(), result: .refused(.noCamera)))
        guard case .message(let decoded) = RemoteWire.decode(BoothToRemote.self, from: try RemoteWire.encode(reply)) else {
            Issue.record("Didn't decode the reply")
            return
        }
        #expect(decoded == reply)
    }

    @Test func anotherProtocolVersionIsReportedNotMisread() throws {
        var json = try JSONSerialization.jsonObject(with: RemoteWire.encode(BoothToRemote.snapshot(sampleSnapshot()))) as! [String: Any]
        json["v"] = 999
        let data = try JSONSerialization.data(withJSONObject: json)
        guard case .unsupportedVersion(let version) = RemoteWire.decode(BoothToRemote.self, from: data) else {
            Issue.record("Expected an unsupported version")
            return
        }
        #expect(version == 999)
        // A future booth with an unknown shape, also on a new version.
        let next = RemoteProtocol.version + 1
        let future = Data(#"{"v":\#(next),"body":{"somethingNew":{}}}"#.utf8)
        guard case .unsupportedVersion(next) = RemoteWire.decode(BoothToRemote.self, from: future) else {
            Issue.record("Expected version \(next) to be reported")
            return
        }
    }

    @Test func garbageIsMalformed() {
        for bytes in [Data("not json".utf8), Data(), Data(#"{"v":\#(RemoteProtocol.version),"body":{"nope":1}}"#.utf8), Data(#"{"body":{}}"#.utf8)] {
            guard case .malformed = RemoteWire.decode(RemoteToBooth.self, from: bytes) else {
                Issue.record("Expected malformed for \(String(decoding: bytes, as: UTF8.self))")
                continue
            }
        }
    }

    @Test func anUnknownRefusalStillHasItsMessage() throws {
        let data = Data(#"{"code":"somethingNew","message":"The booth is busy"}"#.utf8)
        let refusal = try JSONDecoder().decode(RemoteRefusal.self, from: data)
        #expect(refusal.kind == nil)
        #expect(refusal.message == "The booth is busy")
    }
}

// MARK: - Gallery

/// Whether the caller runs on the main thread (a synchronous check, so async code can call it).
private func onMainThread() -> Bool { Thread.isMainThread }

/// Which threads a thumbnailer ran on.
private final class ThreadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []
    func record(_ onMain: Bool) { lock.withLock { values.append(onMain) } }
    var onMain: [Bool] { lock.withLock { values } }
}

@MainActor
private extension HostHarness {
    func media(_ query: RemoteMediaQuery) async -> RemoteMediaResult {
        await host.media(RemoteMediaRequest(query: query), from: "Sam's iPhone").result
    }

    func page(_ page: Int, size: Int) async -> RemoteMediaPage? {
        guard case .page(let listed) = await media(.listMedia(page: page, pageSize: size)) else { return nil }
        return listed
    }

    @discardableResult
    func saveComposite(size: CGSize = CGSize(width: 300, height: 200), isTest: Bool = false) throws -> Composite {
        try flow.store.saveComposite(jpegData: PartyScene.shotJPEG(size: size, variant: 3), layout: flow.store.singleLayout, isTest: isTest)
    }

    @discardableResult
    func saveGif(size: CGSize = CGSize(width: 120, height: 120), frames: Int = 3, isTest: Bool = false) throws -> Gif {
        let images = (0..<frames).compactMap { PartyScene.image(size: size, time: Double($0) * 0.3, lit: true, variant: 5)?.cgImage }
        let data = try #require(GifEncoder.encode(images, style: .stopMotion))
        return try flow.store.saveGif(data: data, style: .stopMotion, isTest: isTest)
    }

    @discardableResult
    func saveMessage(isTest: Bool = false) throws -> GuestbookMessage {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
        return try flow.store.importGuestbookMessage(GuestbookMessage(fileURL: missing, duration: 8, isTest: isTest))
    }
}

/// The pixel size of a JPEG.
private func pixelSize(_ jpeg: Data) -> CGSize? {
    UIImage(data: jpeg).map { CGSize(width: $0.size.width * $0.scale, height: $0.size.height * $0.scale) }
}

/// Serialized: the Protected Event test unlocks `SealedMediaCache.shared`, which is process-wide.
@Suite(.serialized)
@MainActor
struct RemoteGalleryHostTests {
    @Test func theListingPagesNewestFirstWithATotal() async throws {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let first = try h.saveComposite()
        let gif = try h.saveGif()
        let message = try h.saveMessage()
        let second = try h.saveComposite()
        let secondGif = try h.saveGif()
        let third = try h.saveComposite()
        let newestFirst = [third.id, secondGif.id, second.id, message.id, gif.id, first.id]

        let page0 = try #require(await h.page(0, size: 4))
        #expect(page0.total == 6)
        #expect(page0.items.map(\.id) == Array(newestFirst.prefix(4)))
        let page1 = try #require(await h.page(1, size: 4))
        #expect(page1.total == 6)
        #expect(page1.items.map(\.id) == Array(newestFirst.suffix(2)))
        let past = try #require(await h.page(5, size: 4))
        #expect(past.items.isEmpty && past.total == 6)
        // A silly page size is clamped, not trusted.
        let all = try #require(await h.page(0, size: 10_000))
        #expect(all.pageSize == RemoteHost.maxPageSize && all.items.count == 6)
        #expect(try #require(await h.page(-3, size: 0)).items.map(\.id) == [third.id])

        let items = Dictionary(uniqueKeysWithValues: all.items.map { ($0.id, $0) })
        let composite = try #require(items[first.id])
        #expect(composite.kind == .composite && composite.layoutName == first.layoutName)
        #expect(composite.canFetchFullSize && composite.canReprint)
        #expect(composite.createdAt == first.createdAt)
        let listedGif = try #require(items[gif.id])
        #expect(listedGif.kind == .gif && listedGif.canFetchFullSize && !listedGif.canReprint && listedGif.layoutName == nil)
        let listedMessage = try #require(items[message.id])
        #expect(listedMessage.kind == .message && !listedMessage.canFetchFullSize && !listedMessage.canReprint)
        #expect(listedMessage.createdAt == message.recordedAt)
        #expect(h.logged.contains("Remote Sam's iPhone: listMedia(page 0, 4 per page) → 4 of 6"))
    }

    @Test func aDeletedItemLeavesTheListingAndItsThumbnail() async throws {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let kept = try h.saveComposite()
        let deleted = try h.saveComposite()
        #expect(try #require(await h.page(0, size: 30)).items.map(\.id) == [deleted.id, kept.id])
        h.flow.store.deleteComposite(deleted)
        #expect(await h.media(.thumbnail(id: deleted.id)) == .notFound)
        let page = try #require(await h.page(0, size: 30))
        #expect(page.items.map(\.id) == [kept.id] && page.total == 1)
        // One saved after the last listing is still found.
        let added = try h.saveComposite()
        guard case .thumbnail = await h.media(.thumbnail(id: added.id)) else {
            Issue.record("No thumbnail for an item saved after the listing")
            return
        }
    }

    @Test func testSessionsNeverAppear() async throws {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let kept = try h.saveComposite()
        let testComposite = try h.saveComposite(isTest: true)
        let testGif = try h.saveGif(isTest: true)
        try h.saveMessage(isTest: true)
        let page = try #require(await h.page(0, size: 30))
        #expect(page.items.map(\.id) == [kept.id])
        #expect(page.total == 1)
        #expect(await h.media(.thumbnail(id: testComposite.id)) == .notFound)
        #expect(await h.media(.thumbnail(id: testGif.id)) == .notFound)
        #expect(await h.media(.thumbnail(id: UUID())) == .notFound)
    }

    @Test func aQueuedPrintShowsItsCompositeEvenATestSessions() async throws {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.flow.queue.pause()
        let kept = try h.saveComposite()
        let test = try h.saveComposite(isTest: true)
        _ = h.flow.queue.enqueue(kept, copies: 1)
        let testPrint = h.flow.queue.enqueue(test, copies: 1)

        // Paused or not, each row names the Composite it prints.
        #expect(h.host.snapshot().queue.prints.map(\.compositeID) == [kept.id, test.id])
        for id in [kept.id, test.id] {
            guard case .thumbnail = await h.media(.thumbnail(id: id)) else {
                Issue.record("No thumbnail for a queued Print's Composite \(id)")
                continue
            }
        }
        // Out of the queue, a Test Session's Composite is hidden again, as in the Gallery.
        #expect(h.send(.cancelPrint(testPrint.id)) == .ok)
        #expect(await h.media(.thumbnail(id: test.id)) == .notFound)
        #expect(h.host.snapshot().queue.prints.map(\.compositeID) == [kept.id])
    }

    @Test func aQueuedPrintHasALargePreviewThatFitsInOneFrame() async throws {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        h.flow.queue.pause()
        let composite = try h.saveComposite(size: CGSize(width: 6000, height: 4000))
        let test = try h.saveComposite(isTest: true)
        let notQueued = try h.saveComposite()
        _ = h.flow.queue.enqueue(composite, copies: 1)
        let testPrint = h.flow.queue.enqueue(test, copies: 1)

        let reply = await h.host.media(RemoteMediaRequest(query: .printPreview(id: composite.id)))
        guard case .thumbnail(let jpeg) = reply.result else {
            Issue.record("No preview: \(reply.result)")
            return
        }
        let size = try #require(pixelSize(jpeg))
        #expect(max(size.width, size.height) == CGFloat(RemotePrintPreview.longEdge))
        #expect(jpeg.count <= RemotePrintPreview.maxBytes)
        #expect(try RemoteWire.encode(BoothToRemote.media(reply)).count < RemoteChannel.maxFrameLength)
        // A Test Session's queued Composite too; never one that isn't in the queue.
        guard case .thumbnail = await h.media(.printPreview(id: test.id)) else {
            Issue.record("No preview for a queued Test Session Composite")
            return
        }
        #expect(await h.media(.printPreview(id: notQueued.id)) == .notFound)
        #expect(h.send(.cancelPrint(testPrint.id)) == .ok)
        #expect(await h.media(.printPreview(id: test.id)) == .notFound)
    }

    @Test func aThumbnailOfALargeCompositeOrGIFStaysFarUnderTheFrameCap() async throws {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let composite = try h.saveComposite(size: CGSize(width: 6000, height: 4000))
        let gif = try h.saveGif(size: CGSize(width: 1600, height: 1600), frames: 6)
        for id in [composite.id, gif.id] {
            let reply = await h.host.media(RemoteMediaRequest(query: .thumbnail(id: id)))
            guard case .thumbnail(let jpeg) = reply.result else {
                Issue.record("No thumbnail for \(id): \(reply.result)")
                continue
            }
            let size = try #require(pixelSize(jpeg))
            #expect(max(size.width, size.height) <= CGFloat(RemoteMediaThumbnail.longEdge))
            #expect(max(size.width, size.height) >= CGFloat(RemoteMediaThumbnail.longEdge) - 1)
            #expect(jpeg.count <= RemoteMediaThumbnail.maxBytes)
            // The whole frame, base64 and envelope included.
            let frame = try RemoteWire.encode(BoothToRemote.media(reply))
            #expect(frame.count < RemoteChannel.maxFrameLength)
        }
        // A Message whose movie can't be read has no poster frame.
        let message = try h.saveMessage()
        #expect(await h.media(.thumbnail(id: message.id)) == .notFound)
    }

    @Test func aMessageGetsAPosterFrame() async throws {
        let movie = try await ReelRenderTests.makeMessage(seconds: 1, size: CGSize(width: 640, height: 360))
        defer { try? FileManager.default.removeItem(at: movie) }
        let jpeg = try #require(await RemoteThumbnails.jpeg(for: .init(url: movie, kind: .message, duration: 1)))
        let size = try #require(pixelSize(jpeg))
        #expect(size.width == CGFloat(RemoteMediaThumbnail.longEdge))
    }

    @Test func aLockedProtectedEventAnswersLocked() async throws {
        let (flow, _) = try await ProtectedEventTests.protectedHarness()
        let h = HostHarness(flow: flow)
        defer {
            h.flow.store.lock()
            try? FileManager.default.removeItem(at: h.flow.store.rootURL)
        }
        let composite = try h.saveComposite()
        #expect(h.flow.store.vaultState == .locked)
        #expect(await h.media(.listMedia(page: 0, pageSize: 30)) == .locked)
        #expect(await h.media(.thumbnail(id: composite.id)) == .locked)
        #expect(h.logged.last == "Remote Sam's iPhone: listMedia(page 0, 30 per page) → locked")

        // Unlocked at the booth, it lists and serves thumbnails; locked again, it stops.
        try await h.flow.store.unlock(password: ProtectedEventTests.password)
        #expect(try #require(await h.page(0, size: 30)).items.map(\.id) == [composite.id])
        guard case .thumbnail = await h.media(.thumbnail(id: composite.id)) else {
            Issue.record("No thumbnail once unlocked")
            return
        }
        h.flow.store.lock()
        #expect(await h.media(.listMedia(page: 0, pageSize: 30)) == .locked)
    }

    @Test func requestsAreAnsweredDuringASessionAndChangeNothing() async throws {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let composite = try h.saveComposite()
        h.flow.flow.startPhoto()
        await h.flow.clock.advance(by: .seconds(1))
        let screen = h.flow.flow.screen
        let before = h.host.snapshot()
        #expect(try #require(await h.page(0, size: 30)).items.map(\.id) == [composite.id])
        guard case .thumbnail = await h.media(.thumbnail(id: composite.id)) else {
            Issue.record("No thumbnail during a Session")
            return
        }
        #expect(h.flow.flow.screen == screen)
        #expect(h.flow.flow.activeSession == .photo)
        // Health is stamped with the time it was read; everything else is unchanged.
        var after = h.host.snapshot()
        after.health = before.health
        #expect(after == before)
    }

    @Test func theBoothBuildsNoThumbnailOnTheMainActor() async throws {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let composite = try h.saveComposite(size: CGSize(width: 3000, height: 2000))
        let gif = try h.saveGif()
        let probe = ThreadProbe()
        h.host.thumbnailer = { source, _, _ in
            probe.record(onMainThread())
            let jpeg = await RemoteThumbnails.jpeg(for: source)
            probe.record(onMainThread())
            return jpeg
        }
        for id in [composite.id, gif.id] {
            guard case .thumbnail = await h.media(.thumbnail(id: id)) else {
                Issue.record("No thumbnail for \(id)")
                continue
            }
        }
        #expect(probe.onMain == [false, false, false, false])
    }

    // MARK: Wire

    @Test func galleryMessagesRoundTrip() throws {
        let item = RemoteMediaItem(id: UUID(), kind: .composite, createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                                   layoutName: "Photo strip", canFetchFullSize: true, canReprint: true)
        let requests: [RemoteToBooth] = [.media(RemoteMediaRequest(query: .listMedia(page: 2, pageSize: 30))),
                                         .media(RemoteMediaRequest(query: .thumbnail(id: UUID()))),
                                         .media(RemoteMediaRequest(query: .printPreview(id: UUID())))]
        for message in requests {
            guard case .message(let decoded) = RemoteWire.decode(RemoteToBooth.self, from: try RemoteWire.encode(message)) else {
                Issue.record("Didn't decode \(message)")
                continue
            }
            #expect(decoded == message)
        }
        let results: [RemoteMediaResult] = [.page(RemoteMediaPage(page: 2, pageSize: 30, items: [item], total: 61)),
                                            .thumbnail(Data([0xFF, 0xD8, 0xFF])), .locked, .notFound]
        for result in results {
            let message = BoothToRemote.media(RemoteMediaReply(requestID: UUID(), result: result))
            guard case .message(let decoded) = RemoteWire.decode(BoothToRemote.self, from: try RemoteWire.encode(message)) else {
                Issue.record("Didn't decode \(result)")
                continue
            }
            #expect(decoded == message)
        }
    }

    @Test func olderDevicesReportAMismatch() throws {
        #expect(RemoteProtocol.version == 14)
        // A v2 to v13 booth's snapshot reaches this phone, and an older phone's command reaches this booth.
        for old in [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13] {
            let fromOldBooth = Data(#"{"v":\#(old),"body":{"snapshot":{}}}"#.utf8)
            guard case .unsupportedVersion(old) = RemoteWire.decode(BoothToRemote.self, from: fromOldBooth) else {
                Issue.record("A v14 phone misread a v\(old) booth")
                continue
            }
            let fromOldPhone = Data(#"{"v":\#(old),"body":{"command":{"id":"\#(UUID().uuidString)","command":{"pauseQueue":{}}}}}"#.utf8)
            guard case .unsupportedVersion(old) = RemoteWire.decode(RemoteToBooth.self, from: fromOldPhone) else {
                Issue.record("A v14 booth misread a v\(old) phone")
                continue
            }
        }
        // A newer phone's Scare the next one, Unlock or Delete everywhere reaches a v5 booth (which would
        // drop an arm it can't decode), and a newer booth's reply a v5 phone: both report the mismatch instead.
        let setup = RemoteEventSetupChange(eventID: UUID(), base: Event(name: "A").remoteSetupForTests,
                                           edited: Event(name: "B").remoteSetupForTests)
        for command in [RemoteCommand.armScare, .disarmScare, .unlockEvent(password: RemotePassword("pw")), .deleteEverywhere(mediaID: UUID()),
                        .updateEventSetup(setup), .takePhoto] {
            let sent = try RemoteWire.encode(RemoteToBooth.command(RemoteRequest(command: command)))
            guard case .unsupportedVersion(RemoteProtocol.version) = RemoteWire.decode(RemoteToBooth.self, from: sent, version: 5) else {
                Issue.record("A v5 booth misread a v\(RemoteProtocol.version) \(command.logDescription)")
                return
            }
        }
        let reply = try RemoteWire.encode(BoothToRemote.reply(RemoteReply(requestID: UUID(), result: .refused(.scareOff))))
        guard case .unsupportedVersion(RemoteProtocol.version) = RemoteWire.decode(BoothToRemote.self, from: reply, version: 5) else {
            Issue.record("A v5 phone misread a newer booth")
            return
        }
        // The phone shows it as "Update the app on both devices".
        #expect(BoothLink.Problem.updateApp.title == "Update the app on both devices")
    }
}

// MARK: - Full-size fetch

/// `count` random bytes, so a reassembled file can't match by accident.
func randomMediaBytes(_ count: Int) -> Data {
    var generator = SystemRandomNumberGenerator()
    var data = Data(capacity: count + 8)
    while data.count < count {
        var value: UInt64 = generator.next()
        withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
    }
    return Data(data.prefix(count))
}

@MainActor
private extension HostHarness {
    /// Every chunk of an item's full-size file, asked for one at a time as the Remote does.
    func fetchAll(_ id: UUID, chunkLength: Int = RemoteMediaChunk.maxLength) async -> (data: Data, chunks: [RemoteMediaChunk])? {
        var data = Data()
        var chunks: [RemoteMediaChunk] = []
        repeat {
            guard case .chunk(let chunk) = await media(.fetchMedia(id: id, offset: data.count, length: chunkLength)) else { return nil }
            chunks.append(chunk)
            data.append(chunk.data)
        } while data.count < (chunks.last?.total ?? 0)
        return (data, chunks)
    }
}

extension RemoteGalleryHostTests {
    @Test func a3MBCompositeIsServedInChunksUnderTheFrameCap() async throws {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let bytes = randomMediaBytes(3 << 20)
        let composite = try h.flow.store.saveComposite(jpegData: bytes, layout: h.flow.store.singleLayout)
        let probe = ThreadProbe()
        h.host.sliceReader = { url, offset, length in
            probe.record(onMainThread())
            return RemoteMediaFiles.slice(of: url, offset: offset, length: length)
        }
        // Asking for more than a chunk gets a chunk.
        let first = await h.host.media(RemoteMediaRequest(query: .fetchMedia(id: composite.id, offset: 0, length: 50 << 20)),
                                       from: "Sam's iPhone")
        guard case .chunk(let chunk) = first.result else {
            Issue.record("No chunk: \(first.result)")
            return
        }
        #expect(chunk.total == bytes.count && chunk.offset == 0)
        #expect(chunk.data.count == RemoteMediaChunk.maxLength)
        #expect(chunk.contentType == "image/jpeg")
        // The whole frame, base64 and envelope included.
        #expect(try RemoteWire.encode(BoothToRemote.media(first)).count < RemoteChannel.maxFrameLength)

        let fetched = try #require(await h.fetchAll(composite.id))
        #expect(fetched.data == bytes)
        #expect(fetched.chunks.map(\.offset) == [0, 1 << 20, 2 << 20])
        // Every slice was read off the main actor.
        #expect(probe.onMain == [false, false, false, false])
        // Only a download's first chunk is logged.
        let prefix = "Remote Sam's iPhone: fetchMedia(\(composite.id.uuidString.prefix(8)), "
        #expect(h.logged == [prefix + "\(50 << 20) bytes at 0) → \(bytes.count) bytes in all",
                             prefix + "\(RemoteMediaChunk.maxLength) bytes at 0) → \(bytes.count) bytes in all"])
    }

    @Test func aGIFIsServedAsAGIF() async throws {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let gif = try h.saveGif()
        let fetched = try #require(await h.fetchAll(gif.id))
        #expect(fetched.data == (try Data(contentsOf: gif.fileURL)))
        #expect(fetched.chunks.map(\.contentType) == ["image/gif"])
    }

    @Test func aSlicePastTheEndIsRefused() async throws {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let bytes = randomMediaBytes(1000)
        let composite = try h.flow.store.saveComposite(jpegData: bytes, layout: h.flow.store.singleLayout)
        // The last slice is short.
        guard case .chunk(let tail) = await h.media(.fetchMedia(id: composite.id, offset: 900, length: 500)) else {
            Issue.record("No tail chunk")
            return
        }
        #expect(tail.data == bytes.suffix(100) && tail.total == 1000 && tail.offset == 900)
        for (offset, length) in [(1000, 10), (5000, 10), (-1, 10), (0, 0), (0, -5)] {
            #expect(await h.media(.fetchMedia(id: composite.id, offset: offset, length: length)) == .refused(.outOfRange),
                    "offset \(offset), length \(length)")
        }
        #expect(h.logged.last == "Remote Sam's iPhone: fetchMedia(\(composite.id.uuidString.prefix(8)), -5 bytes at 0) → refused: That part of the file doesn't exist")
    }

    @Test func aGuestbookMessageIsRefusedAsNoFullSize() async throws {
        let movie = try await ReelRenderTests.makeMessage(seconds: 1, size: CGSize(width: 320, height: 180))
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let message = try h.flow.store.importGuestbookMessage(GuestbookMessage(fileURL: movie, duration: 1))
        #expect(FileManager.default.fileExists(atPath: message.fileURL.path))
        let result = await h.media(.fetchMedia(id: message.id, offset: 0, length: RemoteMediaChunk.maxLength))
        #expect(result == .refused(.noFullSize))
        guard case .refused(let refusal) = result else { return }
        #expect(refusal.kind == .noFullSize && refusal.message == "Get this one at the iPad")
    }

    @Test func aDeletedOrUnknownIDAnswersNotFound() async throws {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let deleted = try h.saveComposite()
        let testComposite = try h.saveComposite(isTest: true)
        #expect(try #require(await h.page(0, size: 30)).items.map(\.id) == [deleted.id])
        guard case .chunk = await h.media(.fetchMedia(id: deleted.id, offset: 0, length: 1000)) else {
            Issue.record("No chunk before deleting")
            return
        }
        h.flow.store.deleteComposite(deleted)
        // Still in the last listing, but its file is gone.
        #expect(await h.media(.fetchMedia(id: deleted.id, offset: 0, length: 1000)) == .notFound)
        #expect(await h.media(.fetchMedia(id: testComposite.id, offset: 0, length: 1000)) == .notFound)
        #expect(await h.media(.fetchMedia(id: UUID(), offset: 0, length: 1000)) == .notFound)
    }

    @Test func aProtectedEventServesFullSizeOnlyUnlockedAndLeavesNoPlaintext() async throws {
        let (flow, _) = try await ProtectedEventTests.protectedHarness()
        let h = HostHarness(flow: flow)
        let store = h.flow.store
        defer {
            store.lock()
            store.clearSessionScratch()
            try? FileManager.default.removeItem(at: store.rootURL)
        }
        let bytes = randomMediaBytes(3 << 20)
        let composite = try store.saveComposite(jpegData: bytes, layout: store.singleLayout)
        // The Session's own plaintext copy goes when the Session ends.
        store.clearSessionScratch()
        #expect(store.vaultState == .locked)
        #expect(await h.media(.fetchMedia(id: composite.id, offset: 0, length: RemoteMediaChunk.maxLength)) == .locked)

        try await store.unlock(password: ProtectedEventTests.password)
        #expect(try #require(await h.page(0, size: 30)).items.map(\.id) == [composite.id])
        let fetched = try #require(await h.fetchAll(composite.id))
        #expect(fetched.data == bytes)
        // Serving only read: the Event folder holds nothing but sealed media.
        #expect(plaintextFiles(containing: bytes, under: store.eventDirectory).isEmpty)
        let media = try FileManager.default.contentsOfDirectory(at: store.eventDirectory.appendingPathComponent("Composites"),
                                                                 includingPropertiesForKeys: nil)
        #expect(media.map(\.pathExtension) == [SealedFile.fileExtension])

        store.lock()
        #expect(await h.media(.fetchMedia(id: composite.id, offset: 1 << 20, length: RemoteMediaChunk.maxLength)) == .locked)
        // Nothing readable is left anywhere the booth writes.
        for folder in [store.rootURL, store.unlockedRootURL, store.sessionScratchURL] {
            #expect(plaintextFiles(containing: bytes, under: folder).isEmpty, "\(folder.path)")
        }
    }

    @Test func fullSizeMessagesRoundTrip() throws {
        let request = RemoteToBooth.media(RemoteMediaRequest(query: .fetchMedia(id: UUID(), offset: 1 << 20, length: 1 << 20)))
        guard case .message(let decoded) = RemoteWire.decode(RemoteToBooth.self, from: try RemoteWire.encode(request)) else {
            Issue.record("Didn't decode \(request)")
            return
        }
        #expect(decoded == request)
        let results: [RemoteMediaResult] = [.chunk(RemoteMediaChunk(total: 3, offset: 1, data: Data([1, 2]), contentType: "image/gif")),
                                            .refused(.noFullSize), .refused(.outOfRange)]
        for result in results {
            let message = BoothToRemote.media(RemoteMediaReply(requestID: UUID(), result: result))
            guard case .message(let decoded) = RemoteWire.decode(BoothToRemote.self, from: try RemoteWire.encode(message)) else {
                Issue.record("Didn't decode \(result)")
                continue
            }
            #expect(decoded == message)
        }
    }
}

/// Files under `folder` that hold any 4 KB run of `plaintext`.
private func plaintextFiles(containing plaintext: Data, under folder: URL) -> [URL] {
    let samples = stride(from: 0, to: plaintext.count - 4096, by: 512 << 10).map { plaintext.subdata(in: $0..<$0 + 4096) }
    let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])?
        .compactMap { $0 as? URL } ?? []
    return files.filter { url in
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let data = try? Data(contentsOf: url) else { return false }
        return samples.contains { data.range(of: $0) != nil }
    }
}

// MARK: - Reprint and Delete everywhere

/// Serialized: the Protected Event test unlocks `SealedMediaCache.shared`, which is process-wide.
@Suite(.serialized)
@MainActor
struct RemoteReprintAndDeleteTests {
    private func cleanUp(_ h: HostHarness) {
        try? FileManager.default.removeItem(at: h.flow.store.rootURL)
    }

    private func remoteEntries(_ h: HostHarness, _ kind: EventLogEntry.Kind) -> [EventLogEntry] {
        h.flow.store.eventLog.entries().filter { $0.kind == kind }
    }

    // MARK: Reprint

    @Test func reprintQueuesAPrintOfTheComposite() throws {
        let h = HostHarness()
        defer { cleanUp(h) }
        h.flow.printer.status = .offline
        let composite = try h.saveComposite()
        #expect(h.send(.reprint(mediaID: composite.id, copies: 2)) == .ok)
        let print = try #require(h.flow.queue.items.last)
        #expect(print.composite.id == composite.id)
        #expect(print.copies == 2)
        // The Remote shows it in the dashboard's queue.
        #expect(h.host.snapshot().queue.prints.map(\.id) == [print.id])
        #expect(h.logged.last == "Remote Sam's iPhone: reprint(\(composite.id.uuidString.prefix(8)), 2 copies) → ok")
        let logged = try #require(remoteEntries(h, .remoteReprint).first)
        #expect(logged.detail == "Sam's iPhone: \(composite.id.uuidString), 2 copies")
    }

    @Test func reprintIsRefusedForAGifAMessageOrAnUnknownItem() throws {
        let h = HostHarness()
        defer { cleanUp(h) }
        let gif = try h.saveGif()
        let message = try h.saveMessage()
        let test = try h.saveComposite(isTest: true)
        #expect(h.send(.reprint(mediaID: gif.id, copies: 1)) == .refused(.notReprintable))
        #expect(h.send(.reprint(mediaID: message.id, copies: 1)) == .refused(.notReprintable))
        #expect(h.send(.reprint(mediaID: UUID(), copies: 1)) == .refused(.itemNotFound))
        // A Test Session never appears in the Gallery.
        #expect(h.send(.reprint(mediaID: test.id, copies: 1)) == .refused(.itemNotFound))
        let composite = try h.saveComposite()
        for copies in [0, 5, -1] {
            #expect(h.send(.reprint(mediaID: composite.id, copies: copies)) == .refused(.badCopies))
        }
        #expect(h.flow.queue.items.isEmpty)
        #expect(remoteEntries(h, .remoteReprint).isEmpty)
    }

    @Test func reprintIsRefusedWithPrintingOff() throws {
        let h = HostHarness { $0.printingEnabled = false }
        defer { cleanUp(h) }
        let composite = try h.saveComposite()
        #expect(h.send(.reprint(mediaID: composite.id, copies: 1)) == .refused(.printingOff))
        #expect(h.flow.queue.items.isEmpty)
    }

    @Test func reprintIsRefusedMidSessionAndWithOperatorModeOpen() async throws {
        let h = HostHarness()
        defer { cleanUp(h) }
        let composite = try h.saveComposite()
        h.router.openOperatorMode(.status)
        #expect(h.send(.reprint(mediaID: composite.id, copies: 1)) == .refused(.operatorModeOpen))
        #expect(h.router.mode == .operatorMode)
        h.router.exitOperatorMode()
        h.flow.flow.startPhoto()
        await h.flow.clock.advance(by: .seconds(1))
        #expect(h.send(.reprint(mediaID: composite.id, copies: 1)) == .refused(.sessionInProgress))
        #expect(h.flow.queue.items.isEmpty)
        #expect(h.logged.last == "Remote Sam's iPhone: reprint(\(composite.id.uuidString.prefix(8)), 1 copy) → refused: A Session is in progress")
    }

    @Test func aReprintWorksOnTheBreatherScreen() async throws {
        let h = HostHarness()
        defer { cleanUp(h) }
        h.flow.printer.status = .offline
        let composite = try h.saveComposite()
        h.flow.flow.start()
        defer { h.flow.flow.stop() }
        h.flow.camera.simulateDrop()
        await h.flow.clock.advance(by: .seconds(2))
        #expect(h.flow.flow.screen == .breather)
        #expect(h.send(.reprint(mediaID: composite.id, copies: 1)) == .ok)
    }

    // MARK: Delete everywhere

    /// A Composite as a Session leaves it: an Original Shot, a waiting Print, an "Email me" request and
    /// recorded Photos copies of both.
    private func richComposite(_ h: HostHarness) async throws -> (Composite, jpeg: Data, shot: Data) {
        let store = h.flow.store
        h.flow.printer.status = .offline
        let composite = try h.saveComposite()
        let shot = Data("shot-\(UUID())".utf8)
        #expect(await store.saveOriginals([Shot(imageData: shot)], for: composite).count == 1)
        let jpeg = try Data(contentsOf: composite.fileURL)
        let index = h.flow.photosIndex
        index.record(key: PhotoLibraryIndex.digest(jpeg), assetID: "copy")
        index.record(key: PhotoLibraryIndex.digest(shot), assetID: "original")
        index.link(compositeID: composite.id, shotDigests: [PhotoLibraryIndex.digest(shot)])
        try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: composite.fileURL.lastPathComponent,
                                            kind: .photo, eventID: store.event.id))
        _ = h.flow.queue.enqueue(composite, copies: 1)
        h.photos.library = ["copy", "original", "unrelated"]
        h.photos.nearby = ["unrelated"]
        return (composite, jpeg, shot)
    }

    @Test func deleteRunsTheJournalAndLeavesThePhotosCopiesForTheBooth() async throws {
        let h = HostHarness()
        defer { cleanUp(h) }
        let store = h.flow.store
        let (composite, jpeg, shot) = try await richComposite(h)
        let folder = store.eventDirectory.appendingPathComponent(OriginalShot.folder(for: composite.id))
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(h.flow.queue.items.count == 1)

        let result = await h.perform(.deleteEverywhere(mediaID: composite.id))

        #expect(result == .deleted(photosCopiesLeft: 2))
        // Every local store, at once.
        #expect(store.composites().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: composite.fileURL.path))
        #expect(store.originals(for: composite).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(h.flow.queue.items.isEmpty)
        #expect(store.shareRecords(forEvent: store.event.id).isEmpty)
        #expect(h.flow.photosIndex.assetIDs(forKey: PhotoLibraryIndex.digest(jpeg)).isEmpty)
        #expect(h.flow.photosIndex.assetIDs(forKey: PhotoLibraryIndex.digest(shot)).isEmpty)
        #expect(h.flow.photosIndex.shotDigests(forComposite: composite.id).isEmpty)
        // iOS was never asked at the booth: the recorded copies wait in Photos items left behind,
        // and the "Same time" guess isn't among them.
        #expect(h.photos.deleteCalls == 0)
        #expect(h.photos.library == ["copy", "original", "unrelated"])
        let leftBehind = PhotosLeftBehind(journal: DeletionJournal(rootURL: store.rootURL)).entries()
        #expect(leftBehind.map(\.itemID) == [composite.id])
        #expect(Set(leftBehind.first?.photosLeftBehind ?? []) == ["copy", "original"])
        #expect(store.saveErrors.unacknowledged.contains { $0.message.contains("left in the Photos app") })
        // Logged with the Remote's name, in the booth's log and the Event log.
        #expect(h.logged.last == "Remote Sam's iPhone: deleteEverywhere(\(composite.id.uuidString.prefix(8))) → deleted, 2 Photos copies left at the booth")
        let logged = try #require(remoteEntries(h, .remoteDelete).first)
        #expect(logged.detail == "Sam's iPhone: \(composite.id.uuidString), 2 Photos copies left at the booth")
        // It's gone from the Remote's Gallery too.
        #expect(await h.media(.listMedia(page: 0, pageSize: 30)) == .page(RemoteMediaPage(page: 0, pageSize: 30, items: [], total: 0)))
    }

    @Test func aDeletedCompositesCollagesGoWithIt() async throws {
        let h = HostHarness()
        defer { cleanUp(h) }
        let store = h.flow.store
        let (composite, _, _) = try await richComposite(h)
        let collage = try store.saveComposite(jpegData: Data("collage-\(UUID())".utf8), layout: store.singleLayout,
                                              sourceCompositeIDs: [composite.id])
        let kept = try h.saveComposite()
        #expect(Set(store.composites().map(\.id)) == [composite.id, collage.id, kept.id])

        #expect(await h.perform(.deleteEverywhere(mediaID: composite.id)) == .deleted(photosCopiesLeft: 2))
        #expect(store.composites().map(\.id) == [kept.id])
        #expect(!FileManager.default.fileExists(atPath: collage.fileURL.path))
    }

    @Test func withNoRecordedCopiesNothingIsLeftBehind() async throws {
        let h = HostHarness()
        defer { cleanUp(h) }
        let gif = try h.saveGif()
        h.photos.nearby = ["same-time"]
        h.photos.library = ["same-time"]
        #expect(await h.perform(.deleteEverywhere(mediaID: gif.id)) == .deleted(photosCopiesLeft: 0))
        #expect(h.flow.store.gifs().isEmpty)
        #expect(DeletionJournal(rootURL: h.flow.store.rootURL).entries().isEmpty)
        #expect(h.photos.deleteCalls == 0)
    }

    @Test func deleteIsRefusedMidSessionWithOperatorModeOpenOrForAnUnknownItem() async throws {
        let h = HostHarness()
        defer { cleanUp(h) }
        let gif = try h.saveGif()
        let test = try h.saveComposite(isTest: true)
        #expect(await h.perform(.deleteEverywhere(mediaID: UUID())) == .refused(.itemNotFound))
        #expect(await h.perform(.deleteEverywhere(mediaID: test.id)) == .refused(.itemNotFound))
        h.router.openOperatorMode(.status)
        #expect(await h.perform(.deleteEverywhere(mediaID: gif.id)) == .refused(.operatorModeOpen))
        h.router.exitOperatorMode()
        h.flow.flow.startPhoto()
        await h.flow.clock.advance(by: .seconds(1))
        #expect(await h.perform(.deleteEverywhere(mediaID: gif.id)) == .refused(.sessionInProgress))
        #expect(h.flow.store.gifs().map(\.id) == [gif.id])
        #expect(DeletionJournal(rootURL: h.flow.store.rootURL).entries().isEmpty)
        #expect(remoteEntries(h, .remoteDelete).isEmpty)
        #expect(h.logged.last == "Remote Sam's iPhone: deleteEverywhere(\(gif.id.uuidString.prefix(8))) → refused: A Session is in progress")
    }

    @Test func deleteIsRefusedWhileTheItemsDeletionIsUnfinished() async throws {
        let h = HostHarness()
        defer { cleanUp(h) }
        let composite = try h.saveComposite()
        let journal = DeletionJournal(rootURL: h.flow.store.rootURL)
        // An earlier deletion that a relaunch hasn't finished yet.
        try journal.save(DeletionJournal.Entry(itemID: composite.id, eventID: h.flow.store.event.id, noun: "photo",
                                               steps: [.init(action: .shareRecords(fileName: composite.fileURL.lastPathComponent))]))
        #expect(await h.perform(.deleteEverywhere(mediaID: composite.id)) == .refused(.deletionInProgress))
        #expect(h.send(.reprint(mediaID: composite.id, copies: 1)) == .refused(.deletionInProgress))
        #expect(FileManager.default.fileExists(atPath: composite.fileURL.path))
    }

    @Test func deleteIsRefusedWhileACopyIsPrinting() async throws {
        let clock = TestClock()
        let printer = RemoteTestPrinter(clock: clock)
        let queue = PrintQueue(printer: printer, clock: clock)
        let h = HostHarness(queue: queue)
        defer { cleanUp(h) }
        let composite = try h.saveComposite()
        _ = queue.enqueue(composite, copies: 1)
        await clock.settle()
        #expect(queue.items.first?.status == .printing)
        #expect(await h.perform(.deleteEverywhere(mediaID: composite.id)) == .refused(.itemPrinting))
        #expect(h.flow.store.composites().map(\.id) == [composite.id])
    }

    @Test func aLockedProtectedEventRefusesReprintAndDelete() async throws {
        let (flow, _) = try await ProtectedEventTests.protectedHarness()
        let h = HostHarness(flow: flow)
        defer {
            h.flow.store.lock()
            cleanUp(h)
        }
        h.flow.printer.status = .offline
        try await h.flow.store.unlock(password: ProtectedEventTests.password)
        let composite = try h.saveComposite()
        h.flow.store.lock()
        #expect(h.send(.reprint(mediaID: composite.id, copies: 1)) == .refused(.eventLocked))
        #expect(await h.perform(.deleteEverywhere(mediaID: composite.id)) == .refused(.eventLocked))
        #expect(h.flow.queue.items.isEmpty)
        #expect(DeletionJournal(rootURL: h.flow.store.rootURL).entries().isEmpty)

        // Unlocked, both work: the sealed file goes (Protected items never reach Photos).
        try await h.flow.store.unlock(password: ProtectedEventTests.password)
        #expect(h.send(.reprint(mediaID: composite.id, copies: 1)) == .ok)
        let sealed = try #require(h.flow.store.sealedFileURL(id: composite.id))
        #expect(await h.perform(.deleteEverywhere(mediaID: composite.id)) == .deleted(photosCopiesLeft: 0))
        #expect(h.flow.store.composites().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: sealed.path))
        #expect(h.flow.queue.items.isEmpty)
    }

    // MARK: Relaunch mid-delete

    static let checkpoints: [DeletionJournal.Checkpoint] = [.written, .done(.originalShots), .done(.printQueue), .done(.media),
                                                            .done(.shareRecords), .done(.photosIndex)]

    /// The journal tests' interruption fixture (copy the root at a checkpoint, replay the copy), on a
    /// deletion a Remote started.
    @Test(arguments: checkpoints)
    func aRemoteDeleteInterruptedAtAnyStepFinishesForwardOnRelaunch(checkpoint: DeletionJournal.Checkpoint) async throws {
        let h = HostHarness()
        let snapshot = FileManager.default.temporaryDirectory.appendingPathComponent("RemoteDelete-snapshot-\(UUID().uuidString)")
        defer {
            cleanUp(h)
            try? FileManager.default.removeItem(at: snapshot)
        }
        let root = h.flow.store.rootURL
        let (composite, jpeg, _) = try await richComposite(h)
        h.host.afterDeletionStep = { reached in
            if reached == checkpoint { try? FileManager.default.copyItem(at: root, to: snapshot) }
        }

        #expect(await h.perform(.deleteEverywhere(mediaID: composite.id)) == .deleted(photosCopiesLeft: 2))
        #expect(FileManager.default.fileExists(atPath: snapshot.path))

        // FlowHarness keeps its queue in `PrintQueue.json`; the app (and replay) use `PrintQueue.fileName`.
        let queueURL = snapshot.appendingPathComponent(PrintQueue.fileName)
        try? FileManager.default.moveItem(at: snapshot.appendingPathComponent("PrintQueue.json"), to: queueURL)
        // The relaunch finishes every local step forward and leaves only the Photos copies.
        let relaunched = EventStore(rootURL: snapshot, defaults: UserDefaults(suiteName: "RemoteDelete-\(UUID().uuidString)")!)
        let index = PhotoLibraryIndex(url: snapshot.appendingPathComponent("photos-index.json"))
        let report = relaunched.replayDeletionJournal(index: index)
        #expect(report.problems.isEmpty)
        #expect(relaunched.composites().isEmpty)
        #expect(relaunched.originals(for: composite).isEmpty)
        #expect(relaunched.shareRecords(forEvent: relaunched.event.id).isEmpty)
        #expect(index.assetIDs(forKey: PhotoLibraryIndex.digest(jpeg)).isEmpty)
        let left = DeletionJournal(rootURL: snapshot).entries()
        #expect(left.map(\.itemID) == [composite.id])
        #expect(left.first?.localStepsDone == true)
        #expect(Set(left.first?.photosLeftBehind ?? []) == ["copy", "original"])
        // The relaunched Print Queue never sends the deleted Composite.
        let queue = PrintQueue(printer: FakePhotoPrinter(clock: TestClock()),
                               storageURL: queueURL,
                               heldComposites: DeletionJournal(rootURL: snapshot).heldItems(),
                               heldFolders: DeletionJournal(rootURL: snapshot).heldFolders())
        #expect(!queue.items.contains { $0.composite.id == composite.id })
        #expect(h.photos.deleteCalls == 0)
    }
}

// MARK: - Unlock from the Remote

/// Serialized: unlocking sets `SealedMediaCache.shared`, which is process-wide.
@Suite(.serialized)
@MainActor
struct RemoteUnlockTests {
    private let password = ProtectedEventTests.password

    private func harness() async throws -> HostHarness {
        let (flow, _) = try await ProtectedEventTests.protectedHarness()
        let h = HostHarness(flow: flow)
        // Reprints stay in the queue where the test can see them.
        h.flow.printer.status = .offline
        return h
    }

    private func cleanUp(_ h: HostHarness) {
        h.flow.store.lock()
        try? FileManager.default.removeItem(at: h.flow.store.rootURL)
    }

    @Test func theRightPasswordUnlocksThisConnectionsGalleryAndItsCallsSucceed() async throws {
        let h = try await harness()
        defer { cleanUp(h) }
        let kept = try h.saveComposite()
        let doomed = try h.saveComposite()
        let phone = UUID()
        #expect(await h.media(.listMedia(page: 0, pageSize: 30), connection: phone) == .locked)

        #expect(await h.perform(.unlockEvent(password: RemotePassword(password)), connection: phone) == .ok)
        // The key is in Operator Mode's slot, held for this connection only: the iPad stays locked.
        #expect(h.flow.store.vaultState == .unlocked)
        #expect(h.flow.store.vaultHolders == [.remote(phone)])
        #expect(!h.flow.store.isUnlockedAtBooth)

        let page = try #require(await h.page(0, size: 30, connection: phone))
        #expect(Set(page.items.map(\.id)) == [kept.id, doomed.id])
        guard case .thumbnail = await h.media(.thumbnail(id: kept.id), connection: phone) else {
            Issue.record("No thumbnail once unlocked from the Remote")
            return
        }
        guard case .chunk = await h.media(.fetchMedia(id: kept.id, offset: 0, length: 1024), connection: phone) else {
            Issue.record("No full-size slice once unlocked from the Remote")
            return
        }
        #expect(h.send(.reprint(mediaID: kept.id, copies: 2), connection: phone) == .ok)
        #expect(h.flow.queue.items.map(\.copies) == [2])
        #expect(await h.perform(.deleteEverywhere(mediaID: doomed.id), connection: phone) == .deleted(photosCopiesLeft: 0))
        #expect(h.flow.store.composites().map(\.id) == [kept.id])

        // Another phone with the same pairing, or a request from no connection, gets nothing.
        let stranger = UUID()
        #expect(await h.media(.listMedia(page: 0, pageSize: 30), connection: stranger) == .locked)
        #expect(await h.media(.thumbnail(id: kept.id), connection: nil) == .locked)
        #expect(h.send(.reprint(mediaID: kept.id, copies: 1), connection: stranger) == .refused(.eventLocked))
        #expect(await h.perform(.deleteEverywhere(mediaID: kept.id), connection: stranger) == .refused(.eventLocked))
        #expect(h.logged.contains("Remote Sam's iPhone: unlockEvent → ok"))
    }

    @Test func wrongPasswordsCountTowardTheLimitAndTheLockoutHoldsAcrossReconnects() async throws {
        let h = try await harness()
        defer { cleanUp(h) }
        let first = UUID()
        for left in [4, 3, 2, 1] {
            #expect(await h.perform(.unlockEvent(password: RemotePassword("guess \(left)")), connection: first)
                    == .refused(.wrongPassword(triesLeft: left)))
        }
        #expect(h.flow.store.vaultState == .locked)
        // The phone reconnects: the count stays with the Event on the booth.
        h.host.connectionEnded(first)
        let second = UUID()
        #expect(await h.perform(.unlockEvent(password: RemotePassword("guess 5")), connection: second)
                == .refused(.tooManyTries(minutesLeft: 10)))
        // Locked out, even the right password isn't tried, from any connection.
        h.host.connectionEnded(second)
        let third = UUID()
        await h.flow.clock.advance(by: .seconds(9 * 60))
        #expect(await h.perform(.unlockEvent(password: RemotePassword(password)), connection: third)
                == .refused(.tooManyTries(minutesLeft: 1)))
        #expect(h.flow.store.vaultState == .locked)
        #expect(h.flow.store.eventLog.entries().contains { $0.kind == .remoteUnlock && $0.detail?.contains("5 wrong passwords") == true })

        // Operator Mode's own unlock isn't limited by it.
        try await h.flow.store.unlock(password: password)
        #expect(h.flow.store.isUnlockedAtBooth)
        h.flow.store.lock()

        // Once the 10 minutes pass, the count starts again.
        await h.flow.clock.advance(by: .seconds(61))
        #expect(await h.perform(.unlockEvent(password: RemotePassword("again")), connection: third)
                == .refused(.wrongPassword(triesLeft: 4)))
        #expect(await h.perform(.unlockEvent(password: RemotePassword(password)), connection: third) == .ok)
        #expect(h.flow.store.vaultHolders == [.remote(third)])
    }

    @Test func theCountIsPerEvent() async throws {
        let h = try await harness()
        defer { cleanUp(h) }
        let phone = UUID()
        for _ in 0..<5 { _ = await h.perform(.unlockEvent(password: RemotePassword("nope")), connection: phone) }
        #expect(await h.perform(.unlockEvent(password: RemotePassword(password)), connection: phone)
                == .refused(.tooManyTries(minutesLeft: 10)))
        // Another Protected Event on the same booth has its own count.
        _ = try await h.flow.store.startProtectedEvent(named: "Board Dinner", password: "another one")
        #expect(await h.perform(.unlockEvent(password: RemotePassword("nope")), connection: phone)
                == .refused(.wrongPassword(triesLeft: 4)))
        #expect(await h.perform(.unlockEvent(password: RemotePassword("another one")), connection: phone) == .ok)
    }

    @Test func theUnlockEndsAfter15MinutesWithoutGalleryUse() async throws {
        let h = try await harness()
        defer { cleanUp(h) }
        let composite = try h.saveComposite()
        let phone = UUID()
        #expect(await h.perform(.unlockEvent(password: RemotePassword(password)), connection: phone) == .ok)
        let cache = h.flow.store.unlockedCacheURL
        #expect(FileManager.default.fileExists(atPath: cache.path))

        // Gallery use restarts the 15 minutes.
        await h.flow.clock.advance(by: .seconds(14 * 60))
        #expect(try #require(await h.page(0, size: 30, connection: phone)).items.map(\.id) == [composite.id])
        await h.flow.clock.advance(by: .seconds(14 * 60))
        #expect(h.send(.reprint(mediaID: composite.id, copies: 1), connection: phone) == .ok)
        await h.flow.clock.advance(by: .seconds(14 * 60))
        #expect(h.flow.store.vaultState == .unlocked)

        // Then 15 quiet minutes: the key and the plaintext cache go.
        await h.flow.clock.advance(by: .seconds(61))
        #expect(h.flow.store.vaultState == .locked)
        #expect(h.flow.store.vaultHolders.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: cache.path))
        #expect(await h.media(.listMedia(page: 0, pageSize: 30), connection: phone) == .locked)
        #expect(h.send(.reprint(mediaID: composite.id, copies: 1), connection: phone) == .refused(.eventLocked))
        // A reprint sent before then still prints: its plaintext is held in memory, as at the iPad.
        #expect(SealedMediaCache.shared.canRead(try #require(h.flow.queue.items.first).composite.fileURL))
    }

    @Test func disconnectingEndsTheUnlock() async throws {
        let h = try await harness()
        defer { cleanUp(h) }
        let phone = UUID()
        #expect(await h.perform(.unlockEvent(password: RemotePassword(password)), connection: phone) == .ok)
        h.host.connectionEnded(phone)
        #expect(h.flow.store.vaultState == .locked)
        #expect(await h.media(.listMedia(page: 0, pageSize: 30), connection: phone) == .locked)
    }

    @Test func closingOperatorModeKeepsARemoteUnlockButLockingAtTheIPadEndsIt() async throws {
        let h = try await harness()
        defer { cleanUp(h) }
        let phone = UUID()
        #expect(await h.perform(.unlockEvent(password: RemotePassword(password)), connection: phone) == .ok)

        // The Operator opens Operator Mode: the Remote's unlock opens nothing there.
        h.router.openOperatorMode(.gallery)
        #expect(!h.flow.store.isUnlockedAtBooth)
        #expect(h.flow.store.isUnlockedOnlyByRemote)
        await #expect(throws: EventVault.VaultError.wrongPassword) { try await h.flow.store.unlock(password: "wrong") }
        #expect(!h.flow.store.isUnlockedAtBooth)
        try await h.flow.store.unlock(password: password)
        #expect(h.flow.store.isUnlockedAtBooth)
        #expect(h.flow.store.vaultHolders == [.booth, .remote(phone)])

        // Closing Operator Mode drops only the iPad's hold.
        h.router.exitOperatorMode()
        #expect(h.flow.store.vaultState == .unlocked)
        #expect(h.flow.store.vaultHolders == [.remote(phone)])
        #expect(try #require(await h.page(0, size: 30, connection: phone)).total == 0)

        // Lock now at the iPad ends the Remote's unlock too.
        h.router.openOperatorMode(.gallery)
        h.flow.store.lock()
        h.router.exitOperatorMode()
        #expect(h.flow.store.vaultState == .locked)
        #expect(await h.media(.listMedia(page: 0, pageSize: 30), connection: phone) == .locked)
        // Its timer finding nothing to end later is harmless.
        await h.flow.clock.advance(by: .seconds(16 * 60))
        #expect(h.flow.store.vaultState == .locked)
    }

    @Test func aRemoteUnlockIsRefusedWhileTheBoothIsBusyOrNotProtected() async throws {
        let h = try await harness()
        defer { cleanUp(h) }
        let phone = UUID()
        h.router.openOperatorMode(.status)
        #expect(await h.perform(.unlockEvent(password: RemotePassword(password)), connection: phone) == .refused(.operatorModeOpen))
        h.router.exitOperatorMode()
        h.flow.flow.startPhoto()
        await h.flow.clock.advance(by: .seconds(1))
        #expect(await h.perform(.unlockEvent(password: RemotePassword(password)), connection: phone) == .refused(.sessionInProgress))
        #expect(h.flow.store.vaultState == .locked)
        // Neither refusal counted as a wrong password.
        h.flow.flow.cancelSession()
        #expect(await h.perform(.unlockEvent(password: RemotePassword("wrong")), connection: phone)
                == .refused(.wrongPassword(triesLeft: 4)))

        let plain = HostHarness()
        defer { try? FileManager.default.removeItem(at: plain.flow.store.rootURL) }
        #expect(await plain.perform(.unlockEvent(password: RemotePassword("anything")), connection: phone) == .refused(.notProtected))
    }

    @Test func thePasswordNeverAppearsInLogsSnapshotsOrDescriptions() async throws {
        let h = try await harness()
        defer { cleanUp(h) }
        try h.saveComposite()
        let phone = UUID()
        let wrong = "Swordfish-Tango-91"
        _ = await h.perform(.unlockEvent(password: RemotePassword(wrong)), connection: phone)
        #expect(await h.perform(.unlockEvent(password: RemotePassword(password)), connection: phone) == .ok)
        _ = await h.page(0, size: 30, connection: phone)

        let command = RemoteCommand.unlockEvent(password: RemotePassword(wrong))
        var dumped = ""
        dump(RemoteRequest(command: command), to: &dumped)
        let snapshot = String(decoding: try JSONEncoder().encode(h.host.snapshot()), as: UTF8.self)
        let logFile = (try? String(contentsOf: h.flow.store.eventLog.url, encoding: .utf8)) ?? ""
        let texts = h.logged + [
            snapshot, logFile, dumped,
            String(describing: command), String(reflecting: command), "\(RemoteRequest(command: command))",
            command.logDescription, RemoteDashboard.outcome(of: command, .ok),
            RemoteDashboard.outcome(of: command, .refused(.wrongPassword(triesLeft: 4))),
        ]
        for secret in [wrong, password] {
            for text in texts { #expect(!text.contains(secret), "the password showed in: \(text)") }
        }
        #expect(h.logged.contains("Remote Sam's iPhone: unlockEvent → refused: That password doesn't open this Event. 4 tries left"))
        // On the wire (inside TLS) it's there, and it decodes back.
        let frame = try RemoteWire.encode(RemoteToBooth.command(RemoteRequest(command: command)))
        guard case .message(.command(let request)) = RemoteWire.decode(RemoteToBooth.self, from: frame),
              case .unlockEvent(let sent) = request.command else {
            Issue.record("The unlock didn't decode")
            return
        }
        #expect(sent.revealed == wrong)
    }
}

@MainActor
private extension HostHarness {
    func send(_ command: RemoteCommand, connection: UUID?) -> RemoteResult {
        host.handle(RemoteRequest(command: command), from: "Sam's iPhone", connection: connection).result
    }

    func perform(_ command: RemoteCommand, connection: UUID?) async -> RemoteResult {
        await host.perform(RemoteRequest(command: command), from: "Sam's iPhone", connection: connection).result
    }

    func media(_ query: RemoteMediaQuery, connection: UUID?) async -> RemoteMediaResult {
        await host.media(RemoteMediaRequest(query: query), from: "Sam's iPhone", connection: connection).result
    }

    func page(_ page: Int, size: Int, connection: UUID?) async -> RemoteMediaPage? {
        guard case .page(let listed) = await media(.listMedia(page: page, pageSize: size), connection: connection) else { return nil }
        return listed
    }
}

// MARK: - Scare the next one

extension RemoteHostTests {
    @Test func armingIsAcceptedOnAttractMidSessionAndInOperatorMode() async {
        let h = HostHarness { $0.jumpScare = .remoteOnly }
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        #expect(h.host.snapshot().scareArmed == false)
        #expect(h.host.snapshot().scareBlocker == nil)
        #expect(h.send(.armScare) == .ok)
        #expect(h.host.snapshot().scareArmed == true)
        #expect(h.logged.last == "Remote Sam's iPhone: armScare → ok")
        #expect(h.send(.disarmScare) == .ok)
        #expect(h.host.snapshot().scareArmed == false)

        // Mid-Session: nothing a Guest sees changes.
        h.flow.flow.startPhoto(style: .single)
        await h.flow.clock.advance(by: .seconds(1))
        let screen = h.flow.flow.screen
        #expect(h.send(.armScare) == .ok)
        #expect(h.flow.flow.screen == screen)
        #expect(!h.flow.flow.scareShowing)
        #expect(h.host.snapshot().scareArmed == true)
        h.flow.flow.cancelSession()

        // With Operator Mode open at the booth it stays open.
        h.send(.disarmScare)
        h.router.openOperatorMode(.status)
        #expect(h.send(.armScare) == .ok)
        #expect(h.router.mode == .operatorMode)
        #expect(h.host.snapshot().scareArmed == true)
    }

    @Test func armingIsRefusedWhenTheScareIsOff() {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        #expect(h.flow.store.event.jumpScare == .off)
        #expect(h.send(.armScare) == .refused(.scareOff))
        #expect(h.logged.last == "Remote Sam's iPhone: armScare → refused: The jump scare is off for this Event")
        let snapshot = h.host.snapshot()
        #expect(snapshot.scareArmed == false)
        #expect(snapshot.scareBlocker == .scareOff)
        // Disarm is always fine.
        #expect(h.send(.disarmScare) == .ok)
    }

    @Test func theArmIsUsedByTheNextPhotoSessionOnly() async {
        let h = HostHarness { $0.jumpScare = .remoteOnly }
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        var scares = 0
        h.flow.flow.onScare = { scares += 1 }
        #expect(h.send(.armScare) == .ok)
        #expect(h.send(.startSession(.collage)) == .ok)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .review }, limit: .seconds(60)))
        #expect(scares == 1)
        #expect(h.host.snapshot().scareArmed == false)
        h.flow.flow.finishReview()
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .attract }, limit: .seconds(30)))
        // The one after doesn't scare.
        #expect(h.send(.startSession(.collage)) == .ok)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .review }, limit: .seconds(60)))
        #expect(scares == 1)
    }

    @Test func aDisarmBeforeTheLastShotCancelsTheScare() async {
        let h = HostHarness { $0.jumpScare = .remoteOnly }
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        var scares = 0
        h.flow.flow.onScare = { scares += 1 }
        h.send(.armScare)
        h.flow.flow.startPhoto(style: .single)
        await h.flow.clock.advance(by: .seconds(1))
        #expect(h.send(.disarmScare) == .ok)
        #expect(await h.flow.clock.advance(until: { h.flow.flow.screen == .review }, limit: .seconds(30)))
        #expect(scares == 0)
    }

    @Test func changingTheEventClearsTheArm() {
        let h = HostHarness { $0.jumpScare = .remoteOnly }
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let halloween = h.flow.store.event.id
        #expect(h.send(.armScare) == .ok)
        h.flow.store.startNewEvent(named: "Fall Fest")
        h.flow.store.event.jumpScare = .oneIn4
        #expect(h.host.snapshot().scareArmed == false)
        // Back to the first Event: still cleared.
        h.flow.store.switchToEvent(id: halloween)
        #expect(h.flow.store.event.id == halloween)
        #expect(h.host.snapshot().scareArmed == false)
        // Turning the scare Off clears it as well.
        #expect(h.send(.armScare) == .ok)
        h.flow.store.event.jumpScare = .off
        #expect(h.host.snapshot().scareArmed == false)
        h.flow.store.event.jumpScare = .remoteOnly
        #expect(h.host.snapshot().scareArmed == false)
    }

    @Test func aRelaunchClearsTheArm() {
        let h = HostHarness { $0.jumpScare = .remoteOnly }
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        #expect(h.send(.armScare) == .ok)
        // The relaunched booth: a new flow and host over the same Event, which keeps its setting.
        let flow = SessionFlow(camera: h.flow.camera, recorder: h.flow.recorder, printQueue: h.flow.queue, store: h.flow.store,
                               clock: h.flow.clock, renderInBackground: false)
        let host = RemoteHost(router: KioskRouter(flow: flow, store: h.flow.store, clock: h.flow.clock), flow: flow,
                              queue: h.flow.queue, store: h.flow.store, health: { DeviceHealth() }, clock: h.flow.clock)
        #expect(h.flow.store.event.jumpScare == .remoteOnly)
        #expect(host.snapshot().scareArmed == false)
        #expect(!flow.isScareArmed)
    }
}

extension RemoteProtocolTests {
    @Test func aSnapshotWithoutTheScareFieldsDecodes() throws {
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(sampleSnapshot())) as? [String: Any])
        json["scareArmed"] = nil
        json["scareBlocker"] = nil
        let old = try JSONDecoder().decode(BoothSnapshot.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.scareArmed == nil)
        #expect(old.scareBlocker == nil)
        #expect(old.eventName == "Jess's 30th")
        #expect(RemoteDashboard.scareRow(old, connected: true) == nil)
    }

    @Test func aSnapshotWithTheScareFieldsDecodesOnTheRemote() throws {
        var snapshot = sampleSnapshot()
        snapshot.scareArmed = true
        let data = try RemoteWire.encode(BoothToRemote.snapshot(snapshot))
        guard case .message(.snapshot(let decoded)) = RemoteWire.decode(BoothToRemote.self, from: data) else {
            Issue.record("Didn't decode")
            return
        }
        #expect(decoded.scareArmed == true)
        #expect(RemoteDashboard.scareRow(decoded, connected: true) == .init(armed: true, blocker: nil))
        snapshot.scareArmed = false
        snapshot.scareBlocker = .scareOff
        let off = try JSONDecoder().decode(BoothSnapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(off.scareBlocker == .scareOff)
        // Off and not armed: the Remote leaves the row out.
        #expect(RemoteDashboard.scareRow(off, connected: true) == nil)
        snapshot.scareBlocker = nil
        #expect(RemoteDashboard.scareRow(snapshot, connected: false) == .init(armed: false, blocker: "Not connected to the booth"))
        #expect(RemoteDashboard.outcome(of: .armScare, .ok) == "Armed: the next photo Session gets a scare")
    }
}

// MARK: - Retaken Composites

extension RemoteGalleryHostTests {
    /// The Remote's Gallery hides Retaken Composites in v1, so it can't reprint or delete one either.
    @Test func aRetakenCompositeStaysOffTheRemote() async throws {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let jpeg = PartyScene.shotJPEG(size: CGSize(width: 300, height: 200), variant: 3)
        let saved = try h.flow.store.saveComposite(jpegData: jpeg, layout: h.flow.store.singleLayout)
        let retaken = try #require(try h.flow.store.markRetaken(saved, jpeg: jpeg))
        let kept = try h.saveComposite()

        let page = try #require(await h.page(0, size: 10))
        #expect(page.total == 1)
        #expect(page.items.map(\.id) == [kept.id])
        #expect(h.send(.reprint(mediaID: retaken.id, copies: 1)) == .refused(.itemNotFound))
        #expect(await h.perform(.deleteEverywhere(mediaID: retaken.id)) == .refused(.itemNotFound))
        #expect(FileManager.default.fileExists(atPath: retaken.fileURL.path))
        #expect(h.flow.queue.items.isEmpty)
    }
}

// MARK: - QR code links

extension RemoteGalleryHostTests {
    /// A Composite Review uploaded lists its share page, for the Remote's QR code; others list none.
    @Test func theGalleryCarriesAShareLink() async throws {
        let h = HostHarness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let url = URL(string: "https://photos.example.com/p/SampleQR7k")!
        let plain = try h.saveComposite()
        let uploaded = try #require(try h.flow.store.recordShareURL(url, for: try h.saveComposite()))

        let page = try #require(await h.page(0, size: 10))
        #expect(page.items.first { $0.id == uploaded.id }?.shareURL == url)
        #expect(page.items.first { $0.id == plain.id }?.shareURL == nil)
    }
}

/// Get QR code from the Remote's Gallery: the booth uploads with its own token.
@Suite(.serialized)
@MainActor
struct RemoteQRUploadTests {
    private func harness(uploader: ScriptedUploader = ScriptedUploader(), token: Bool = true) -> HostHarness {
        let h = HostHarness()
        h.host.shareUploader = uploader
        h.host.sharingIsSetUp = { token }
        return h
    }

    @Test func getQRCodeUploadsAndTheGalleryListsTheLink() async throws {
        let uploader = ScriptedUploader()
        let h = harness(uploader: uploader)
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let composite = try h.saveComposite()
        let before = try #require(await h.page(0, size: 10))
        #expect(before.items.first?.canUploadForQRCode == true)

        let url = URL(string: "https://photos.example.com/p/id1")!
        #expect(await h.perform(.uploadForQRCode(mediaID: composite.id)) == .shareLink(url))
        #expect(h.flow.store.composites().first?.shareURL == url, "kept with the Composite at the booth")
        let after = try #require(await h.page(0, size: 10))
        #expect(after.items.first?.shareURL == url)
        #expect(after.items.first?.canUploadForQRCode == false)
        // Again: the link it has, nothing uploaded twice.
        #expect(await h.perform(.uploadForQRCode(mediaID: composite.id)) == .shareLink(url))
        #expect(uploader.count == 1)
        #expect(h.logged.last?.contains("→ uploaded") == true)
    }

    @Test func withoutATokenItIsNotOfferedAndRefused() async throws {
        let h = harness(token: false)
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let composite = try h.saveComposite()
        #expect(try #require(await h.page(0, size: 10)).items.first?.canUploadForQRCode == false)
        guard case .refused(let refusal) = await h.perform(.uploadForQRCode(mediaID: composite.id)) else {
            Issue.record("not refused"); return
        }
        #expect(refusal.kind == .uploadUnavailable)
    }

    @Test func anOfflineBoothSaysWhy() async throws {
        let h = harness(uploader: ScriptedUploader(failing: [1]))
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let composite = try h.saveComposite()
        guard case .refused(let refusal) = await h.perform(.uploadForQRCode(mediaID: composite.id)) else {
            Issue.record("not refused"); return
        }
        #expect(refusal.kind == .uploadFailed)
        #expect(refusal.message.contains("share site"))
        #expect(h.flow.store.composites().first?.shareURL == nil)
    }

    @Test func aGIFOrAMissingItemIsRefused() async throws {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.flow.store.rootURL) }
        let gif = try h.saveGif()
        #expect(await h.perform(.uploadForQRCode(mediaID: gif.id)) == .refused(.notUploadable))
        #expect(await h.perform(.uploadForQRCode(mediaID: UUID())) == .refused(.itemNotFound))
        #expect(try #require(await h.page(0, size: 10)).items.first?.canUploadForQRCode == nil, "a GIF has no Get QR code")
    }

    @Test func theCommandTravelsAndWaitsForTheBooth() throws {
        let command = RemoteCommand.uploadForQRCode(mediaID: UUID())
        #expect(RemoteHost.waits(command))
        let request = RemoteToBooth.command(RemoteRequest(command: command))
        guard case .message(let decoded) = RemoteWire.decode(RemoteToBooth.self, from: try RemoteWire.encode(request)) else {
            Issue.record("didn't decode"); return
        }
        #expect(decoded == request)
        let url = URL(string: "https://photos.example.com/p/x")!
        let reply = BoothToRemote.reply(RemoteReply(requestID: UUID(), result: .shareLink(url)))
        guard case .message(let back) = RemoteWire.decode(BoothToRemote.self, from: try RemoteWire.encode(reply)) else {
            Issue.record("didn't decode"); return
        }
        #expect(back == reply)
    }
}
