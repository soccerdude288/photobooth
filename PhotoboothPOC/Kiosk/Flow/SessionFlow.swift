import Foundation
import ImageIO
import Observation
import UIKit

/// The guest state machine.
///
/// Photo Session: Countdown → Shot moment, ×1 or ×3 → Composite → Review → Thank you → Attract.
/// A Retake on Review redoes the Shots; the Print is enqueued only when Review ends (Done,
/// auto-advance or walk-off), so a retake never wastes paper. At an Event that prints on request
/// (`Event.printsOnRequest`) only Review's Print (`requestPrint()`) queues one; it ends Review too. When the Event allows it, a guest can
/// also switch Review's Layout (`switchLayout(to:)`), which re-renders the same Shots.
/// GIF Session: Countdown → preview frames → GIF Review → Thank you → Attract.
/// Guestbook Session: Get ready → Recording (Done or 30 s) → Playback → Thank you → Attract.
/// Everything after the start advances by itself on the injected clock; nothing waits for a tap.
///
/// Shots are pipelined: the shutter starts shortly before countdown 0 to account for camera lag;
/// the Shot downloads during the Shot moment and next countdown, and is collected before the next fires.
///
/// Failures:
/// - Camera drops mid-Session → Hang on. If the camera is back within
///   `cameraRecoveryWindow` the Session carries on from the next Shot not yet taken (Shots
///   already taken are kept). Otherwise the Session ends gracefully (Thank you, no Print).
/// - A Shot fails with the camera still connected → that Shot is retaken (countdown again).
///   After `maxCameraRecoveries` drops/failures in one Session it ends gracefully.
/// - No camera at all while idle → Breather until it returns (needs `start()`).
/// - Capture Card down → `offersGuestbook` is false; Attract offers Photo only.
@Observable
@MainActor
final class SessionFlow {
    struct Timings: Sendable {
        var shotMoment: Duration = .seconds(1)
        /// Making your print stays up at least this long, so it never flashes by.
        var makingPrintMinimum: Duration = .milliseconds(1500)
        /// When set (e.g. `-shortTimeouts`), overrides `Event.reviewSeconds` for Review's initial wait.
        var reviewOverride: Duration? = nil
        /// Review's wait after a guest closes the share UI.
        var reviewAfterShare: Duration = .seconds(8)
        /// A guest hold with no touches for this long is dropped, so a walked-away guest can't freeze the booth.
        var guestHoldLimit: Duration = .seconds(45)
        /// A touch on Review ("keep looking") restarts the auto-advance at this length...
        var reviewTouchWait: Duration = .seconds(10)
        /// ...but Review never stays up longer than this in total (share holds aside).
        var reviewHoldCap: Duration = .seconds(60)
        /// Retakes a guest gets per Photo Session (when the Event allows them).
        var retakesPerSession = 1
        /// Hang on offers "Start over" after this long.
        var hangOnStartOverDelay: Duration = .seconds(20)
        var choice: Duration = .seconds(15)
        var gifCountdownSeconds = 3
        var thankYou: Duration = .seconds(3)
        var getReadySeconds = 3
        var recordingLimitSeconds = 30
        /// Added to the message's duration before Playback moves on by itself.
        var playbackPadding: Duration = .milliseconds(500)
        var cameraRecoveryWindow: Duration = .seconds(30)
        /// How late the previous Shot's download may land and the next Shot still fires (late, with
        /// its flash moved to match) instead of the countdown starting over.
        var lateShotGrace: Duration = .seconds(1)
        /// How long before firing (or before a GIF's first frame) the camera starts focusing.
        var focusAhead: Duration = .milliseconds(1200)
        /// How long after `takeShot()` the flash waits for the camera's S2 moment before keeping
        /// the countdown's timing (`ShutterTiming.pressTimeout`).
        var shutterPressTimeout: Duration = ShutterTiming.pressTimeout
        /// Hang-ons allowed per Session before it ends gracefully.
        var maxCameraRecoveries = 3
        var pollInterval: Duration = .milliseconds(250)
        var idlePollInterval: Duration = .seconds(1)
        /// How long before firing a jump scare starts (`Event.jumpScare`): after the half-press
        /// (`focusAhead`), so focus is locked. Tuned on the kit.
        var scareLead: Duration = .milliseconds(600)
        /// How long "Still going?" waits for a tap or a thumbs-up before the chain ends.
        var nonstopCheckIn: Duration = .seconds(6)

        init() {}
    }

    // MARK: Observable state (read by the guest screens)

    private(set) var screen: GuestScreen = .attract
    /// The Session in progress, nil when idle.
    private(set) var activeSession: SessionKind?
    /// The Session in progress was started from Operator Mode's Test Session.
    private(set) var isTestSession = false
    /// 1-based number of the Shot being counted down or just taken; 0 when idle.
    private(set) var currentShot = 0
    /// Total seconds of the countdown on screen (for the ring's progress).
    private(set) var countdownTotal = 0
    /// The Pose Hint for the countdown on screen: a new one each Shot, nil when the Event has Pose hints off.
    private(set) var currentPoseHint: PoseHint?
    /// Chooses the hints; tests give it a seed.
    @ObservationIgnored var poseHintPicker = PoseHintPicker(seed: UInt64.random(in: .min ... .max))
    /// The Shot `currentPoseHint` was chosen for, so a retried countdown keeps its hint.
    @ObservationIgnored private var poseHintShot = 0
    /// Where the group size comes from; nil means the anyone hints only.
    @ObservationIgnored var groupSizeSource: (any GroupSizeSource)?
    /// Watches for a thumbs-up at Nonstop's check-in; nil means only a tap keeps the chain going.
    @ObservationIgnored var thumbsUpSource: (any ThumbsUpSource)?
    @ObservationIgnored private var isSensingGroupSize = false
    /// Shot 1's hint is waiting for the first readings of the group size.
    @ObservationIgnored private var poseHintHeld = false
    /// Shots downloaded so far this Session (full-size JPEG data).
    private(set) var shots: [Shot] = []
    /// This Session's Shot, flash and Review timings, for runs on the real kit.
    private(set) var kitTimings = KitTimings()
    @ObservationIgnored private var sessionStarted: (() -> Duration)?
    @ObservationIgnored private var shotStarted: (() -> Duration)?
    @ObservationIgnored private var lastFlash: (() -> Duration)?
    /// Downscaled images of `shots` (~1600 px), for Making your print's fanned thumbnails.
    private(set) var shotThumbnails: [UIImage] = []
    /// The most recent downloaded Shot, downscaled (for Hang on's blurred last frame).
    private(set) var lastShotImage: UIImage?
    /// A Shot that has downloaded but that `collect` hasn't taken yet (it does, at the next countdown),
    /// so Shot moment can show it sharp when it lands inside the moment. Cleared on collect and reset.
    private(set) var arrivedShot: ArrivedShot?
    /// This Session's Composite once saved.
    private(set) var currentComposite: Composite?
    /// The rendered Composite image (shown on Review), set even if saving it failed.
    private(set) var compositeImage: UIImage?
    /// The Print queued for this Session's Composite.
    private(set) var currentPrint: Print?
    /// This Session's Guestbook Message (for Playback).
    private(set) var currentGuestbookMessage: GuestbookMessage?
    private(set) var photoStyle: PhotoStyle = .collage
    private(set) var gifStyle: GifStyle = .stopMotion
    private(set) var currentGif: Gif?
    private(set) var gifData: Data?
    private(set) var gifFrameImage: UIImage?
    /// The banner over a Boomerang's capture: REC, then Done!. Nil otherwise.
    private(set) var gifBanner: GifBanner?
    /// Stop-motion poses taken this Session. The capture screen flashes on each, at the burst.
    private(set) var gifPosesTaken = 0
    /// Plays the GIF Session's sounds (gated by Countdown sounds); tests give it a spy.
    @ObservationIgnored var gifCues: any GifCuePlaying = GifSounds()
    /// Pinned to a screen by `-screen` (no timers run).
    private(set) var isPinned = false
    /// A guest is sharing from Review: its auto-advance is paused (see `beginGuestHold()`).
    private(set) var isGuestHolding = false

    /// Retakes used this Session.
    private(set) var retakesUsed = 0
    /// How many times a touch has restarted Review's auto-advance (the progress bar restarts on change).
    private(set) var reviewTouches = 0
    /// Length of Review's current auto-advance wait.
    private(set) var reviewWait: Duration = .zero
    /// Hang on has lasted long enough to offer "Start over" (`cancelByGuest()`).
    private(set) var hangOnStartOverAvailable = false
    /// The Layout a guest picked on Review. It replaces the Event's for the rest of the Session (a
    /// Retake renders with it) and is never written to the Event.
    private(set) var chosenLayout: Layout?
    /// The Layout this Collage Session took from the Event's Layout cycle (`Event.layoutCycleIDs`), or
    /// nil when the Event doesn't cycle. It is the Session's base Layout (`eventLayout`), so Review's
    /// switch offers alternatives to it and a Retake keeps it. Never written to the Event's `layoutID`.
    private(set) var cycledLayout: Layout?
    /// Shuffles the Layout cycle; tests give it a seed.
    @ObservationIgnored var layoutCycleGenerator = SeededGenerator(seed: UInt64.random(in: .min ... .max))
    /// A Layout switch is rendering: Review keeps the previous Composite until the new one is saved.
    private(set) var isSwitchingLayout = false

    // MARK: Derived

    /// The preset of the Session in progress.
    var activePreset: SessionPreset? {
        // Each Session of a chain belongs to the Preset the guest started (Nonstop).
        if let chain, activeSession != nil { return chain.preset }
        switch activeSession {
        case .photo:
            switch photoStyle {
            case .single: return .single
            case .collage: return .collage
            case .strip: return .strip
            }
        case .gif: return gifStyle == .stopMotion ? .stopMotion : .boomerang
        case .guestbook: return .message
        case nil: return nil
        }
    }
    /// A guest may cancel on this screen: Countdown, Shot moment, GIF/Message countdowns, Hang on.
    var canCancelByGuest: Bool {
        guard !isPinned, activeSession != nil else { return false }
        switch screen {
        case .countdown, .shotMoment, .gifCountdown, .getReady, .hangOn: return true
        default: return false
        }
    }
    var retakesLeft: Int { max(0, timings.retakesPerSession - retakesUsed) }
    /// Review may offer Retake right now.
    var canRetake: Bool {
        screen == .review && activeSession == .photo && event.allowRetake && retakesLeft > 0
            && !isGuestHolding && !reviewDoneRequested && !reviewRetakeRequested && !isSwitchingLayout
    }
    /// Where the Print for this Session stands in line (data for Review's "You're #3 · about 2½ min").
    /// Before Review ends the Print isn't enqueued yet, so this is the place it will take.
    struct PrintLine: Equatable, Sendable {
        var position: Int
        var wait: Duration
    }
    var printLine: PrintLine? {
        guard event.printingEnabled, !isTestSession, !hardwareTestMode, activeSession == .photo,
              activePreset?.neverPrints != true, !isDigitalOnly else { return nil }
        if let job = currentPrint {
            guard let position = printQueue.position(of: job.id), let wait = printQueue.estimatedWait(of: job.id) else { return nil }
            return PrintLine(position: position, wait: wait)
        }
        guard pendingOutput?.composite != nil else { return nil }
        return PrintLine(position: printQueue.nextPosition,
                         wait: printQueue.estimatedWaitIfEnqueued(copies: event.copiesPerSession))
    }

    /// This Photo Session prints only if a guest taps Print on Review (`Event.printsOnRequest`).
    var printsOnRequest: Bool {
        event.printingEnabled && event.printsOnRequest && !hardwareTestMode && activeSession == .photo
            && activePreset?.neverPrints != true
    }
    /// Review may offer Print right now: the Event prints on request and the printer would take it.
    var canRequestPrint: Bool {
        screen == .review && printsOnRequest && !isDigitalOnly
            && !isGuestHolding && !reviewDoneRequested && !reviewRetakeRequested && !isSwitchingLayout
    }
    /// Whether a Print would be queued for a Photo Session right now, read live from the printer. Making
    /// your print and Review follow it; `finalizePhoto` takes it for good when Review ends.
    func printDecision(printingEnabled: Bool) -> PrintDecision {
        let printer = printQueue.printer
        return PrintDecision.decide(printingEnabled: printingEnabled, printerConfigured: printer.isConfigured,
                                    status: printer.status, hasReported: printer.hasReportedStatus,
                                    queuePaused: printQueue.isPaused)
    }
    /// The Event prints but the printer isn't ready, so this Photo Session queues no Print and the
    /// guest copy offers the digital ways to take the photo home. A Test Session still queues one: its
    /// job is to show the Operator what the printer does.
    var isDigitalOnly: Bool {
        event.printingEnabled && !isTestSession && !hardwareTestMode && activeSession == .photo
            && activePreset?.neverPrints != true && printDecision(printingEnabled: true) == .digital
    }

    var event: Event { store.event }
    /// The big start button: the Event's primary preset, or the first extra that is available
    /// (no Capture Card, no Message). Nil when every configured choice is unavailable.
    var primaryPreset: SessionPreset? {
        let wanted = event.primarySession
        if isAvailable(wanted) { return wanted }
        return event.extraSessions.first(where: isAvailable)
    }
    /// The smaller "Or try" options, in the Event's order, minus anything unavailable.
    var extraPresets: [SessionPreset] {
        let primary = primaryPreset
        return event.extraSessions.filter { $0 != primary && isAvailable($0) }
    }
    private func isAvailable(_ preset: SessionPreset) -> Bool {
        preset != .message || recorder.isAvailable
    }
    var offersPhoto: Bool { event.sessionKinds.offers(.photo) }
    var offersGif: Bool { event.sessionKinds.offers(.gif) }
    /// The Event offers Guestbook Sessions and a recorder is available.
    var offersGuestbook: Bool { event.sessionKinds.offers(.guestbook) && recorder.isAvailable }
    /// Shots this Photo Session takes: one per photo the chosen Layout shows.
    var shotCount: Int { currentLayout.shotCount }
    /// Single Sessions use the Event's 1-slot Layout, Photo strip Sessions its strip Layout, and Collage
    /// Sessions the Layout the cycle gave them, else the Event's Collage Layout.
    var eventLayout: Layout {
        switch photoStyle {
        case .single: return store.singleLayout
        case .strip: return store.stripLayout
        case .collage: return cycledLayout ?? store.collageLayout
        }
    }
    /// The Layout this Photo Session renders with: the guest's pick on Review, else the Event's.
    var currentLayout: Layout { chosenLayout ?? eventLayout }
    /// The Layouts Review offers a guest (`GuestLayoutChoices`), the Event's own first. Empty unless
    /// this is a Photo Session and the Event turns `guestLayoutSwitch` on; just one means no row.
    var layoutChoices: [Layout] {
        guard activeSession == .photo, event.guestLayoutSwitch else { return [] }
        return GuestLayoutChoices.options(current: eventLayout, all: store.layouts.all,
                                          excluded: Set(event.guestLayoutExcludedIDs))
    }
    /// How long Review waits before moving on by itself: the Event's `reviewSeconds`, unless
    /// `timings.reviewOverride` shortens it (`-shortTimeouts`).
    var reviewDuration: Duration { timings.reviewOverride ?? .seconds(max(1, event.reviewSeconds)) }
    var thankYouDuration: Duration { timings.thankYou }
    var recordingLimitSeconds: Int { timings.recordingLimitSeconds }
    var recordingSecondsLeft: Int? {
        if case .recording(let elapsed) = screen { return max(0, timings.recordingLimitSeconds - elapsed) }
        return nil
    }
    /// Playback is muted unless the Event turns sound on.
    var playbackMuted: Bool { !event.playbackSound }

    // MARK: Dependencies

    @ObservationIgnored let camera: any MainCamera
    @ObservationIgnored let recorder: any GuestbookRecorder
    @ObservationIgnored let printQueue: PrintQueue
    @ObservationIgnored let store: EventStore
    @ObservationIgnored let renderer: CompositeRenderer
    @ObservationIgnored let gifCamera: any GifCamera
    @ObservationIgnored let timings: Timings
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let renderInBackground: Bool
    @ObservationIgnored private let savePhoto: @Sendable (Data) async throws -> Void
    @ObservationIgnored private let saveVideo: @Sendable (URL) async throws -> Void
    @ObservationIgnored private let saveGif: @Sendable (Data) async throws -> Void
    @ObservationIgnored private let saveOriginal: @Sendable (Data) async throws -> Void
    @ObservationIgnored private let photosIndex: PhotoLibraryIndex
    @ObservationIgnored private let hardwareTestMode: Bool

    @ObservationIgnored private var sessionTask: Task<Void, Never>?
    /// Keeps the Main Camera half-pressed through a Guestbook Message (`holdGuestbookFocus()`).
    @ObservationIgnored private var guestbookFocusTask: Task<Void, Never>?
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var interrupt: Task<Void, Error>?
    @ObservationIgnored private var activeShotTask: Task<Shot, Error>?
    @ObservationIgnored private var sessionGeneration = 0
    @ObservationIgnored private var doneRequested = false
    @ObservationIgnored private var reviewDoneRequested = false
    @ObservationIgnored private var skipsThankYou = false
    @ObservationIgnored private var guestTouched = false
    @ObservationIgnored private var reviewRetakeRequested = false
    /// A guest tapped Print on Review (`requestPrint()`), at an Event that prints on request.
    @ObservationIgnored private var printRequested = false
    @ObservationIgnored private var reviewTouchPending = false
    /// The Layout `switchLayout(to:)` asked for, until Review's wait picks it up.
    @ObservationIgnored private var requestedLayout: Layout?
    @ObservationIgnored private var hangOnTimer: Task<Void, Never>?
    /// The Composite Review is showing, waiting for the guest's approval before it prints and saves.
    @ObservationIgnored private var pendingOutput: (composite: Composite?, jpeg: Data, shots: [Shot], event: Event)?
    /// Saving the last accepted Session's Original Shots (tests await it).
    @ObservationIgnored private(set) var originalsSave: Task<Void, Never>?
    /// The latest Photos-index change for a Composite. Each waits for the one before, so a switch's
    /// unlink never lands before the link it undoes (tests await it).
    @ObservationIgnored private(set) var photosIndexWork: Task<Void, Never>?
    /// Replaces the Composite render, for tests (a failed render, or one that takes time on the test
    /// clock). Empty JPEG data is a failed render.
    @ObservationIgnored var renderOverride: (@MainActor (CompositeRecipe, [Data]) async -> (image: UIImage, jpeg: Data))?
    /// Works out a Shot's focus for smart crop from its thumbnail (`ShotFocus`); tests replace it.
    @ObservationIgnored var shotFocus: @Sendable (UIImage) async -> NormalisedRect? = { await ShotFocus.compute($0) }
    /// Arrived Shots' focuses still being worked out, by Shot id, until `settleFocuses` keeps them.
    @ObservationIgnored private var pendingFocuses: [UUID: Task<NormalisedRect?, Never>] = [:]
    /// How long the first render of a Session's Composite waits for focuses still being worked out.
    /// A Shot whose focus isn't ready by then is centre-cropped in every render of the Session.
    static let focusWait: Duration = .milliseconds(300)

    /// - Parameters:
    ///   - clock: drives every timed step (tests inject a manual clock).
    ///   - renderInBackground: render Composites and thumbnails off the main actor (tests pass false).
    ///   - savePhoto: saves a Composite JPEG to Photos when the Event asks for it.
    ///   - saveVideo / saveGif: the same for Guestbook Messages and GIFs.
    init(
        camera: any MainCamera,
        recorder: any GuestbookRecorder,
        printQueue: PrintQueue,
        store: EventStore,
        renderer: CompositeRenderer = CompositeRenderer(),
        gifCamera: (any GifCamera)? = nil,
        clock: any Clock<Duration> = ContinuousClock(),
        timings: Timings = Timings(),
        hardwareTestMode: Bool = false,
        renderInBackground: Bool = true,
        savePhoto: @escaping @Sendable (Data) async throws -> Void = { try await PhotoLibrary.save(photo: $0) },
        saveVideo: @escaping @Sendable (URL) async throws -> Void = { try await PhotoLibrary.save(videoAt: $0) },
        saveGif: @escaping @Sendable (Data) async throws -> Void = { try await PhotoLibrary.save(gif: $0) },
        saveOriginal: @escaping @Sendable (Data) async throws -> Void = { try await PhotoLibrary.save(photo: $0) },
        photosIndex: PhotoLibraryIndex = .shared
    ) {
        self.camera = camera
        self.recorder = recorder
        self.printQueue = printQueue
        self.store = store
        self.renderer = renderer
        self.gifCamera = gifCamera ?? FakeGifCamera()
        self.clock = clock
        self.timings = timings
        self.hardwareTestMode = hardwareTestMode
        self.renderInBackground = renderInBackground
        self.savePhoto = savePhoto
        self.saveVideo = saveVideo
        self.saveGif = saveGif
        self.saveOriginal = saveOriginal
        self.photosIndex = photosIndex
        printQueue.onFinished = { [weak self] job in self?.logPrintFinished(job) }
    }

    // MARK: - Commands

    /// A guest tapped a start button: straight to that Session's countdown, no choice screen.
    /// Ignored unless idle on Attract (or Breather) and the preset is on offer.
    func start(_ preset: SessionPreset) {
        guard preset == primaryPreset || extraPresets.contains(preset) else { return }
        launch(preset, isTest: false)
    }

    private func launch(_ preset: SessionPreset, isTest: Bool) {
        switch preset {
        case .strip: startPhoto(style: .strip, isTest: isTest)
        case .collage: startPhoto(style: .collage, isTest: isTest)
        case .single: startPhoto(style: .single, isTest: isTest)
        case .stopMotion: startGif(.stopMotion, isTest: isTest)
        case .boomerang: startGif(.boomerang, isTest: isTest)
        case .message: startGuestbook(isTest: isTest)
        // Every item is a Single (one Shot, the Single Layout), each its own Session.
        case .nonstop: beginChain(.nonstop, isTest: isTest) { _ in .single }
        }
    }

    func offerPhotoChoice() {
        guard canStart, offersPhoto else { return }
        showChoice(.photoChoice)
    }

    func offerGifChoice() {
        guard canStart, offersGif else { return }
        showChoice(.gifChoice)
    }

    private func showChoice(_ choice: GuestScreen) {
        screen = choice
        // The guest is standing at the booth: start counting, so the first hint is already matched.
        beginSensingGroupSize()
        sessionTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.sleep(self.timings.choice) } catch { return }
            self.sessionTask = nil
            self.stopSensingGroupSize()
            self.screen = self.idleScreen
        }
    }

    func choosePhoto(_ style: PhotoStyle, isTest: Bool = false) {
        guard screen == .photoChoice || isTest else { return }
        sessionTask?.cancel()
        sessionTask = nil
        startPhoto(style: style, isTest: isTest)
    }

    func chooseGif(_ style: GifStyle, isTest: Bool = false) {
        guard screen == .gifChoice || isTest else { return }
        sessionTask?.cancel()
        sessionTask = nil
        startGif(style, isTest: isTest)
    }

    private func startGif(_ style: GifStyle, isTest: Bool) {
        guard canStart || screen == .gifChoice || isTest, offersGif || isTest else { return }
        guard camera.connection != .gone else { stopSensingGroupSize(); screen = .breather; return }
        begin(.gif, isTest: isTest || hardwareTestMode)
        gifStyle = style
        logSessionStart()
        sessionTask = Task { [weak self] in await self?.runGifSession() }
    }

    /// Starts watching for "no camera at all" while idle (Attract ⇄ Breather). Call once when the
    /// guest UI appears.
    func start() {
        guard monitorTask == nil, !isPinned else { return }
        updateIdleScreen()
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                do { try await self.clock.sleep(for: self.timings.idlePollInterval) } catch { return }
                self.updateIdleScreen()
            }
        }
    }

    /// Stops the idle monitor and any Session.
    func stop() {
        monitorTask?.cancel()
        monitorTask = nil
        cancelSession()
    }

    /// A guest tapped Photo (or Tap to start). Ignored unless idle on Attract.
    /// - Parameter firstCountdown: seconds before the first Shot instead of the Event's (a Remote's Take a photo).
    func startPhoto(style: PhotoStyle = .collage, isTest: Bool = false, firstCountdown: Int? = nil) {
        guard (canStart || screen == .photoChoice), offersPhoto || isTest else { return }
        guard camera.connection != .gone else {
            stopSensingGroupSize()
            screen = .breather
            return
        }
        firstCountdownOverride = firstCountdown
        begin(.photo, isTest: isTest || hardwareTestMode)
        planScare()
        photoStyle = style
        resolveCycledLayout(isTest: isTest || hardwareTestMode)
        logSessionStart()
        sessionTask = Task { [weak self] in await self?.runPhotoSession() }
    }

    /// A Collage Session takes the next Layout from the Event's cycle, and the advanced round is saved
    /// with the Event. A Test Session shows the Layout coming next without taking its turn. Cycling
    /// off (under two Layouts), a Single Session, or no cycled Layout left in the library: nil, so the
    /// Event's own Collage Layout is used.
    private func resolveCycledLayout(isTest: Bool) {
        cycledLayout = nil
        let set = event.layoutCycleIDs
        guard photoStyle == .collage, LayoutCycle.isActive(set) else { return }
        let available = Set(set.filter { store.layouts.layout(id: $0) != nil })
        var round = event.layoutCycleRound
        let id = isTest ? round.peek(from: set, where: { available.contains($0) }, using: &layoutCycleGenerator)
                        : round.draw(from: set, where: { available.contains($0) }, using: &layoutCycleGenerator)
        cycledLayout = id.flatMap { store.layouts.layout(id: $0) }
        store.event.layoutCycleRound = round
    }

    /// A guest tapped Leave a message. Ignored unless idle and the Guestbook is offered.
    func startGuestbook(isTest: Bool = false) {
        guard canStart, recorder.isAvailable, offersGuestbook || isTest else { return }
        begin(.guestbook, isTest: isTest || hardwareTestMode)
        logSessionStart()
        sessionTask = Task { [weak self] in await self?.runGuestbookSession() }
    }

    /// The guest tapped Done while recording.
    func finishRecording() {
        guard case .recording = screen else { return }
        doneRequested = true
        interrupt?.cancel()
    }

    /// Playback reached its end early (the Playback screen may call this when the video ends).
    func finishPlayback() {
        guard screen == .playback else { return }
        interrupt?.cancel()
    }

    /// The guest is done looking at a photo or GIF. Sharing keeps the Review in place.
    func finishReview() {
        guard screen == .review || screen == .gifReview || screen == .quickReview, !isGuestHolding else { return }
        reviewDoneRequested = true
        interrupt?.cancel()
    }

    /// A guest tapped Print on Review, at an Event that prints on request: Review ends as if they
    /// tapped Done, and `finalizePhoto` queues the Print.
    func requestPrint() {
        guard canRequestPrint else { return }
        printRequested = true
        reviewDoneRequested = true
        log("Flow: guest asked for a print")
        interrupt?.cancel()
    }

    /// The guest wants another go: Review's Shots are redone and nothing has printed yet.
    func retake() {
        guard canRetake else { return }
        reviewRetakeRequested = true
        interrupt?.cancel()
    }

    /// A guest picked another Layout on Review. The Composite is re-rendered from the same Shots and
    /// replaces the saved one (`applyLayoutSwitch`). It counts as a touch, so Review's wait restarts
    /// at `reviewTouchWait`, up to `reviewHoldCap`. Ignored (and logged) unless this is a Photo
    /// Session's Review, the Event offers `layout` (`layoutChoices`), it isn't the one showing, and no
    /// guest hold, Done, Retake or other switch is pending.
    func switchLayout(to layout: Layout) {
        let choice = layoutChoices.first { $0.id == layout.id }
        let refusal: String?
        if screen != .review || activeSession != .photo || isPinned {
            refusal = "not on a Photo Session's Review"
        } else if !event.guestLayoutSwitch {
            refusal = "the Event doesn't let guests switch"
        } else if choice == nil {
            refusal = "not one of the Layouts on offer"
        } else if isGuestHolding || reviewDoneRequested || reviewRetakeRequested || isSwitchingLayout {
            refusal = "a hold, Done, Retake or switch is pending"
        } else if layout.id == currentLayout.id {
            refusal = "already showing"
        } else if pendingOutput == nil {
            refusal = "no Composite to replace"
        } else {
            refusal = nil
        }
        guard refusal == nil, let choice else {
            log("Flow: layout switch to \(layout.id) ignored: \(refusal ?? "")")
            return
        }
        requestedLayout = choice
        isSwitchingLayout = true
        reviewTouchPending = true
        interrupt?.cancel()
    }

    /// The guest touched Review outside its buttons ("keep looking"): the auto-advance restarts
    /// at `reviewTouchWait`, up to `reviewHoldCap` in total.
    func noteReviewTouch() {
        guard screen == .review || screen == .gifReview || screen == .quickReview, !isGuestHolding, !isPinned else { return }
        reviewTouchPending = true
        interrupt?.cancel()
    }

    /// The Remote's Finish Session: the Session's last step is the guest's Done (or Playback's end), and
    /// the booth then skips Thank you and lands on the Attract Screen. Call before the finishing action;
    /// the flag clears when the Session ends.
    func skipThankYouAfterFinish() { skipsThankYou = true }

    /// Thank you for `timings.thankYou`, unless the Remote finished the Session.
    private func thankYou() async throws {
        guard !skipsThankYou else { return }
        try show(.thankYou)
        try await interruptibleSleep(timings.thankYou)
    }

    /// A guest tapped Thank you: straight back to the start screen.
    func skipThankYou() {
        guard screen == .thankYou else { return }
        interrupt?.cancel()
    }

    /// The guest tapped Start over (Countdown, Shot moment, Hang on...): back to the start
    /// screen, and the Session is dropped with no Print and nothing saved.
    func cancelByGuest() {
        guard canCancelByGuest else { return }
        dropUnacceptedNonstopComposite()
        cancelSession(by: "guest")
    }

    /// A guest opened the share UI on Review: pause its auto-advance until `endGuestHold()`.
    func beginGuestHold() {
        // Not while a switch renders: the share sheet would hold a Composite about to be replaced.
        guard screen == .review || screen == .gifReview, !isGuestHolding, !isSwitchingLayout else { return }
        isGuestHolding = true
        guestTouched = true
        interrupt?.cancel()
    }

    /// The guest closed the share UI: Review carries on for a fresh `reviewAfterShare`.
    func endGuestHold() {
        guard isGuestHolding else { return }
        isGuestHolding = false
        interrupt?.cancel()
    }

    /// Review's upload for its QR code succeeded (`ReviewQRCodeView`): the Composite `compositeID` keeps
    /// its share page, so the Remote's Gallery can show it. Ignored once Review shows another Composite.
    func noteShareURL(_ url: URL, for compositeID: UUID) {
        guard let composite = currentComposite, composite.id == compositeID else { return }
        do {
            guard let updated = try store.recordShareURL(url, for: composite) else { return }
            currentComposite = updated
        } catch {
            log("QR: couldn't keep the share link with the Composite")
        }
    }

    /// The guest touched the share UI: restarts the `guestHoldLimit` countdown.
    func noteGuestTouch() {
        guard isGuestHolding else { return }
        guestTouched = true
        interrupt?.cancel()
    }

    /// Abandons any Session and returns to Attract (Operator Mode entry/exit).
    func cancelSession() { cancelSession(by: "operator") }

    /// The Operator's Remote finished a Session before Review: the same as Start over, from any
    /// screen up to Review (`RemoteHost`).
    func cancelByRemote() {
        // Making your print may already have saved the Composite, but Review has not accepted it.
        if screen == .makingPrint, let composite = currentComposite {
            store.deleteComposite(composite)
            currentComposite = nil
            compositeImage = nil
        }
        dropUnacceptedNonstopComposite()
        cancelSession(by: "remote")
    }

    private func cancelSession(by who: String) {
        if activeSession != nil, !isTestSession {
            appendLog(.init(at: Date(), kind: .abandon, session: activePreset?.rawValue, screen: screen.name, detail: who))
        }
        // A guest on Review who is walked away from still gets their Print.
        if screen == .review { finalizePhoto() }
        pendingOutput = nil
        requestedLayout = nil
        isSwitchingLayout = false
        endHangOnTimer()
        sessionGeneration += 1
        stopSensingGroupSize()
        sessionTask?.cancel()
        sessionTask = nil
        activeShotTask?.cancel()
        activeShotTask = nil
        if activeSession == .photo || activeSession == .gif { camera.cancelPreparedShot() }
        stopGuestbookFocus()
        interrupt?.cancel()
        if recorder.isRecording {
            let recorder = self.recorder
            Task { _ = try? await recorder.stop() }
        }
        activeSession = nil
        isTestSession = false
        currentShot = 0
        endChain()
        // A Protected Event's plaintext copies for this Session go with it.
        store.clearSessionScratch()
        if !isPinned { screen = idleScreen }
    }

    /// Pins the UI to one screen with sample data (`-screen`). No timers run afterwards.
    func pin(_ screen: GuestScreen, shotThumbnails: [UIImage] = [], compositeImage: UIImage? = nil,
             guestbookMessage: GuestbookMessage? = nil, gifData: Data? = nil) {
        stop()
        isPinned = true
        self.screen = screen
        self.shotThumbnails = shotThumbnails
        self.lastShotImage = shotThumbnails.last
        self.compositeImage = compositeImage
        self.currentGuestbookMessage = guestbookMessage
        self.gifData = gifData
        switch screen {
        case .countdown(let shot, _):
            currentShot = shot
            countdownTotal = shot == 1 && !isLaterNonstopPhoto ? event.firstShotCountdown : event.betweenShotsCountdown
            activeSession = .photo
            currentPoseHint = event.poseHints ? previewPoseHint(kind: .pose) : nil
        case .shotMoment(let shot):
            currentShot = shot
            activeSession = .photo
        case .makingPrint, .review:
            currentShot = shotCount
            activeSession = .photo
        case .quickReview:
            photoStyle = .single
            currentShot = 1
            activeSession = .photo
        case .gifCountdown, .gifCapture, .gifReview:
            activeSession = .gif
            currentPoseHint = event.poseHints ? previewPoseHint(kind: .dance) : nil
        case .photoChoice, .gifChoice:
            break
        case .getReady, .recording, .playback:
            activeSession = .guestbook
        default:
            break
        }
    }

    // MARK: - Session lifecycle

    private var canStart: Bool {
        !isPinned && sessionTask == nil && (screen == .attract || screen == .breather || isChaining)
    }

    private var idleScreen: GuestScreen { camera.connection == .gone ? .breather : .attract }

    private func updateIdleScreen() {
        guard sessionTask == nil, !isPinned else { return }
        if screen == .attract, camera.connection == .gone {
            screen = .breather
        } else if screen == .breather, camera.connection != .gone {
            screen = .attract
        }
    }

    private func begin(_ kind: SessionKind, isTest: Bool) {
        skipsThankYou = false
        sessionGeneration += 1
        activeSession = kind
        isTestSession = isTest
        currentShot = 0
        countdownTotal = 0
        currentPoseHint = nil
        poseHintShot = 0
        poseHintHeld = false
        // A chain's hints carry on, so they don't repeat across its Sessions.
        if !isChaining { poseHintPicker.reset() }
        shots = []
        dropPendingFocuses()
        kitTimings = KitTimings()
        sessionStarted = stopwatch(clock)
        shotStarted = nil
        lastFlash = nil
        shotThumbnails = []
        lastShotImage = nil
        arrivedShot = nil
        currentComposite = nil
        compositeImage = nil
        currentPrint = nil
        currentGuestbookMessage = nil
        currentGif = nil
        gifData = nil
        gifFrameImage = nil
        doneRequested = false
        retakesUsed = 0
        reviewTouches = 0
        reviewRetakeRequested = false
        reviewTouchPending = false
        printRequested = false
        requestedLayout = nil
        isSwitchingLayout = false
        chosenLayout = nil
        pendingOutput = nil
    }

    private func finish() {
        endSessionState()
        stopSensingGroupSize()
        endChain()
        screen = idleScreen
    }

    /// What every Session that ends well clears: `finish()`, and `continueChain()` between a chain's items.
    private func endSessionState() {
        skipsThankYou = false
        if activeSession != nil, !isTestSession {
            appendLog(.init(at: Date(), kind: .sessionFinish, session: activePreset?.rawValue, screen: nil, detail: nil))
        }
        endHangOnTimer()
        sessionTask = nil
        activeSession = nil
        isTestSession = false
        currentShot = 0
        store.clearSessionScratch()
    }

    /// Sets the screen unless the Session was cancelled (so a cancelled Session never repaints).
    /// Diagnostics: guest-screen changes and waits, written to the camera log on hardware.
    @ObservationIgnored var log: (String) -> Void = { _ in }

    private func show(_ next: GuestScreen) throws {
        try Task.checkCancellation()
        if next.name != screen.name {
            log("Flow: \(next.name)")
            if let started = sessionStarted { kitTimings.screens.append("\(next.name)@\(KitReadout.seconds(started()))") }
        }
        if next == .hangOn { beginHangOnTimer() } else { endHangOnTimer() }
        if next == .review, let flash = lastFlash {
            kitTimings.reviewAfterFlash = flash()
            lastFlash = nil
        }
        screen = next
    }

    private func sleep(_ duration: Duration) async throws {
        try await clock.sleep(for: duration)
    }

    // MARK: Hang on and the event log

    private func beginHangOnTimer() {
        guard hangOnTimer == nil else { return }
        hangOnTimer = Task { [weak self] in
            guard let self else { return }
            do { try await self.clock.sleep(for: self.timings.hangOnStartOverDelay) } catch { return }
            if self.screen == .hangOn { self.hangOnStartOverAvailable = true }
        }
    }

    private func endHangOnTimer() {
        hangOnTimer?.cancel()
        hangOnTimer = nil
        hangOnStartOverAvailable = false
    }

    private func appendLog(_ entry: EventLogEntry) {
        store.eventLog.append(entry)
    }

    private func logSessionStart() {
        guard !isTestSession else { return }
        appendLog(.init(at: Date(), kind: .sessionStart, session: activePreset?.rawValue, screen: nil, detail: nil))
    }

    private func logPrintFinished(_ job: Print) {
        guard !job.composite.isTest else { return }
        appendLog(.init(at: Date(), kind: .printFinished, session: nil, screen: nil, detail: job.composite.id.uuidString))
    }

    /// Sleeps until `duration` passes or `finishRecording()` / `finishPlayback()` interrupts.
    private func interruptibleSleep(_ duration: Duration) async throws {
        let clock = self.clock
        let sleeper = Task { try await clock.sleep(for: duration) }
        interrupt = sleeper
        defer { interrupt = nil }
        _ = await withTaskCancellationHandler { await sleeper.result } onCancel: { sleeper.cancel() }
        try Task.checkCancellation()
    }

    /// Runs CPU-heavy work off the main actor in the app, inline in tests.
    private func work<T>(_ body: @escaping @Sendable () -> T) async -> T {
        guard renderInBackground else { return body() }
        return await Task.detached(priority: .userInitiated) { UncheckedBox(body()) }.value.value
    }

    // MARK: - Photo Session

    private func runPhotoSession() async {
        if chain?.preset == .nonstop { return await runNonstopSingle() }
        let event = store.event
        do {
            while true {
                guard try await captureShots(event: event) else { break }
                try await makePrint(event: event)
                reviewDoneRequested = false
                try show(.review)
                if try await waitOutReview() == .retake {
                    discardAttempt()
                    continue
                }
                finalizePhoto()
                break
            }
            try await thankYou()
            finish()
        } catch {
            // Cancelled: cancelSession() already reset the state.
        }
    }

    private enum ReviewEnd { case done, retake }

    /// Review's wait. A guest hold pauses it; afterwards it resumes with `reviewAfterShare`. A hold
    /// with no touches for `guestHoldLimit` is dropped (`isGuestHolding` goes false, closing the share UI).
    /// A touch restarts the wait at `reviewTouchWait` until Review has been up `reviewHoldCap`.
    /// A Layout switch is a touch; it is applied before Done or Retake is looked at, so a guest who
    /// taps Done while it renders gets the new Composite.
    @discardableResult
    private func waitOutReview() async throws -> ReviewEnd {
        defer { isGuestHolding = false }
        reviewRetakeRequested = false
        reviewTouchPending = false
        requestedLayout = nil
        isSwitchingLayout = false
        var wait = reviewDuration
        var used = Duration.zero
        let holdCap = timings.reviewOverride != nil
            ? timings.reviewHoldCap
            : max(timings.reviewHoldCap, reviewDuration + .seconds(30))
        while true {
            if reviewRetakeRequested { return .retake }
            if reviewDoneRequested { return .done }
            reviewWait = wait
            let segment = stopwatch(clock)
            log("Flow: review waits \(wait)")
            try await interruptibleSleep(wait)
            if let layout = requestedLayout {
                requestedLayout = nil
                defer { isSwitchingLayout = false }
                try await applyLayoutSwitch(to: layout)
            }
            let elapsed = segment()
            used += elapsed
            log("Flow: review wait ended (done=\(reviewDoneRequested), holding=\(isGuestHolding))")
            if reviewRetakeRequested { return .retake }
            if reviewDoneRequested { return .done }
            if isGuestHolding {
                reviewTouchPending = false
                while isGuestHolding {
                    guestTouched = false
                    try await interruptibleSleep(timings.guestHoldLimit)
                    if isGuestHolding, !guestTouched { isGuestHolding = false }
                }
                wait = timings.reviewAfterShare
                continue
            }
            guard reviewTouchPending else { return .done }
            reviewTouchPending = false
            let left = holdCap - used
            guard left > .zero else { return .done }
            let remaining = max(.zero, wait - elapsed)
            wait = min(max(timings.reviewTouchWait, remaining), left)
            reviewTouches += 1
            continue
        }
    }

    /// Sets Review's attempt aside so a retake starts clean. Nothing was printed or sent to Photos yet;
    /// email requests for the old version go. Its Composite is kept as a Retaken Composite
    /// (`keepRetaken`). The Review Layout switch replaces its Composite in `applyLayoutSwitch` instead.
    private func discardAttempt() {
        if let composite = currentComposite {
            keepRetaken(composite, jpeg: pendingOutput?.jpeg)
            store.removeShareRecords(forFileName: composite.fileURL.lastPathComponent, event: store.event.id)
        }
        pendingOutput = nil
        currentComposite = nil
        compositeImage = nil
        currentPrint = nil
        printRequested = false
        shots = []
        dropPendingFocuses()
        shotThumbnails = []
        lastShotImage = nil
        arrivedShot = nil
        currentShot = 0
        poseHintShot = 0
        poseHintHeld = false
        retakesUsed += 1
        if !isTestSession {
            appendLog(.init(at: Date(), kind: .retake, session: activePreset?.rawValue, screen: nil, detail: nil))
        }
    }

    /// The Composite a Retake rejected stays in the Event, flagged, for the Operator's Gallery.
    /// A Test Session's, a Recovery copy, or one whose flag can't be written
    /// is deleted as before, so it never shows up unflagged. A Protected Event's plaintext copy for
    /// Review goes now. Nothing of the attempt reaches Photos, so its Photos-index link goes either way.
    private func keepRetaken(_ composite: Composite, jpeg: Data?) {
        var kept: Composite?
        if !isTestSession, let jpeg {
            do { kept = try store.markRetaken(composite, jpeg: jpeg) } catch {
                store.reportSaveFailure(error, operation: "the retaken Composite's flag; it was deleted instead", event: store.event)
            }
        }
        if kept == nil { store.deleteComposite(composite) }
        if StoragePath.isWithin(composite.fileURL, store.sessionScratchURL) {
            try? FileManager.default.removeItem(at: composite.fileURL)
        }
        forgetPhotosIndexLink(of: composite.id)
    }

    /// Drops a Composite's `compositeShots` link after any linking still running (`updatePhotosIndex`).
    private func forgetPhotosIndexLink(of compositeID: UUID) {
        guard !store.event.isProtected else { return }
        let before = photosIndexWork, index = photosIndex
        photosIndexWork = Task.detached {
            await before?.value
            index.forget(keys: [], compositeID: compositeID)
        }
    }

    /// Re-renders Review's Composite in `layout` from the same Shots and swaps it for the saved one,
    /// as a Retake would but keeping the Shots. The new one is saved before the old one is deleted, so
    /// a failed render or save leaves the previous Composite showing and saved (a failed save is
    /// rescued to Recovery, as in `makePrint`).
    private func applyLayoutSwitch(to layout: Layout) async throws {
        guard let output = pendingOutput else { return }
        let event = output.event
        log("Flow: switching layout to \(layout.id)")
        let rendered = await renderComposite(layout: layout, event: event)
        try Task.checkCancellation()
        guard !rendered.jpeg.isEmpty else {
            log("Flow: layout switch to \(layout.id) failed to render; keeping \(currentLayout.id)")
            return
        }
        let composite: Composite
        do {
            composite = try store.saveComposite(jpegData: rendered.jpeg, layout: layout, isTest: isTestSession)
        } catch {
            do {
                let recovered = try store.recoverComposite(jpegData: rendered.jpeg, layout: layout, isTest: isTestSession,
                                                           event: event, reason: error.localizedDescription)
                store.reportSaveFailure(error, operation: "the switched Composite; recovery copy at \(recovered.fileURL.path)", event: event)
            } catch {
                store.reportSaveFailure(error, operation: "the switched Composite's temporary copy", event: event)
            }
            return
        }
        let previous = currentComposite
        if let previous {
            store.deleteComposite(previous)
            store.removeShareRecords(forFileName: previous.fileURL.lastPathComponent, event: event.id)
            // A Protected Event's plaintext copy for Review goes now, not only when the Session ends.
            if StoragePath.isWithin(previous.fileURL, store.sessionScratchURL) {
                try? FileManager.default.removeItem(at: previous.fileURL)
            }
        }
        updatePhotosIndex(linking: composite, unlinking: previous?.id, event: event)
        chosenLayout = layout
        compositeImage = rendered.image
        currentComposite = composite
        pendingOutput = (composite, rendered.jpeg, output.shots, event)
        if !isTestSession {
            appendLog(.init(at: Date(), kind: .layoutSwitch, session: activePreset?.rawValue, screen: nil, detail: layout.id))
        }
    }

    /// Remembers which camera originals made `composite`, for "Delete everywhere", and forgets the
    /// Composite it replaced. A Protected Event never touches Photos, so it leaves no trace here either.
    private func updatePhotosIndex(linking composite: Composite, unlinking previousID: UUID?, event: Event) {
        guard !event.isProtected else { return }
        let before = photosIndexWork, index = photosIndex
        let shotDatas = shots.map(\.imageData), compositeID = composite.id
        photosIndexWork = Task.detached {
            await before?.value
            if let previousID { index.forget(keys: [], compositeID: previousID) }
            index.link(compositeID: compositeID, shotDigests: shotDatas.map(PhotoLibraryIndex.digest))
        }
    }

    /// What this Session's Composite in `layout` is drawn from. A Single never carries the Overlay; a
    /// Collage carries it when `layout` is the same way up as the Event's Collage Layout, which the
    /// Overlay is sized for. Review's Layout row renders its thumbnails from it too.
    func compositeRecipe(for layout: Layout, event: Event) -> CompositeRecipe {
        let fits = CompositeRecipe.overlayFits(layout, eventCollageLayout: store.collageLayout)
        let overlay = photoStyle == .single || !fits ? nil : store.overlayImage()
        return CompositeRecipe(layout: layout, overlay: overlay, event: event, store: store)
    }

    /// This Session's Shots in `layout` with what the Event puts on it, rendered off the main actor.
    /// Each Shot is cropped to keep its focus, settled before the first render.
    private func renderComposite(layout: Layout, event: Event) async -> (image: UIImage, jpeg: Data) {
        await settleFocuses()
        let recipe = compositeRecipe(for: layout, event: event)
        let datas = shots.map(\.imageData), focuses = shots.map(\.focus)
        if let renderOverride { return await renderOverride(recipe, datas) }
        let renderer = self.renderer
        return await work { () -> UncheckedBox<(image: UIImage, jpeg: Data)> in
            // A Shot that won't decode is left out with its focus, so the rest keep theirs.
            let decoded = zip(datas, focuses).compactMap { data, focus in UIImage(data: data).map { ($0, focus) } }
            return UncheckedBox(recipe.renderJPEG(shots: decoded.map(\.0), focuses: decoded.map(\.1), renderer: renderer))
        }.value
    }

    /// Starts working out an arrived Shot's focus from its thumbnail, in the background, so the next
    /// countdown isn't held up.
    private func beginFocus(of shot: Shot, thumbnail: UIImage) {
        let compute = shotFocus, image = UncheckedBox(thumbnail)
        pendingFocuses[shot.id] = Task.detached(priority: .utility) { await compute(image.value) }
    }

    private func dropPendingFocuses() {
        for task in pendingFocuses.values { task.cancel() }
        pendingFocuses = [:]
    }

    /// Keeps each Shot's focus in `shots` once, before this Session's first render, so its Composite,
    /// Review's Layout switch and its Original Shots all crop alike. Waits up to `focusWait` in all;
    /// a focus that arrives later is dropped and its Shot stays centre-cropped.
    private func settleFocuses() async {
        guard !pendingFocuses.isEmpty else { return }
        let pending = pendingFocuses
        pendingFocuses = [:]
        let race = FocusRace(), clock = self.clock
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            race.continuation = continuation
            race.waiter = Task { @MainActor in
                for (id, task) in pending {
                    if let focus = await task.value { race.found[id] = focus }
                }
                race.finish()
            }
            race.timer = Task { @MainActor in
                do { try await clock.sleep(for: Self.focusWait) } catch { return }
                race.finish()
            }
        }
        race.timer?.cancel()
        for task in pending.values { task.cancel() }
        let found = race.found
        for index in shots.indices where pending[shots[index].id] != nil {
            shots[index].focus = found[shots[index].id]
        }
        log("Flow: \(found.count) of \(pending.count) Shot focuses kept; the rest are centre-cropped")
    }

    /// Review ended (Done, auto-advance or walk-off): now the Print is queued and the final
    /// version goes to Photos. At an Event that prints on request, only a guest's Print queues one.
    private func finalizePhoto() {
        guard let output = pendingOutput else { return }
        pendingOutput = nil
        let event = output.event
        // The printer decides for good here: not ready (and the queue not paused) queues no Print.
        if let composite = output.composite, event.printingEnabled && !hardwareTestMode, activePreset?.neverPrints != true,
           !event.printsOnRequest || printRequested,
           isTestSession || printDecision(printingEnabled: true) == .print {
            currentPrint = printQueue.enqueue(store.printable(composite, event: event), copies: event.copiesPerSession)
            if !isTestSession {
                appendLog(.init(at: Date(), kind: .printEnqueued, session: activePreset?.rawValue, screen: nil,
                                detail: composite.id.uuidString))
            }
        }
        if event.saveToPhotos, !isTestSession {
            let save = savePhoto, jpeg = output.jpeg
            saveToPhotos(event: event, operation: "the Composite in Photos") { try await save(jpeg) }
        }
        // Only an accepted Session keeps its Shots: a retake or a cancel never gets here.
        if let composite = output.composite, event.keepOriginals, !isTestSession {
            let store = self.store, shots = output.shots
            // With Save to Photos on, each goes to Photos too, at the kept size, linked to its Composite
            // so Delete everywhere removes it. A Protected Event never touches Photos.
            let toPhotos = event.saveToPhotos && !event.isProtected
            let save = saveOriginal, index = photosIndex
            originalsSave = Task {
                let saved = await store.saveOriginals(shots, for: composite, in: event)
                guard toPhotos else { return }
                for original in saved {
                    do {
                        let url = original.fileURL
                        let data = try await Task.detached(priority: .utility) { try Data(contentsOf: url) }.value
                        // Linked before saving, so a copy in Photos is never one the index can't find.
                        index.link(compositeID: composite.id, shotDigests: [PhotoLibraryIndex.digest(data)])
                        try await save(data)
                    } catch {
                        store.reportSaveFailure(error, operation: "Original Shot \(original.position) in Photos", event: event)
                    }
                }
            }
        }
    }

    /// Backup completion outlives the guest Session. Capture the Event here so a failure after
    /// an Event switch still identifies the Session's Event and remains visible to the Operator.
    private func saveToPhotos(event: Event, operation: String, save: @escaping @Sendable () async throws -> Void) {
        let store = self.store
        Task.detached {
            do { try await save() }
            catch { await store.reportSaveFailure(error, operation: operation, event: event) }
        }
    }

    /// Takes the Session's Shots. Returns false if the camera didn't come back in time.
    private func captureShots(event: Event) async throws -> Bool {
        let generation = sessionGeneration
        defer {
            if sessionGeneration == generation {
                activeShotTask?.cancel()
                activeShotTask = nil
            }
        }
        var nextShot = 1
        var recoveries = 0
        let camera = self.camera
        while true {
            if nextShot <= shotCount {
                let seconds = nextShot == 1 && !isLaterNonstopPhoto ? (firstCountdownOverride ?? event.firstShotCountdown)
                    : event.betweenShotsCountdown
                if try await countdownAndFire(shot: nextShot, seconds: seconds) {
                    try show(.shotMoment(shot: nextShot))
                    try await sleep(timings.shotMoment)
                    parkGroupSize(false)
                    nextShot += 1
                    continue
                }
            } else if let pending = activeShotTask {
                activeShotTask = nil
                if !skipsMakingPrint { try show(.makingPrint) }
                if try await collect(pending) { return true }
            } else {
                return true
            }

            // The camera dropped or a Shot failed. Hang on if the camera is gone (a failed Shot
            // with the camera still there is simply retaken), then carry on from the next Shot.
            parkGroupSize(false)
            if camera.connection != .connected { try show(.hangOn) }
            if let pending = activeShotTask {
                activeShotTask = nil
                _ = try await collect(pending)
            }
            recoveries += 1
            log("Flow: recovery \(recoveries) at Shot \(nextShot), camera \(camera.connection.rawValue)")
            if !isTestSession {
                appendLog(.init(at: Date(), kind: .cameraRecovery, session: activePreset?.rawValue, screen: nil,
                                detail: camera.connection == .connected ? "shot failed" : "camera dropped"))
            }
            guard recoveries <= timings.maxCameraRecoveries else { return false }
            if camera.connection != .connected, try await !waitForCamera() { return false }
            nextShot = shots.count + 1
        }
    }

    /// The hint a pinned `-screen` preview shows: `-poseHint <id>` if it names one of `kind`, else the first anyone one.
    private func previewPoseHint(kind: PoseHint.Kind) -> PoseHint? {
        PoseHintCatalog.all.first { $0.id == KioskLaunch.previewPoseHintID && $0.kind == kind }
            ?? PoseHintCatalog.hint(kind: kind, index: 0)
    }

    /// Picks the hint for this Shot's countdown. A countdown that is retried (the camera dropped)
    /// keeps the hint it had. `holdForSize` (a long first countdown, nothing known yet) leaves the
    /// hint out until `settlePoseHint` runs a second in, so the readings can come in first.
    private func choosePoseHint(shot: Int, kind: PoseHint.Kind, holdForSize: Bool = false) {
        guard event.poseHints else { currentPoseHint = nil; return }
        if shot == poseHintShot, currentPoseHint?.kind == kind || poseHintHeld { return }
        poseHintShot = shot
        poseHintHeld = false
        poseHintPicker.startCountdown()
        beginSensingGroupSize()
        if holdForSize, groupSizeSource?.bucket == nil {
            currentPoseHint = nil
            poseHintHeld = true
            return
        }
        pickPoseHint(kind: kind)
    }

    /// Ends a hold: picks with whatever the source knows now (the anyone hints if still nothing).
    private func settlePoseHint(kind: PoseHint.Kind) {
        guard poseHintHeld else { return }
        poseHintHeld = false
        pickPoseHint(kind: kind)
    }

    private func pickPoseHint(kind: PoseHint.Kind) {
        currentPoseHint = poseHintPicker.next(kind: kind, bucket: groupSizeSource?.bucket)
    }

    /// A group showed up during a countdown showing an anyone or single hint: swap in a group hint
    /// once, while at least two seconds of it would still show. Never the other way.
    private func upgradePoseHint(remaining: Int) {
        guard remaining >= 3, !poseHintHeld, let shown = currentPoseHint else { return }
        if let better = poseHintPicker.upgrade(shown, bucket: groupSizeSource?.bucket) { currentPoseHint = better }
    }

    /// Starts the group-size source, once per Session (or choice screen). Nothing runs with Pose hints off.
    private func beginSensingGroupSize() {
        guard event.poseHints, !isPinned, !isSensingGroupSize, let groupSizeSource else { return }
        isSensingGroupSize = true
        groupSizeSource.startSensing()
    }

    /// The Session is over: the group-size source can stop looking.
    private func stopSensingGroupSize() {
        guard isSensingGroupSize else { return }
        isSensingGroupSize = false
        groupSizeSource?.stopSensing()
    }

    /// Parks the group-size source from `prepareShot()` until the Shot moment ends.
    private func parkGroupSize(_ parked: Bool) {
        guard isSensingGroupSize, let groupSizeSource else { return }
        if parked { groupSizeSource.park() } else { groupSizeSource.unpark() }
    }

    /// The digit timer runs while the previous Shot downloads. If that download misses the
    /// shutter deadline, retry the countdown instead of showing a flash for a late exposure.
    private func countdownAndFire(shot: Int, seconds: Int) async throws -> Bool {
        currentShot = shot
        countdownTotal = seconds
        defer { endScare() }
        let lead = min(max(camera.shutterLead, .zero), .seconds(seconds))
        let fireAt = Duration.seconds(seconds) - lead
        guard camera.connection == .connected else {
            log("Flow: countdown for Shot \(shot) skipped, camera \(camera.connection.rawValue)")
            return false
        }
        log("Flow: countdown Shot \(shot), \(seconds) s, lead \(lead)")
        // A first countdown long enough waits a second for the group size; a short one can't.
        choosePoseHint(shot: shot, kind: .pose, holdForSize: shot == 1 && seconds >= 4 && groupSizeSource != nil)
        if seconds > 0 { try show(.countdown(shot: shot, remaining: seconds)) }
        let elapsed = stopwatch(clock)
        let digits = Task { [self] in
            for remaining in stride(from: seconds - 1, to: 0, by: -1) {
                try await sleep(.seconds(1))
                guard camera.connection == .connected else { return false }
                settlePoseHint(kind: .pose)
                upgradePoseHint(remaining: remaining)
                try show(.countdown(shot: shot, remaining: remaining))
            }
            if seconds > 0 { try await sleep(.seconds(1)) }
            if lead > .zero, activeShotTask == nil {
                // The previous Shot is still downloading: hold on the last digit briefly (it usually
                // lands within a moment and this Shot fires late), then Hang on.
                let waited = stopwatch(clock)
                while activeShotTask == nil, waited() < timings.lateShotGrace {
                    try await sleep(.milliseconds(100))
                }
                if activeShotTask == nil { try show(.hangOn) }
            }
            return camera.connection == .connected
        }
        defer { digits.cancel() }
        return try await withTaskCancellationHandler {
            if let pending = activeShotTask {
                activeShotTask = nil
                guard try await collect(pending) else { return false }
            }
            // Start focusing shortly before firing, so the Shot fires without a focus wait but
            // focus isn't locked on whoever stood there when the countdown began (AF-S locks).
            let untilFocus = fireAt - timings.focusAhead - elapsed()
            if untilFocus > .zero { try await sleep(untilFocus) }
            parkGroupSize(true)
            camera.prepareShot()
            try await scareIfDue(shot: shot, fireAt: fireAt, elapsed: elapsed)
            let timeLeft = fireAt - elapsed()
            // Too late to keep this countdown: count it again once Hang on has shown.
            if timeLeft < .zero - timings.lateShotGrace {
                _ = try await digits.value
                return false
            }
            if timeLeft > .zero { try await sleep(timeLeft) }
            if lead == .zero {
                guard try await digits.value else { return false }
            }
            guard try startShot() else { return false }
            let firedAt = elapsed()
            // In the same main-actor turn as startShot() (no await between), so the wait sees this
            // Shot's full-press (S2) and never the previous Shot's.
            let pressed = await camera.shutterPressed(within: timings.shutterPressTimeout)
            try Task.checkCancellation()
            if let pressed, let flashAt = ShutterTiming.flashAt(firedAt: firedAt, pressed: pressed,
                                                                 releaseDelay: camera.shutterReleaseDelay) {
                // Flash with the exposure. The last digit stays up until then, so a late S2 never
                // flashes early; an early one ends the countdown a moment before "0".
                let untilFlash = flashAt - elapsed()
                if untilFlash > .zero { try await sleep(untilFlash) }
                digits.cancel()
                guard camera.connection == .connected else { return false }
                noteShutterPress(pressed, flashAfterPress: elapsed() - firedAt - pressed, releaseDelay: camera.shutterReleaseDelay)
                log("Flow: Shot \(shot) S2 sent +\(Self.milliseconds(pressed)) ms after takeShot, flash at +\(Self.milliseconds(flashAt - firedAt)) ms")
                noteFlash(after: elapsed() - .seconds(seconds))
                return true
            }
            log("Flow: Shot \(shot) no S2 moment from the camera, flash on the countdown")
            if lead > .zero {
                guard try await digits.value else { return false }
                // Fired late: hold the flash until the exposure, `lead` after firing.
                let late = max(.zero - timeLeft, .zero)
                let untilExposure = Duration.seconds(seconds) + late - elapsed()
                if untilExposure > .zero { try await sleep(untilExposure) }
            }
            noteFlash(after: elapsed() - .seconds(seconds))
            return true
        } onCancel: {
            digits.cancel()
        }
    }

    /// A Shot's S2 moment and its flash after it, for `kitTimings`.
    private func noteShutterPress(_ pressed: Duration, flashAfterPress: Duration, releaseDelay: Duration) {
        kitTimings.shutterPresses.append(pressed)
        kitTimings.flashesAfterPress.append(flashAfterPress)
        kitTimings.releaseDelays.append(releaseDelay)
    }

    /// The Operator's Shutter Test (`ShutterTestShot`) on the kit: its flash replaces `kitTimings`, so
    /// it can be read afterwards. `pressed` is nil when the camera reported no S2.
    func noteShutterTest(pressed: Duration?, flashAfterFire: Duration, releaseDelay: Duration, flashFromZero: Duration) {
        var timings = KitTimings(screens: ["shutterTest@0.00"], flashOffsets: [flashFromZero])
        if let pressed {
            timings.shutterPresses = [pressed]
            timings.flashesAfterPress = [flashAfterFire - pressed]
            timings.releaseDelays = [releaseDelay]
        }
        kitTimings = timings
    }

    /// A Shot's flash, `offset` from "0" (negative when early), for `kitTimings`.
    private func noteFlash(after offset: Duration) {
        kitTimings.flashOffsets.append(offset)
        lastFlash = stopwatch(clock)
    }

    /// Whole milliseconds, for the log.
    private static func milliseconds(_ duration: Duration) -> Int {
        Int((duration / .milliseconds(1)).rounded())
    }

    /// Called only after the previous Shot has been collected.
    private func startShot() throws -> Bool {
        try Task.checkCancellation()
        guard camera.connection == .connected else { return false }
        let camera = self.camera
        shotStarted = stopwatch(clock)
        let number = shots.count + 1
        let generation = sessionGeneration
        activeShotTask = Task { [weak self] in
            let shot = try await camera.takeShot()
            if let self, let started = self.shotStarted { self.kitTimings.shotDownloads.append(started()) }
            // Hand Shot moment the Shot as soon as it lands; collect still takes it at the next countdown.
            if let self, !Task.isCancelled, self.sessionGeneration == generation {
                self.arrivedShot = ArrivedShot(number: number, shot: shot)
            }
            return shot
        }
        return true
    }

    /// Waits for an in-flight Shot; keeps it on success.
    private func collect(_ pending: Task<Shot, Error>) async throws -> Bool {
        let result = await withTaskCancellationHandler { await pending.result } onCancel: { pending.cancel() }
        try Task.checkCancellation()
        guard case .success(let shot) = result else {
            if case .failure(let error) = result { log("Flow: Shot failed: \(error) (camera \(camera.connection.rawValue))") }
            return false
        }
        log("Flow: Shot \(shots.count + 1) arrived, \(shot.imageData.count / 1024) KB")
        let data = shot.imageData
        let thumbnail = await work { UncheckedBox(Shot.thumbnail(of: data, maxPixelSize: 1600)) }.value
        try Task.checkCancellation()
        shots.append(shot)
        if let thumbnail {
            shotThumbnails.append(thumbnail)
            lastShotImage = thumbnail
            beginFocus(of: shot, thumbnail: thumbnail)
        }
        arrivedShot = nil
        return true
    }

    /// Hang on: waits up to `cameraRecoveryWindow` for the camera to be connected again.
    private func waitForCamera() async throws -> Bool {
        try show(.hangOn)
        let elapsed = stopwatch(clock)
        while elapsed() < timings.cameraRecoveryWindow {
            if camera.connection == .connected { return true }
            try await sleep(timings.pollInterval)
        }
        return camera.connection == .connected
    }

    private func makePrint(event: Event) async throws {
        if !skipsMakingPrint { try show(.makingPrint) }
        let elapsed = stopwatch(clock)
        let layout = currentLayout
        let rendered = await renderComposite(layout: layout, event: event)
        try Task.checkCancellation()
        compositeImage = rendered.image
        // Even if both the Event folder and emergency staging fail, keep the JPEG in memory
        // until Review ends so Photos still gets the accepted attempt when enabled.
        pendingOutput = (nil, rendered.jpeg, shots, event)
        do {
            let composite = try store.saveComposite(jpegData: rendered.jpeg, layout: layout, isTest: isTestSession)
            currentComposite = composite
            updatePhotosIndex(linking: composite, unlinking: nil, event: event)
            pendingOutput = (composite, rendered.jpeg, shots, event)
        } catch {
            do {
                let recovered = try store.recoverComposite(jpegData: rendered.jpeg, layout: layout,
                                                           isTest: isTestSession, event: event, reason: error.localizedDescription)
                currentComposite = recovered
                pendingOutput = (store.isDurableMedia(at: recovered.fileURL) ? recovered : nil, rendered.jpeg, shots, event)
                store.reportSaveFailure(error, operation: "the Composite; recovery copy at \(recovered.fileURL.path)", event: event)
            } catch {
                store.reportSaveFailure(error, operation: "the Composite's temporary copy", event: event)
            }
        }
        let left = timings.makingPrintMinimum - elapsed()
        if left > .zero, !skipsMakingPrint { try await sleep(left) }
    }

    // MARK: - Guestbook Session

    /// Stop-motion holds one half-press from countdown "2" to the last pose:
    /// re-pressing between poses left AF-S hunting when the next burst ran. True brings back the
    /// old 400 ms / `refocus()` / 600 ms between poses, for the kit check.
    static let refocusesBetweenGifPoses = false
    /// From one pose's burst to the next pose's: with the burst and pick, poses land about a second apart.
    static let gifPoseGap: Duration = .milliseconds(600)
    /// Mirrors `CameraController`'s 20 s half-press limit: a pose that starts later than this after
    /// the press presses again, as the camera will have let go. Defensive only: a Stop-motion holds
    /// about 8 s, and `refocus()` can't extend the camera's hold.
    static let gifFocusHoldLimit: Duration = .seconds(20)
    /// A Boomerang's "Done!" stays up this long before GIF Review.
    static let gifDoneBanner: Duration = .milliseconds(600)

    /// Plays a GIF Session sound when the Event has Countdown sounds on. Banners show either way.
    private func playGifCue(_ cue: GifCue) {
        guard event.countdownSounds, !isPinned else { return }
        gifCues.play(cue)
    }

    /// Pins a Boomerang's capture banner, for `-screen` previews.
    func pinBoomerang(banner: GifBanner?) {
        guard isPinned else { return }
        gifStyle = .boomerang
        gifBanner = banner
    }

    private func runGifSession() async {
        let event = store.event
        do {
            // Focus from the last two digits through capture (frames come from the preview feed).
            let focusFrom = min(2, timings.gifCountdownSeconds)
            var focusHeld = stopwatch(clock)
            gifBanner = nil
            gifPosesTaken = 0
            choosePoseHint(shot: 1, kind: .dance)
            for remaining in stride(from: timings.gifCountdownSeconds, to: 0, by: -1) {
                try show(.gifCountdown(remaining: remaining))
                playGifCue(.tick)
                if remaining == focusFrom {
                    camera.prepareShot()
                    focusHeld = stopwatch(clock)
                }
                try await sleep(.seconds(1))
            }
            var frames: [CGImage] = []
            if gifStyle == .stopMotion {
                for index in 1...5 {
                    try show(.gifCapture(frame: index, total: 5))
                    if index > 1 {
                        if Self.refocusesBetweenGifPoses {
                            // A focus mode that locks (AF-S) focuses again before each pose.
                            try await sleep(.milliseconds(400))
                            camera.refocus()
                            try await sleep(.milliseconds(600))
                        } else {
                            try await sleep(Self.gifPoseGap)
                        }
                    }
                    if focusHeld() >= Self.gifFocusHoldLimit {
                        camera.prepareShot()
                        focusHeld = stopwatch(clock)
                    }
                    // The flash and shutter mark the pose as its burst finishes, not when its screen appears.
                    let frame = await gifCamera.poseFrame { [self] in
                        gifPosesTaken += 1
                        playGifCue(.shutter)
                    }
                    if let frame {
                        frames.append(frame)
                        gifFrameImage = UIImage(cgImage: frame)
                    }
                }
            } else {
                try show(.gifCapture(frame: 0, total: 0))
                gifBanner = .recording
                playGifCue(.recordingStarted)
                frames = await gifCamera.frames(duration: .seconds(2), fps: 12)
                // Fake sources return immediately; preserve the capture moment on the injected clock.
                if gifCamera is FakeGifCamera { try await sleep(.seconds(2)) }
                if let frame = frames.last { gifFrameImage = UIImage(cgImage: frame) }
                try Task.checkCancellation()
                // Stays up through encoding, until GIF Review replaces the screen.
                gifBanner = .done
                playGifCue(.done)
                try await sleep(Self.gifDoneBanner)
            }
            camera.cancelPreparedShot()
            try Task.checkCancellation()
            log("Flow: GIF \(frames.count) frames, \(frames.first.map { "\($0.width)×\($0.height)" } ?? "none")")
            if let data = GifEncoder.encode(frames, style: gifStyle) {
                gifData = data
                do {
                    currentGif = try store.saveGif(data: data, style: gifStyle, isTest: isTestSession)
                } catch {
                    do {
                        let recovered = try store.recoverGif(data: data, style: gifStyle, isTest: isTestSession, event: event,
                                                             reason: error.localizedDescription)
                        currentGif = recovered
                        store.reportSaveFailure(error, operation: "the GIF; recovery copy at \(recovered.fileURL.path)", event: event)
                    } catch {
                        store.reportSaveFailure(error, operation: "the GIF's temporary copy", event: event)
                    }
                }
                if event.saveToPhotos, !isTestSession {
                    let save = saveGif
                    saveToPhotos(event: event, operation: "the GIF in Photos") { try await save(data) }
                }
                reviewDoneRequested = false
                try show(.gifReview)
                try await waitOutReview()
            }
            try await thankYou()
            finish()
        } catch {
            // A cancelled Session has already returned to the Attract Screen.
        }
    }

    private func runGuestbookSession() async {
        let event = store.event
        // Cancelled or not, the recorder lets go of the camera and the half-press is released.
        defer {
            stopGuestbookFocus()
            recorder.finishSession()
        }
        do {
            var message: GuestbookMessage?
            // A front-camera recorder starts its camera here, so Get ready already shows its preview.
            // If it can't, the guest just sees Thank you (as when recording fails).
            if (try? await recorder.prepare()) != nil {
                holdGuestbookFocus()
                for remaining in stride(from: timings.getReadySeconds, to: 0, by: -1) {
                    try show(.getReady(remaining: remaining))
                    try await sleep(.seconds(1))
                }
                message = try await record()
            }
            // Recording is over: let the autofocus go before saving and playback.
            stopGuestbookFocus()
            recorder.finishSession()
            if let message {
                var stored = message
                stored.isTest = isTestSession
                var imported = false
                do {
                    stored = try store.importGuestbookMessage(stored)
                    imported = true
                } catch {
                    do {
                        stored = try store.recoverGuestbookMessage(stored, event: event, reason: error.localizedDescription)
                        store.reportSaveFailure(error, operation: "the Guestbook Message; recovery copy at \(stored.fileURL.path)", event: event)
                    } catch {
                        store.reportSaveFailure(error, operation: "the Guestbook Message's rescue; recording retained at \(stored.fileURL.path)", event: event)
                    }
                }
                currentGuestbookMessage = stored
                if event.saveToPhotos, !isTestSession {
                    let save = saveVideo, url = stored.fileURL
                    saveToPhotos(event: event, operation: "the Guestbook Message in Photos") { try await save(url) }
                }
                // Playback promises the message is saved. Failed imports keep the recording for
                // recovery and Photos, then thank the guest without making that promise.
                if imported {
                    try show(.playback)
                    try await interruptibleSleep(.seconds(stored.duration) + timings.playbackPadding)
                }
            }
            try await thankYou()
            finish()
        } catch {
            // Cancelled: cancelSession() already reset the state and stopped the recorder.
        }
    }

    /// How often a Guestbook Message re-presses the half-press, under the camera wrapper's 20 s
    /// `focusHoldLimit` (which would release it mid-message). Each cycle is this long, release to release.
    static let guestbookFocusRepress: Duration = .seconds(15)
    /// The pause between releasing and pressing again. `CameraController.beginFocus()` ignores a press
    /// while its release is still queued, so the press has to wait for the camera's run loop (a guess,
    /// not yet checked on the real camera).
    static let guestbookFocusGap: Duration = .milliseconds(500)

    /// Half-presses the Main Camera and keeps it pressed until `stopGuestbookFocus()`, so a Message
    /// stays sharp (in AF-C the camera tracks while held; in AF-S it locks at the press). `refocus()`
    /// does nothing in AF-C, so the periodic re-press is a release and a press.
    private func holdGuestbookFocus() {
        guestbookFocusTask?.cancel()
        camera.prepareShot()
        let camera = self.camera, clock = self.clock
        guestbookFocusTask = Task {
            do {
                while true {
                    try await clock.sleep(for: Self.guestbookFocusRepress - Self.guestbookFocusGap)
                    camera.cancelPreparedShot()
                    try await clock.sleep(for: Self.guestbookFocusGap)
                    camera.prepareShot()
                }
            } catch {
                // Cancelled by stopGuestbookFocus(), which releases the half-press.
            }
        }
    }

    /// Releases the half-press `holdGuestbookFocus()` holds. Does nothing when none is held.
    private func stopGuestbookFocus() {
        guard let task = guestbookFocusTask else { return }
        task.cancel()
        guestbookFocusTask = nil
        camera.cancelPreparedShot()
    }

    /// Records until Done or the limit. Returns nil if recording failed (the guest just sees Thank you).
    private func record() async throws -> GuestbookMessage? {
        // Show the Recording screen first and let a frame pass, so the preview view swap
        // isn't happening while the movie output is starting.
        try show(.recording(elapsed: 0))
        try await sleep(.milliseconds(200))
        do {
            try await recorder.start()
        } catch {
            return nil
        }
        try Task.checkCancellation()
        var elapsed = 0
        while elapsed < timings.recordingLimitSeconds, !doneRequested {
            try show(.recording(elapsed: elapsed))
            try await interruptibleSleep(.seconds(1))
            if !doneRequested { elapsed += 1 }
        }
        return try? await recorder.stop()
    }

    // MARK: - Jump scare

    /// The jump scare's face is up, from `scareLead` before the last Shot fires until its flash.
    /// The Countdown draws it over everything and plays the sting.
    private(set) var scareShowing = false
    /// The Remote armed a scare for this Event's next Photo Session ("Scare the next one"). Memory
    /// only, so a relaunch clears it; it belongs to the Event it was armed for.
    @ObservationIgnored private var scareArmedEventID: UUID?
    private enum ScarePlan { case random, armed }
    /// This Photo Session scares on its last Shot; `.armed` when only the Remote's arm made it.
    @ObservationIgnored private var scarePlan: ScarePlan?
    /// Rolls `Event.jumpScare`'s odds; tests give it a seed.
    @ObservationIgnored var scareGenerator = SeededGenerator(seed: UInt64.random(in: .min ... .max))
    /// Tests: runs the moment the scare starts.
    @ObservationIgnored var onScare: (() -> Void)?

    /// The next Photo Session gets a scare from the Remote's arm. An arm for another Event, or one
    /// whose Event has since turned the scare Off, is dropped on reading.
    var isScareArmed: Bool {
        if scareArmedEventID != nil, scareArmedEventID != event.id || event.jumpScare == .off {
            scareArmedEventID = nil
        }
        return scareArmedEventID != nil
    }

    /// Arms a scare for the next Photo Session. It only sets a flag: nothing a Guest sees changes now,
    /// and a Session already running isn't scared (that was decided when it started). False when the
    /// Event has the scare Off.
    @discardableResult
    func armScare() -> Bool {
        guard event.jumpScare != .off else { return false }
        scareArmedEventID = event.id
        return true
    }

    func disarmScare() { scareArmedEventID = nil }

    /// Decides, as a Photo Session starts, whether its last Shot gets a scare.
    private func planScare() {
        let armed = isScareArmed
        if JumpScare.decide(event.jumpScare, armed: armed, using: &scareGenerator) {
            scarePlan = armed ? .armed : .random
            log("Flow: jump scare planned (\(armed ? "armed" : "random"))")
        } else {
            scarePlan = nil
        }
    }

    /// On the last Shot of a Session that scares, after the half-press: waits until `scareLead`
    /// before firing, then shows the face (`countdownAndFire` clears it with the flash). Skipped when
    /// the Shot is already due (a late download); at most once a Session, so a Retake isn't scared.
    /// The arm is used up only here, so a cancelled Session leaves it for the next.
    private func scareIfDue(shot: Int, fireAt: Duration, elapsed: () -> Duration) async throws {
        guard let plan = scarePlan, shot >= shotCount, fireAt - elapsed() > .zero else { return }
        let untilScare = fireAt - timings.scareLead - elapsed()
        if untilScare > .zero { try await sleep(untilScare) }
        guard camera.connection == .connected else { return }
        scarePlan = nil
        if plan == .armed {
            // Disarmed from the Remote meanwhile.
            guard isScareArmed else { return }
            scareArmedEventID = nil
        }
        scareShowing = true
        log("Flow: jump scare, Shot \(shot), \(Self.milliseconds(fireAt - elapsed())) ms before firing")
        onScare?()
    }

    private func endScare() {
        if scareShowing { scareShowing = false }
    }

    /// `-screen jumpScare`: the last countdown with the face up.
    func pinJumpScare() {
        pin(.countdown(shot: shotCount, remaining: 1))
        scareShowing = true
    }

    // MARK: - Chain

    /// Sessions run one after another without the Attract Screen in between. Each item is its own
    /// Session (its own Composite or GIF, Gallery item, log and journal entries); the chain only skips
    /// Attract, keeps group-size sensing running and keeps the Pose Hints from repeating. It ends the way
    /// a Session does: Thank you and `finish()`, or a cancel (Start over, the Remote, Operator Mode).
    struct SessionChain: Equatable, Sendable {
        /// What the guest started; the log and the Remote name every item's Session by it.
        let preset: SessionPreset
        /// 1-based: which item is running.
        var item: Int
    }

    /// The chain in progress, nil outside one.
    private(set) var chain: SessionChain?
    /// What each item of the chain starts (a Preset with its own flow: Single, Boomerang...).
    @ObservationIgnored private var chainItems: ((SessionChain) -> SessionPreset)?
    /// True while `continueChain()` starts the next item, so it may start off the Attract Screen.
    @ObservationIgnored private var isChaining = false
    /// The guest tapped Again on the quick review.
    @ObservationIgnored private var againRequested = false
    /// Nonstop's quick review is asking "Still going?" (`nonstopCheckInEvery` photos with no touch).
    private(set) var isNonstopCheckIn = false
    /// Nonstop photos since a guest last touched the quick review (or the chain began).
    @ObservationIgnored private var nonstopPhotosUntouched = 0

    /// Starts a chain of `preset`: its first item now (`items` picks each item's Preset), the next one
    /// whenever an item calls `continueChain()`. Nothing starts when the first item can't (no camera).
    private func beginChain(_ preset: SessionPreset, isTest: Bool, items: @escaping (SessionChain) -> SessionPreset) {
        let first = SessionChain(preset: preset, item: 1)
        chain = first
        chainItems = items
        nonstopPhotosUntouched = 0
        launch(items(first), isTest: isTest)
        if activeSession == nil { endChain() }
    }

    /// Ends the item in progress as `finish()` would, without Thank you or the Attract Screen, and starts
    /// the next one straight into its countdown. Synchronous, so nothing (a Remote snapshot, the idle
    /// monitor) ever sees the booth idle between items. If the next can't start (the camera went), the
    /// chain ends there.
    private func continueChain() {
        guard var next = chain, let items = chainItems else { return finish() }
        let isTest = isTestSession
        endSessionState()
        next.item += 1
        chain = next
        isChaining = true
        launch(items(next), isTest: isTest)
        isChaining = false
        // The next item couldn't start (its finish was logged above): the chain ends here.
        if sessionTask == nil { finish() }
    }

    private func endChain() {
        chain = nil
        chainItems = nil
    }

    /// Photo 2 and on of a Nonstop chain count down from the Event's shorter Between Shots time: the
    /// group is already posing.
    /// The first countdown of the Photo Session `startPhoto` started, when not the Event's.
    private var firstCountdownOverride: Int?

    private var isLaterNonstopPhoto: Bool { chain?.preset == .nonstop && (chain?.item ?? 1) > 1 }

    /// Nonstop's quick review: how long the photo shows before the next countdown (`Event.nonstopReviewSeconds`).
    private var quickReviewDuration: Duration { .seconds(max(1, store.event.nonstopReviewSeconds)) }

    /// Nonstop never prints, so it has no Making your print: Shot moment stays up while the Single renders.
    private var skipsMakingPrint: Bool { activePreset?.neverPrints == true }

    /// Start over or the Remote's cancel while a Nonstop Single renders on Shot moment: its Composite
    /// may be saved already but was never shown, so it goes, as on Making your print.
    private func dropUnacceptedNonstopComposite() {
        guard skipsMakingPrint, case .shotMoment = screen, let composite = currentComposite else { return }
        store.deleteComposite(composite)
        currentComposite = nil
        compositeImage = nil
    }

    /// `-screen quickReview`: the quick review of a Nonstop chain's photo `item`.
    func pinQuickReview(compositeImage: UIImage?, item: Int, checkIn: Bool = false) {
        pin(.quickReview, compositeImage: compositeImage)
        chain = SessionChain(preset: .nonstop, item: item)
        isNonstopCheckIn = checkIn
    }

    /// The guest tapped Now (or Keep going at the check-in) on Nonstop's quick review: this Single is done
    /// and the next begins at once.
    func again() {
        guard screen == .quickReview, !isPinned else { return }
        againRequested = true
        interrupt?.cancel()
    }

    /// One Nonstop Single: countdown, Shot, saved like a Single (never printed), then the quick review.
    /// It is accepted as the quick review appears (nothing there can discard it), so Done, Again, idle, the
    /// Remote and Operator Mode all keep it.
    private func runNonstopSingle() async {
        let event = store.event
        do {
            if try await captureShots(event: event) {
                try await makePrint(event: event)
                nonstopPhotosUntouched += 1
                let checkInDue = event.nonstopCheckInEvery > 0 && nonstopPhotosUntouched >= event.nonstopCheckInEvery
                // Review off: no quick review, the next countdown follows the Shot. (A check-in still shows it.)
                if event.nonstopReviewSeconds == 0 && !checkInDue {
                    finalizePhoto()
                    continueChain()
                    return
                }
                try show(.quickReview)
                finalizePhoto()
                if try await waitOutQuickReview(checkInDue: checkInDue) {
                    continueChain()
                    return
                }
            }
            try await thankYou()
            finish()
        } catch {
            // Cancelled: cancelSession() already reset the state and ended the chain.
        }
    }

    /// The quick review's wait: true for the next photo, false for Done. The next photo starts after
    /// `nonstopReviewSeconds` by itself, or at once on Again; a touch restarts the wait, up to `reviewHoldCap`
    /// in all. Every `nonstopCheckInEvery` photos with no touch it asks "Still going?" instead (`checkIn()`).
    private func waitOutQuickReview(checkInDue: Bool) async throws -> Bool {
        againRequested = false
        reviewDoneRequested = false
        reviewTouchPending = false
        if checkInDue { return try await checkIn() }
        var used = Duration.zero
        while true {
            reviewWait = quickReviewDuration
            let segment = stopwatch(clock)
            try await interruptibleSleep(quickReviewDuration)
            used += segment()
            if reviewDoneRequested { return false }
            if againRequested { nonstopPhotosUntouched = 0; return true }
            guard reviewTouchPending, used < timings.reviewHoldCap else { return true }
            nonstopPhotosUntouched = 0
            reviewTouchPending = false
            reviewTouches += 1
        }
    }

    /// "Still going?": a tap, Again or a thumbs-up within `nonstopCheckIn` keeps the chain going; Done or
    /// nothing ends it, so a group that walked away leaves at most `nonstopCheckInEvery` photos of the room.
    /// The thumbs-up is watched for only here (it is also a Pose hint, so a Shot's pose never counts).
    private func checkIn() async throws -> Bool {
        isNonstopCheckIn = true
        reviewWait = timings.nonstopCheckIn
        log("Flow: Nonstop check-in after \(nonstopPhotosUntouched) photos with no touch")
        let watch = thumbsUpSource.map { source in
            Task { [weak self] in
                await source.waitForThumbsUp()
                guard !Task.isCancelled, let self, self.isNonstopCheckIn else { return }
                self.log("Flow: thumbs-up at the check-in")
                self.againRequested = true
                self.interrupt?.cancel()
            }
        }
        defer {
            watch?.cancel()
            isNonstopCheckIn = false
        }
        try await interruptibleSleep(timings.nonstopCheckIn)
        if reviewDoneRequested { return false }
        let keepGoing = againRequested || reviewTouchPending
        log("Flow: check-in \(keepGoing ? "kept going" : "ended the chain")")
        if keepGoing { nonstopPhotosUntouched = 0 }
        return keepGoing
    }
}

/// A downloaded Shot and its number in the Session, before the flow has collected it.
struct ArrivedShot: Sendable {
    let number: Int
    let shot: Shot
}

extension Shot {
    /// A downscaled image of JPEG data (ImageIO thumbnail, honours EXIF orientation).
    static func thumbnail(of data: Data, maxPixelSize: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

/// The first of a Session's focuses all arriving or `SessionFlow.focusWait` passing (`settleFocuses`).
@MainActor
private final class FocusRace {
    var found: [UUID: NormalisedRect] = [:]
    var continuation: CheckedContinuation<Void, Never>?
    var waiter: Task<Void, Never>?
    var timer: Task<Void, Never>?

    func finish() {
        continuation?.resume()
        continuation = nil
    }
}

/// Carries a non-Sendable value across a detached task boundary (UIImage, tuples of it).
struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
