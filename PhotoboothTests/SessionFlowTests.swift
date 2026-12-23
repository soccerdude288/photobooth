import Foundation
import Testing
@testable import PhotoboothPOC

/// Fake devices + a SessionFlow on a manual clock.
@MainActor
final class FlowHarness {
    let clock = TestClock()
    /// What the flow sent to the Photos library ("photo", "video", "gif").
    let saved = SavedItems()
    /// Original Shots the flow sent to the Photos library (their bytes).
    let savedOriginals = SavedData()
    /// The Photos-index the flow links Composites in (a temporary file, never the shared one).
    let photosIndex: PhotoLibraryIndex
    let camera: FakeMainCamera
    let preview: FakePreviewSource
    let recorder: FakeGuestbookRecorder
    let printer: FakePhotoPrinter
    let store: EventStore
    let queue: PrintQueue
    let flow: SessionFlow

    init(hardwareTestMode: Bool = false,
         timings: SessionFlow.Timings = SessionFlow.Timings(),
         gifCamera: (any GifCamera)? = nil,
         savePhoto: (@Sendable (Data) async throws -> Void)? = nil,
         saveVideo: (@Sendable (URL) async throws -> Void)? = nil,
         saveGif: (@Sendable (Data) async throws -> Void)? = nil,
         saveOriginal: (@Sendable (Data) async throws -> Void)? = nil,
         configure: (inout Event) -> Void = { _ in }) {
        camera = FakeMainCamera(clock: clock)
        camera.shotSize = CGSize(width: 300, height: 200)
        camera.rendersInBackground = false
        preview = FakePreviewSource()
        recorder = FakeGuestbookRecorder(clock: clock, preview: preview)
        printer = FakePhotoPrinter(clock: clock)
        let root = TestPaths.privateTemporary.appendingPathComponent("FlowTests-\(UUID().uuidString)")
        store = EventStore(rootURL: root, defaults: UserDefaults(suiteName: "FlowTests-\(UUID().uuidString)")!,
                           defaultEventName: "Jess's Party")
        var event = store.event
        event.printingEnabled = true
        configure(&event)
        store.event = event
        queue = PrintQueue(printer: printer, storageURL: root.appendingPathComponent("PrintQueue.json"), clock: clock)
        photosIndex = PhotoLibraryIndex(url: root.appendingPathComponent("photos-index.json"))
        flow = SessionFlow(camera: camera, recorder: recorder, printQueue: queue, store: store,
                           gifCamera: gifCamera, clock: clock, timings: timings, hardwareTestMode: hardwareTestMode,
                           renderInBackground: false,
                           savePhoto: savePhoto ?? { [saved] _ in saved.add("photo") },
                           saveVideo: saveVideo ?? { [saved] _ in saved.add("video") },
                           saveGif: saveGif ?? { [saved] _ in saved.add("gif") },
                           saveOriginal: saveOriginal ?? { [savedOriginals] in savedOriginals.add($0) },
                           photosIndex: photosIndex)
        // No saliency: Vision differs between a simulator and a device, and these tests mustn't.
        // Smart crop's tests set a focus themselves.
        flow.shotFocus = { _ in nil }
    }

    /// Advances `duration` in 250 ms steps, returning each distinct screen seen (starting with
    /// the current one). `at` runs actions at given elapsed times.
    func trace(for duration: Duration, at actions: [(Duration, @MainActor () -> Void)] = []) async -> [GuestScreen] {
        var screens = [flow.screen]
        var pending = actions.sorted { $0.0 < $1.0 }
        let start = clock.elapsed
        while clock.elapsed - start < duration {
            await clock.advance(by: .milliseconds(250))
            while let next = pending.first, clock.elapsed - start >= next.0 {
                pending.removeFirst()
                next.1()
                await clock.settle()
            }
            if screens.last != flow.screen { screens.append(flow.screen) }
        }
        return screens
    }
}

@Suite(.serialized)
@MainActor
struct SessionFlowTests {
    @Test func compositeSaveFailureStillPrintsAndBacksUpFinalOutput() async throws {
        let h = FlowHarness { $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        try Data("blocked".utf8).write(to: h.store.eventDirectory.appendingPathComponent("Composites"))
        h.flow.startPhoto()
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        #expect(h.flow.compositeImage != nil)
        #expect(h.flow.printLine != nil)
        #expect(h.store.lastError != nil)
        #expect(h.saved.all.isEmpty)
        #expect(h.queue.items.isEmpty)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.count == 1)
        let staged = try #require(h.queue.items.first?.composite)
        defer { try? FileManager.default.removeItem(at: staged.fileURL.deletingLastPathComponent()) }
        #expect(FileManager.default.fileExists(atPath: staged.fileURL.path))
        #expect(h.store.composites().isEmpty)
        #expect(h.saved.all == ["photo"])
        let reopened = PrintQueue(printer: h.printer, storageURL: h.store.rootURL.appendingPathComponent("PrintQueue.json"), clock: h.clock)
        #expect(reopened.items.first?.composite.fileURL == staged.fileURL)
        #expect(reopened.items.first?.composite.loadImage() != nil)
    }

    @Test func failedGuestbookImportDoesNotShowSavedPlayback() async throws {
        let h = FlowHarness { $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        try Data("blocked".utf8).write(to: h.store.eventDirectory.appendingPathComponent("Guestbook"))
        h.flow.startGuestbook()
        let screens = await h.trace(for: .seconds(20), at: [(.seconds(6), { h.flow.finishRecording() })])
        #expect(!screens.contains(.playback))
        #expect(screens.contains(.thankYou))
        #expect(h.store.guestbookMessages().isEmpty)
        #expect(h.store.lastError != nil)
        await h.clock.settle()
        #expect(h.saved.all == ["video"])
    }

    @Test(arguments: [SessionKind.photo, .gif, .guestbook])
    func failedPhotosBackupNamesOriginalEventAndSurvivesNextEventSave(kind: SessionKind) async throws {
        let gate = PhotosFailureGate()
        let h = FlowHarness(savePhoto: { _ in try await gate.save() },
                            saveVideo: { _ in try await gate.save() },
                            saveGif: { _ in try await gate.save() }) { $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let original = h.store.event
        switch kind {
        case .photo:
            h.flow.startPhoto()
            #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
            h.flow.finishReview()
        case .gif:
            h.flow.offerGifChoice()
            h.flow.chooseGif(.boomerang)
            #expect(await h.clock.advance(until: { h.flow.screen == .gifReview }, limit: .seconds(30)))
        case .guestbook:
            h.flow.startGuestbook()
            #expect(await h.clock.advance(until: { h.recorder.isRecording }, limit: .seconds(10)))
            h.flow.finishRecording()
            #expect(await h.clock.advance(until: { h.flow.screen == .playback }, limit: .seconds(10)))
        }
        await h.clock.settle()
        h.store.startNewEvent(named: "Next Event")
        await gate.fail()
        #expect(await h.clock.advance(until: { h.store.lastError != nil }, limit: .seconds(2)))
        let failure = try #require(h.store.lastError)
        #expect(failure.contains(original.id.uuidString))
        #expect(failure.contains(original.name))
        #expect(failure.contains("Photos"))
        h.store.event.copiesPerSession = 2
        #expect(h.store.lastError == failure)
    }

    @Test func temporaryRecoveryNeverQueuesAnUnrestorablePrint() async throws {
        let h = FlowHarness { $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        try Data("blocked".utf8).write(to: h.store.eventDirectory.appendingPathComponent("Composites"))
        try Data("blocked".utf8).write(to: h.store.rootURL.appendingPathComponent("Recovery"))
        h.flow.startPhoto(style: .single)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        let temporary = try #require(h.flow.currentComposite)
        defer { try? FileManager.default.removeItem(at: temporary.fileURL.deletingLastPathComponent()) }
        #expect(FileManager.default.fileExists(atPath: temporary.fileURL.path))
        #expect(!h.store.isDurableMedia(at: temporary.fileURL))
        #expect(h.flow.printLine == nil)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.isEmpty)
        #expect(h.saved.all == ["photo"])
        #expect(h.store.lastError != nil)
    }

    @Test func recoveryRetakeDiscardsRejectedOutputBeforePhotosAndPrint() async throws {
        let h = FlowHarness { $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        try Data("blocked".utf8).write(to: h.store.eventDirectory.appendingPathComponent("Composites"))
        h.flow.startPhoto(style: .single)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        let rejected = try #require(h.flow.currentComposite)
        h.flow.retake()
        await h.clock.settle()
        #expect(!FileManager.default.fileExists(atPath: rejected.fileURL.path))
        #expect(h.saved.all.isEmpty)
        #expect(h.queue.items.isEmpty)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        let accepted = try #require(h.flow.currentComposite)
        #expect(accepted.id != rejected.id)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.map(\.composite.id) == [accepted.id])
        #expect(h.saved.all == ["photo"])
    }

    @Test func testSessionRecoveryNeverSavesToPhotosOrPrintsInHardwareTestMode() async throws {
        let h = FlowHarness(hardwareTestMode: true) { $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        try Data("blocked".utf8).write(to: h.store.eventDirectory.appendingPathComponent("TestSessions"))
        h.flow.startPhoto(style: .single)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        #expect(h.flow.currentComposite?.isTest == true)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.isEmpty)
        #expect(h.saved.all.isEmpty)
        #expect(h.store.composites().isEmpty)
    }
    @Test func operatorIdleTimeoutResetsOnActivity() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.requestOperatorMode()
        await h.clock.advance(by: .seconds(19))
        #expect(router.mode == .operatorPin)
        router.noteActivity()
        await h.clock.advance(by: .seconds(19))
        #expect(router.mode == .operatorPin)
        await h.clock.advance(by: .seconds(1))
        #expect(router.mode == .guest)
        router.openOperatorMode()
        await h.clock.advance(by: .seconds(119))
        #expect(router.mode == .operatorMode)
        await h.clock.advance(by: .seconds(1))
        #expect(router.mode == .guest)
    }

    /// `-shortTimeouts`: the router closes Operator Mode after the timeout it's given,
    /// still counting down the last 10 s; the flag counts only in the test sandbox.
    @Test func shortOperatorIdleTimeoutStillWarnsThenCloses() async {
        #expect(KioskLaunch.shortTimeoutsApply(requested: true, inSandbox: true))
        #expect(!KioskLaunch.shortTimeoutsApply(requested: true, inSandbox: false))
        #expect(!KioskLaunch.shortTimeoutsApply(requested: false, inSandbox: true))
        #expect(KioskRouter.operatorIdleTimeout == .seconds(120))
        #expect(ShortTimeouts.operatorIdle < KioskRouter.operatorIdleTimeout)
        #expect(ShortTimeouts.sessionFlow.reviewOverride == .seconds(3))
        #expect(SessionFlow.Timings().reviewOverride == nil)
        #expect(ShortTimeouts.attractRecents.idleBeforeShowcase < AttractRecentsModel.Timings().idleBeforeShowcase)

        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock, operatorIdleTimeout: .seconds(20))
        router.openOperatorMode()
        await h.clock.advance(by: .seconds(9))
        #expect(router.mode == .operatorMode)
        #expect(router.idleWarningSecondsLeft == nil)
        await h.clock.advance(by: .seconds(1))
        #expect(router.idleWarningSecondsLeft == 10)
        await h.clock.advance(by: .seconds(9))
        #expect(router.mode == .operatorMode)
        await h.clock.advance(by: .seconds(1))
        #expect(router.mode == .guest)
    }

    @Test func operatorIdleHoldsNestAndResumeFreshTimer() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.openOperatorMode()
        await h.clock.advance(by: .seconds(19))
        router.beginIdleHold()
        await h.clock.advance(by: .seconds(40))
        #expect(router.mode == .operatorMode)
        router.beginIdleHold()
        router.endIdleHold()
        await h.clock.advance(by: .seconds(40))
        #expect(router.mode == .operatorMode)
        router.endIdleHold()
        await h.clock.advance(by: .seconds(119))
        #expect(router.mode == .operatorMode)
        await h.clock.advance(by: .seconds(1))
        #expect(router.mode == .guest)
    }

    @Test func hardwareTestPhotoNeverQueuesPrint() async throws {
        let h = FlowHarness(hardwareTestMode: true)
        h.flow.startPhoto()
        #expect(h.flow.isTestSession)
        let done = await h.clock.advance(until: { h.flow.screen == .attract && h.flow.currentComposite != nil },
                                         limit: .seconds(60))
        #expect(done)
        #expect(h.flow.currentComposite?.isTest == true)
        #expect(h.store.composites().isEmpty)
        #expect(h.store.composites(includingTests: true).count == 1)
        #expect(h.queue.items.isEmpty)
        #expect(h.printer.printedCount == 0)
    }

    /// Outside the test sandbox `-hardwareTest` never holds a Print for later (it would print on the
    /// booth's next normal launch): no sheet limit, and its test Sessions drop their Prints.
    @Test func hardwareTestOutsideTheSandboxDropsPrintsAndHoldsNone() async {
        #expect(KioskLaunch.hardwareTestSheetLimit(hardwareTest: true, hardwarePrint: false, inSandbox: false) == nil)
        #expect(KioskLaunch.hardwareTestSheetLimit(hardwareTest: true, hardwarePrint: true, inSandbox: false) == nil)
        #expect(KioskLaunch.hardwareTestMarksSessions(hardwareTest: true, inSandbox: false))
        // In the sandbox (wiped at the next launch) Prints are held instead, and Sessions are ordinary.
        #expect(KioskLaunch.hardwareTestSheetLimit(hardwareTest: true, hardwarePrint: false, inSandbox: true) == 0)
        #expect(KioskLaunch.hardwareTestSheetLimit(hardwareTest: true, hardwarePrint: true, inSandbox: true) == 1)
        #expect(!KioskLaunch.hardwareTestMarksSessions(hardwareTest: true, inSandbox: true))
        #expect(KioskLaunch.hardwareTestSheetLimit(hardwareTest: false, hardwarePrint: true, inSandbox: true) == nil)

        let h = FlowHarness(hardwareTestMode: KioskLaunch.hardwareTestMarksSessions(hardwareTest: true, inSandbox: false)) {
            $0.printingEnabled = true
        }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.queue.sheetLimit = KioskLaunch.hardwareTestSheetLimit(hardwareTest: true, hardwarePrint: false, inSandbox: false)
        h.flow.startPhoto(style: .single)
        let done = await h.clock.advance(until: { h.flow.screen == .attract && h.flow.currentComposite != nil },
                                         limit: .seconds(60))
        #expect(done)
        #expect(h.queue.items.isEmpty)
        #expect(h.printer.printedCount == 0)
    }

    @Test func hardwareTestGuestbookStaysOutOfGallery() async {
        let h = FlowHarness(hardwareTestMode: true)
        h.flow.startGuestbook()
        #expect(h.flow.isTestSession)
        await h.trace(for: .seconds(20), at: [(.seconds(5), { h.flow.finishRecording() })])
        #expect(h.store.guestbookMessages().isEmpty)
        #expect(h.store.guestbookMessages(includingTests: true).count == 1)
    }

    private let photoPath: [GuestScreen] = [
        .attract,
        .countdown(shot: 1, remaining: 5), .countdown(shot: 1, remaining: 4), .countdown(shot: 1, remaining: 3),
        .countdown(shot: 1, remaining: 2), .countdown(shot: 1, remaining: 1),
        .shotMoment(shot: 1),
        .countdown(shot: 2, remaining: 3), .countdown(shot: 2, remaining: 2), .countdown(shot: 2, remaining: 1),
        .shotMoment(shot: 2),
        .countdown(shot: 3, remaining: 3), .countdown(shot: 3, remaining: 2), .countdown(shot: 3, remaining: 1),
        .shotMoment(shot: 3),
        .makingPrint, .review, .thankYou, .attract,
    ]

    @Test func happyPhotoPath() async throws {
        let h = FlowHarness { $0.copiesPerSession = 2 }
        h.flow.startPhoto()
        #expect(h.flow.activeSession == .photo)
        let screens = await h.trace(for: .seconds(60))
        #expect(screens == photoPath)
        #expect(h.camera.shotsTaken == 3)
        #expect(h.flow.shots.count == 3)
        #expect(h.flow.shotThumbnails.count == 3)
        #expect(h.flow.compositeImage?.size == LayoutPreset.heroAndTwo.canvasSize)
        let composite = try #require(h.flow.currentComposite)
        #expect(FileManager.default.fileExists(atPath: composite.fileURL.path))
        #expect(h.store.composites().map(\.id) == [composite.id])
        #expect(h.queue.items.count == 1)
        #expect(h.queue.items.first?.copies == 2)
        #expect(h.queue.items.first?.composite.id == composite.id)
        #expect(h.flow.activeSession == nil)
    }

    @Test func photoTimingsComeFromTheEvent() async {
        let h = FlowHarness {
            $0.firstShotCountdown = 2
            $0.betweenShotsCountdown = 1
        }
        h.flow.startPhoto()
        let screens = await h.trace(for: .seconds(50))
        #expect(screens.prefix(6) == [
            .attract, .countdown(shot: 1, remaining: 2), .countdown(shot: 1, remaining: 1), .shotMoment(shot: 1),
            .countdown(shot: 2, remaining: 1), .shotMoment(shot: 2),
        ])
        #expect(screens.last == .attract)
    }

    @Test func shutterLeadStartsShotBeforeFlash() async {
        let h = FlowHarness { $0.firstShotCountdown = 3 }
        h.camera.shutterLead = .seconds(1)
        h.flow.startPhoto()
        await h.clock.advance(by: .seconds(2))
        #expect(h.camera.shotStartTimes == [.seconds(2)])
        #expect(h.flow.screen == .countdown(shot: 1, remaining: 1))
        await h.clock.advance(by: .seconds(1))
        #expect(h.flow.screen == .shotMoment(shot: 1))
    }

    @Test func zeroShutterLeadFiresAtCountdownEnd() async {
        let h = FlowHarness { $0.firstShotCountdown = 3 }
        h.flow.startPhoto()
        await h.clock.advance(by: .seconds(2))
        #expect(h.camera.shotStartTimes.isEmpty)
        await h.clock.advance(by: .seconds(1))
        #expect(h.camera.shotStartTimes == [.seconds(3)])
        #expect(h.flow.screen == .shotMoment(shot: 1))
    }

    @Test func shutterLeadClampsToCountdownLength() async {
        let h = FlowHarness { $0.firstShotCountdown = 3 }
        h.camera.shutterLead = .seconds(5)
        h.flow.startPhoto()
        await h.clock.settle()
        #expect(h.camera.shotStartTimes == [.zero])
        #expect(h.flow.screen == .countdown(shot: 1, remaining: 3))
        await h.clock.advance(by: .seconds(3))
        #expect(h.flow.screen == .shotMoment(shot: 1))
    }

    @Test func cancellingDuringShutterLeadCancelsShot() async {
        let h = FlowHarness { $0.firstShotCountdown = 3 }
        h.camera.shutterLead = .seconds(1)
        h.camera.shotDelay = .seconds(10)
        h.flow.startPhoto()
        await h.clock.advance(by: .milliseconds(2500))
        #expect(h.camera.shotStartTimes == [.seconds(2)])
        h.flow.cancelSession()
        await h.clock.settle()
        #expect(h.camera.cancelledShots == 1)
        #expect(h.flow.screen == .attract)
        await h.clock.advance(by: .seconds(12))
        #expect(h.camera.shotsTaken == 0)
        #expect(h.flow.shots.isEmpty)
    }

    @Test func previousShotIsCollectedBeforeNextEarlyShutter() async {
        let h = FlowHarness {
            $0.firstShotCountdown = 3
            $0.betweenShotsCountdown = 3
        }
        h.camera.shutterLead = .seconds(1)
        h.camera.shotDelay = .milliseconds(3500)
        h.flow.startPhoto()
        await h.clock.advance(by: .seconds(6))
        #expect(h.camera.shotStartTimes == [.seconds(2), .seconds(6)])
        #expect(h.flow.shots.count == 1)
        #expect(h.flow.screen == .countdown(shot: 2, remaining: 1))
    }

    @Test func cancellingDoesNotCancelANewSessionShot() async {
        let h = FlowHarness { $0.firstShotCountdown = 3 }
        h.camera.shutterLead = .seconds(3)
        h.camera.shotDelay = .seconds(10)
        h.flow.startPhoto()
        await h.clock.settle()
        h.flow.cancelSession()
        h.flow.startPhoto()
        await h.clock.settle()
        #expect(h.camera.shotStartTimes == [.zero, .zero])
        #expect(h.camera.cancelledShots == 1)
        await h.clock.advance(by: .seconds(3))
        #expect(h.flow.screen == .shotMoment(shot: 1))
        #expect(h.camera.cancelledShots == 1)
    }

    @Test func slowPreviousDownloadDoesNotFreezeCountdown() async {
        let h = FlowHarness { $0.firstShotCountdown = 3 }
        h.camera.shutterLead = .seconds(1)
        h.camera.shotDelay = .seconds(8)
        h.flow.startPhoto()
        await h.clock.advance(by: .seconds(5))
        #expect(h.flow.screen == .countdown(shot: 2, remaining: 2))
        await h.clock.advance(by: .seconds(1))
        #expect(h.flow.screen == .countdown(shot: 2, remaining: 1))
        await h.clock.advance(by: .seconds(1))
        // Holds the last digit for the late-Shot grace before Hang on.
        #expect(h.flow.screen == .countdown(shot: 2, remaining: 1))
        await h.clock.advance(by: .seconds(1))
        #expect(h.flow.screen == .hangOn)
        #expect(h.camera.shotStartTimes == [.seconds(2)])
        await h.clock.advance(by: .seconds(2))
        #expect(h.flow.screen == .countdown(shot: 2, remaining: 3))
    }

    @Test func slightlyLateDownloadFiresLateInsteadOfRecounting() async {
        let h = FlowHarness { $0.firstShotCountdown = 3 }
        h.camera.shutterLead = .seconds(1)
        // Shot 1 fires at 2 s and lands at 6.5 s; Shot 2 was due to fire at 6 s.
        h.camera.shotDelay = .milliseconds(4500)
        h.flow.startPhoto()
        await h.clock.advance(by: .milliseconds(7200))
        #expect(h.flow.screen == .countdown(shot: 2, remaining: 1))
        #expect(h.camera.shotStartTimes == [.seconds(2), .milliseconds(6500)])
        await h.clock.advance(by: .milliseconds(400))
        #expect(h.flow.screen == .shotMoment(shot: 2))
    }

    @Test func guestbookWithDone() async {
        let h = FlowHarness()
        #expect(h.flow.offersGuestbook)
        h.flow.startGuestbook()
        // Get ready takes 3 s, then 0.2 s for the Recording screen to settle; tap Done 4.8 s into recording (steps are 250 ms).
        let screens = await h.trace(for: .seconds(30), at: [(.milliseconds(8000), { h.flow.finishRecording() })])
        #expect(screens == [
            .attract, .getReady(remaining: 3), .getReady(remaining: 2), .getReady(remaining: 1),
            .recording(elapsed: 0), .recording(elapsed: 1), .recording(elapsed: 2), .recording(elapsed: 3),
            .recording(elapsed: 4), .playback, .thankYou, .attract,
        ])
        let message = h.store.guestbookMessages().first
        #expect(message != nil)
        #expect(abs((message?.duration ?? 0) - 4.8) < 0.01)
        #expect(h.recorder.isRecording == false)
        #expect(h.queue.items.isEmpty)
    }

    @Test func guestbookStopsAfterThirtySeconds() async {
        let h = FlowHarness()
        h.flow.startGuestbook()
        var sawLimit = false
        var screens: [GuestScreen] = []
        for _ in 0..<(80 * 4) {
            await h.clock.advance(by: .milliseconds(250))
            if h.flow.recordingSecondsLeft == 1 { sawLimit = true }
            if screens.last != h.flow.screen { screens.append(h.flow.screen) }
        }
        #expect(sawLimit)
        #expect(screens.contains(.recording(elapsed: 29)))
        #expect(!screens.contains(.recording(elapsed: 30)))
        #expect(screens.suffix(3) == [.playback, .thankYou, .attract])
        #expect(h.flow.currentGuestbookMessage?.duration == 30)
    }

    @Test func guestbookUnavailableWithoutCaptureCard() {
        let h = FlowHarness()
        h.preview.isCaptureCardConnected = false
        #expect(!h.flow.offersGuestbook)
        #expect(h.flow.offersPhoto)
        h.flow.startGuestbook()
        #expect(h.flow.screen == .attract)
        #expect(h.flow.activeSession == nil)
    }

    @Test func guestbookRemainsOfferedWithFrontRecorderWhenCardIsAbsent() {
        let h = FlowHarness()
        h.preview.isCaptureCardConnected = false
        h.recorder.requiresCaptureCard = false
        #expect(h.flow.offersGuestbook)
        h.flow.startGuestbook()
        #expect(h.flow.activeSession == .guestbook)
    }

    @Test func guestbookPreparesTheRecorderBeforeGetReadyAndReleasesItForPlayback() async {
        let h = FlowHarness()
        h.flow.startGuestbook()
        var callsAt: [String: [String]] = [:]
        for _ in 0..<(30 * 4) {
            await h.clock.advance(by: .milliseconds(250))
            if h.flow.screen.name == GuestScreen.getReady(remaining: 3).name, callsAt["getReady"] == nil {
                callsAt["getReady"] = h.recorder.calls
            }
            if h.flow.screen == .recording(elapsed: 2) { h.flow.finishRecording() }
            if h.flow.screen == .playback, callsAt["playback"] == nil { callsAt["playback"] = h.recorder.calls }
        }
        #expect(callsAt["getReady"] == ["prepare"])
        #expect(callsAt["playback"] == ["prepare", "start", "stop", "finish"])
        #expect(h.flow.screen == .attract)
    }

    @Test func guestbookWhoseCameraWontStartEndsWithThankYou() async {
        let h = FlowHarness()
        h.recorder.failNextPrepare = true
        h.flow.startGuestbook()
        let screens = await h.trace(for: .seconds(20))
        #expect(screens == [.attract, .thankYou, .attract])
        #expect(h.flow.activeSession == nil)
        #expect(!h.recorder.calls.contains("start"))
        #expect(h.recorder.calls.last == "finish")
        #expect(h.store.guestbookMessages().isEmpty)
        // The next guest can try again.
        h.flow.startGuestbook()
        #expect(h.flow.activeSession == .guestbook)
    }

    @Test func cancelledGuestbookReleasesTheRecorder() async {
        let h = FlowHarness()
        h.flow.startGuestbook()
        await h.clock.advance(by: .seconds(5))
        #expect(h.recorder.isRecording)
        h.flow.cancelSession()
        await h.clock.settle()
        #expect(h.recorder.calls.contains("finish"))
        #expect(!h.recorder.isRecording)
    }

    @Test func guestbookNotOfferedByPhotoOnlyEvent() {
        let h = FlowHarness { $0.sessionKinds = .photo }
        #expect(!h.flow.offersGuestbook)
    }

    @Test func cameraDropAndRecovery() async {
        let h = FlowHarness()
        h.flow.startPhoto()
        // Shot 1 fires at 5 s; drop at 7.1 s (countdown for Shot 2), back at 17 s.
        let screens = await h.trace(for: .seconds(80), at: [
            (.milliseconds(7100), { h.camera.simulateDrop() }),
            (.seconds(17), { h.camera.simulateReconnect() }),
        ])
        let hangOn = screens.firstIndex(of: .hangOn)
        #expect(hangOn != nil)
        if let hangOn {
            #expect(screens[hangOn - 1] == .countdown(shot: 2, remaining: 2))
            // Carries on from the next Shot not yet taken.
            #expect(screens[hangOn + 1] == .countdown(shot: 2, remaining: 3))
        }
        #expect(screens.suffix(4) == [.makingPrint, .review, .thankYou, .attract])
        #expect(h.camera.shotsTaken == 3)
        #expect(h.flow.shots.count == 3)
        #expect(h.queue.items.count == 1)
    }

    @Test func cameraDropWithoutRecoveryEndsGracefully() async {
        let h = FlowHarness()
        h.flow.start()
        h.flow.startPhoto()
        let screens = await h.trace(for: .seconds(60), at: [(.milliseconds(7100), { h.camera.simulateDrop() })])
        #expect(screens.suffix(3) == [.hangOn, .thankYou, .breather])
        #expect(h.queue.items.isEmpty)
        #expect(h.flow.currentComposite == nil)
        #expect(h.flow.activeSession == nil)
        h.flow.stop()
    }

    @Test func failedShotIsRetaken() async {
        let h = FlowHarness()
        h.camera.failNextShot = true
        h.flow.startPhoto()
        let screens = await h.trace(for: .seconds(65))
        // No Hang on (the camera is still there): Shot 1 is simply counted down again.
        #expect(!screens.contains(.hangOn))
        #expect(screens.filter { $0 == .countdown(shot: 1, remaining: 5) }.count == 2)
        #expect(screens.suffix(4) == [.makingPrint, .review, .thankYou, .attract])
        #expect(h.flow.shots.count == 3)
        #expect(h.queue.items.count == 1)
    }

    @Test func noCameraAtAllShowsBreather() async {
        let h = FlowHarness()
        h.flow.start()
        h.camera.simulateDrop()
        await h.clock.advance(by: .seconds(2))
        #expect(h.flow.screen == .breather)
        h.flow.startPhoto()
        #expect(h.flow.activeSession == nil)
        h.camera.simulateReconnect()
        await h.clock.advance(by: .seconds(2))
        #expect(h.flow.screen == .attract)
        h.flow.stop()
    }

    @Test func nothingWaitsForATapAfterPhotoStart() async {
        let h = FlowHarness()
        h.flow.startPhoto()
        await h.clock.advance(by: .seconds(1))
        #expect(h.flow.screen != .attract)
        let backToAttract = await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(60))
        #expect(backToAttract)
        #expect(h.queue.items.count == 1)
    }

    @Test func nothingWaitsForATapAfterGuestbookStart() async {
        let h = FlowHarness()
        h.flow.startGuestbook()
        await h.clock.advance(by: .seconds(1))
        #expect(h.flow.screen != .attract)
        let backToAttract = await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(90))
        #expect(backToAttract)
        #expect(h.store.guestbookMessages().count == 1)
    }

    @Test func cancelSessionReturnsToAttract() async {
        let h = FlowHarness()
        h.flow.startGuestbook()
        await h.clock.advance(by: .seconds(5))
        #expect(h.recorder.isRecording)
        h.flow.cancelSession()
        #expect(h.flow.screen == .attract)
        await h.clock.advance(by: .seconds(40))
        #expect(h.flow.screen == .attract)
        #expect(h.recorder.isRecording == false)
        #expect(h.store.guestbookMessages().isEmpty)
    }

    @Test func secondTapIsIgnoredMidSession() async {
        let h = FlowHarness()
        h.flow.startPhoto()
        await h.clock.advance(by: .seconds(2))
        h.flow.startPhoto()
        h.flow.startGuestbook()
        #expect(h.flow.activeSession == .photo)
        #expect(h.flow.screen == .countdown(shot: 1, remaining: 3))
    }
}

private actor PhotosFailureGate {
    private var released = false
    private var waiting: CheckedContinuation<Void, Never>?

    func save() async throws {
        if !released {
            await withCheckedContinuation { waiting = $0 }
        }
        throw CocoaError(.fileWriteNoPermission)
    }

    func fail() {
        released = true
        waiting?.resume()
        waiting = nil
    }
}

// Router tests share the serialized suite so their clock-driven steps don't interleave with others.
extension SessionFlowTests {
    @Test func pinGatesOperatorMode() {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store)
        router.requestOperatorMode()
        #expect(router.mode == .operatorPin)
        #expect(!router.submitPIN("0000"))
        #expect(router.failedPINAttempts == 1)
        #expect(router.mode == .operatorPin)
        #expect(router.submitPIN("1234"))
        #expect(router.mode == .operatorMode)
        router.exitOperatorMode()
        #expect(router.mode == .guest)
        #expect(h.flow.screen == .attract)
    }

    @Test func testSessionLeavesOperatorModeAndRuns() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store)
        router.openOperatorMode(.testSession)
        router.startTestSession(.photo)
        #expect(router.mode == .guest)
        #expect(h.flow.activeSession == .photo)
        #expect(h.flow.isTestSession)
        await h.clock.advance(by: .seconds(1))
        let done = await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(60))
        #expect(done)
        #expect(h.store.composites().isEmpty)
        #expect(h.store.composites(includingTests: true).count == 1)
    }
}

@MainActor
struct PrefocusTests {
    @Test func countdownStartsFocusingAndCancelReleasesIt() async throws {
        let fakes = FakeDevices()
        let camera = fakes.camera
        #expect(camera.focusCalls.isEmpty)
        // The protocol's defaults are no-ops for cameras that can't prefocus.
        let plain: any MainCamera = FakeFallbackCamera()
        plain.prepareShot()
        plain.cancelPreparedShot()
        camera.prepareShot()
        camera.cancelPreparedShot()
        #expect(camera.focusCalls == [true, false])
    }
}

/// Thread-safe record of library saves (the flow saves from detached tasks).
final class SavedData: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Data] = []
    func add(_ item: Data) { lock.lock(); items.append(item); lock.unlock() }
    var all: [Data] { lock.lock(); defer { lock.unlock() }; return items }
}

final class SavedItems: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ item: String) { lock.lock(); items.append(item); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

@MainActor
struct SaveToPhotosTests {
    @Test func guestbookMessageGoesToPhotosWhenEnabled() async throws {
        let h = FlowHarness { $0.saveToPhotos = true }
        h.flow.startGuestbook()
        _ = await h.trace(for: .seconds(12), at: [(.seconds(6), { h.flow.finishRecording() })])
        try await Task.sleep(for: .milliseconds(200))
        #expect(h.saved.all.contains("video"))
    }

    @Test func nothingGoesToPhotosWhenDisabled() async throws {
        let h = FlowHarness { $0.saveToPhotos = false }
        h.flow.startGuestbook()
        _ = await h.trace(for: .seconds(12), at: [(.seconds(6), { h.flow.finishRecording() })])
        try await Task.sleep(for: .milliseconds(200))
        #expect(h.saved.all.isEmpty)
    }
}
