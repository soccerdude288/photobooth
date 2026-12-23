import CoreGraphics
import Foundation
import Photos

/// The booth side of the Operator Remote: turns a Remote's commands into calls on the router,
/// the Session flow and the Print Queue, and describes the booth in a `BoothSnapshot`.
///
/// The booth always wins: a command that could disturb a Guest is refused
/// with a reason, and it never leaves Operator Mode open at the iPad. Only Finish Session ends a
/// guest Session, as Done or Start over would. Commands run synchronously on the main actor, so several
/// Remotes' commands apply one at a time in arrival order. Every command and its result is logged.
/// The transport (`RemoteServer`) is a thin adapter over this.
@MainActor
final class RemoteHost {
    private let router: KioskRouter
    private let flow: SessionFlow
    private let queue: PrintQueue
    private let store: EventStore
    /// The booth's device health (`AppEnvironment.deviceHealth`).
    var health: @MainActor () -> DeviceHealth
    private let appVersion: String
    /// The booth's log (the camera log on the device, which `LogDump` sends).
    var log: (String) -> Void
    /// The name a Remote shows for this booth.
    var boothName: @MainActor () -> String

    /// `eventLog.summary()` reads the whole log, so the count is refreshed only when a Session
    /// starts or ends, or the Event changes.
    /// A chain's item counts too: each is a Session, and `active` doesn't change between them.
    private var cachedSessionCount: (url: URL, active: Bool, chainItem: Int?, count: Int)?
    /// Builds a thumbnail's JPEG, off the main actor at utility priority (tests swap it).
    /// Makes a thumbnail (or a Print's large preview): source, long edge in px, most bytes.
    var thumbnailer: @Sendable (RemoteThumbnails.Source, Int, Int) async -> Data? = {
        await RemoteThumbnails.jpeg(for: $0, longEdge: $1, maxBytes: $2)
    }
    /// Reads one slice of a full-size file, off the main actor at utility priority (tests swap it).
    var sliceReader: @Sendable (_ url: URL, _ offset: Int, _ length: Int) async -> RemoteMediaFiles.Slice = {
        RemoteMediaFiles.slice(of: $0, offset: $1, length: $2)
    }
    /// The Gallery as last listed, so thumbnail and full-size lookups don't reread every item's metadata. Every
    /// listing rereads it, so a deleted item never lingers.
    private var lastGallery: [UUID: GalleryEntry] = [:]
    /// The Photos-index Delete everywhere plans with (`AppEnvironment.photosIndex`).
    private let photosIndex: PhotoLibraryIndex
    /// The Photos library a Remote's deletion looks in. It never deletes from it (`RemotePhotosAccess`); tests swap it.
    var photosLibrary: any PhotosLibraryAccess = LivePhotosLibrary()
    /// Whether the booth may read Photos, without asking: a permission alert would appear in front of Guests.
    var photosAuthorized: @MainActor () -> Bool = { PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized }
    /// Items a Remote is deleting now. Planning awaits, so a second request could otherwise start another.
    private var deleting: Set<UUID> = []
    /// Tests: the deleter's checkpoints (`EverywhereDeleter.afterStep`), to copy the root mid-deletion.
    var afterDeletionStep: (@MainActor (DeletionJournal.Checkpoint) -> Void)?
    /// Get QR code's uploader and setup check (`QRShareServices`; tests swap them).
    var shareUploader: any PhotoUploading = QRShareServices.uploader
    var sharingIsSetUp: @MainActor () -> Bool = { QRShareServices.isSetUp }
    private var shareUpload: CompositeShareUpload {
        CompositeShareUpload(store: store, uploader: shareUploader, isSetUp: sharingIsSetUp)
    }
    /// Composites a Remote is uploading now, so a second tap doesn't upload one twice.
    private var uploading: Set<UUID> = []

    init(router: KioskRouter, flow: SessionFlow, queue: PrintQueue, store: EventStore,
         health: @escaping @MainActor () -> DeviceHealth,
         boothName: @escaping @MainActor () -> String = { SnapSpotBrand.appDisplayName },
         appVersion: String = RemoteHost.bundleVersion,
         photosIndex: PhotoLibraryIndex = .shared,
         clock: any Clock<Duration> = ContinuousClock(),
         log: @escaping (String) -> Void = { _ in }) {
        uptime = Self.uptime(on: clock)
        sleep = { try await clock.sleep(for: $0) }
        self.photosIndex = photosIndex
        self.router = router
        self.flow = flow
        self.queue = queue
        self.store = store
        self.health = health
        self.boothName = boothName
        self.appVersion = appVersion
        self.log = log
    }

    nonisolated static var bundleVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    // MARK: - Commands

    /// Applies one command, or refuses it, and logs the outcome. Delete everywhere plans before it
    /// deletes, so it goes through `perform`.
    /// - Parameter connection: which connection sent it (`RemoteServer`'s id for the peer); a Remote
    ///   unlock belongs to one connection. Nil (tests) is a connection that never unlocked.
    func handle(_ request: RemoteRequest, from remote: String = "Remote", connection: UUID? = nil) -> RemoteReply {
        let result = apply(request.command, from: remote, connection: connection)
        logOutcome(of: request.command, result, from: remote)
        return RemoteReply(requestID: request.id, result: result)
    }

    /// Applies any command, including Delete everywhere, which waits for its plan, and Unlock, which
    /// waits for the key. Every other command is applied at once, as `handle` does.
    func perform(_ request: RemoteRequest, from remote: String = "Remote", connection: UUID? = nil) async -> RemoteReply {
        let result: RemoteResult
        switch request.command {
        case .deleteEverywhere(let id): result = await deleteEverywhere(id, from: remote, connection: connection)
        case .unlockEvent(let password): result = await unlockEvent(password, from: remote, connection: connection)
        case .uploadForQRCode(let id): result = await uploadForQRCode(id, connection: connection)
        default: return handle(request, from: remote, connection: connection)
        }
        logOutcome(of: request.command, result, from: remote)
        return RemoteReply(requestID: request.id, result: result)
    }

    /// Whether a command waits for the booth (`perform`) rather than applying at once (`handle`).
    nonisolated static func waits(_ command: RemoteCommand) -> Bool {
        switch command {
        case .deleteEverywhere, .unlockEvent, .uploadForQRCode: return true
        default: return false
        }
    }

    private func logOutcome(of command: RemoteCommand, _ result: RemoteResult, from remote: String) {
        switch result {
        case .ok: log("Remote \(remote): \(command.logDescription) → ok")
        case .deleted(let left):
            log("Remote \(remote): \(command.logDescription) → deleted, \(left) Photos cop\(left == 1 ? "y" : "ies") left at the booth")
        case .shareLink(let url): log("Remote \(remote): \(command.logDescription) → uploaded, \(url.absoluteString)")
        case .refused(let refusal): log("Remote \(remote): \(command.logDescription) → refused: \(refusal.message)")
        }
    }

    private func apply(_ command: RemoteCommand, from remote: String, connection: UUID?) -> RemoteResult {
        switch command {
        case .startSession(let preset): return startSession(preset)
        case .startTestSession(let kind): return startTestSession(kind)
        case .pauseQueue:
            queue.pause()
            return .ok
        case .resumeQueue:
            queue.resume()
            return .ok
        case .retryPrint(let id):
            guard let item = queue.items.first(where: { $0.id == id }), item.status != .done else { return .refused(.printNotFound) }
            guard queue.canRetry(id) else {
                if item.status == .printing { return .refused(.printPrinting) }
                if case .failed = item.status { return .refused(.printHeld) }
                return .refused(.printNotFailed)
            }
            queue.retry(id)
            return .ok
        case .cancelPrint(let id):
            guard let item = queue.items.first(where: { $0.id == id }), item.status != .done else { return .refused(.printNotFound) }
            guard queue.canCancel(id) else {
                return .refused(item.status == .printing ? .printPrinting : .printHeld)
            }
            queue.cancel(id)
            return .ok
        case .cancelPrints(let ids):
            let unfinished = ids.filter { id in queue.items.contains { $0.id == id && $0.status != .done } }
            guard !unfinished.isEmpty else { return .refused(.printNotFound) }
            // Each one that may be cancelled goes; one printing or held stays, as with Clear waiting Prints.
            guard queue.cancel(unfinished) > 0 else {
                let printing = queue.items.contains { unfinished.contains($0.id) && $0.status == .printing }
                return .refused(printing ? .printPrinting : .printHeld)
            }
            return .ok
        case .clearQueue:
            // A Print already printing finishes; everything else that may be cancelled goes.
            queue.cancelWaiting()
            return .ok
        case .finishSession: return finishSession()
        case .reprint(let id, let copies): return reprint(id, copies: copies, from: remote, connection: connection)
        // Never reached from `RemoteServer`, which sends them to `perform`.
        case .deleteEverywhere: return .refused(.itemChanged)
        case .unlockEvent: return .refused(.unlockInterrupted)
        case .uploadForQRCode: return .refused(.uploadFailed("Try again"))
        case .armScare: return armScare()
        case .disarmScare:
            flow.disarmScare()
            return .ok
        case .updateEventSetup(let change): return updateEventSetup(change)
        case .takePhoto: return takePhoto()
        }
    }

    // MARK: - Live view

    /// A frame of what the camera sees (`RemoteFrameSource`); nil when the booth has no such source.
    var cameraFrames: (@MainActor (CGFloat) async -> (image: CGImage?, reason: String?))?
    /// The guest screen drawn small (tests swap it).
    var screenFrames: @MainActor (CGFloat) -> CGImage? = { RemoteLive.keyWindowImage(maxWidth: $0) }
    /// When each connection's feed last got a frame (`uptime()`), to pace a Remote that asks too often.
    private var lastLiveFrame: [String: Duration] = [:]

    /// Take a photo: a Single Session with a short first countdown, started as a Guest's tap would start it.
    private func takePhoto() -> RemoteResult {
        if let blocker = sessionBlocker { return .refused(blocker) }
        guard flow.offersPhoto else { return .refused(.noPhotoSessions) }
        flow.startPhoto(style: .single, firstCountdown: RemoteLive.takePhotoCountdown)
        return flow.activeSession == .photo && !flow.isTestSession ? .ok : .refused(.didNotStart)
    }

    /// One frame of `feed`. Reading it changes nothing at the booth; the screen isn't sent while the PIN
    /// pad, Operator Mode or the setup guide is open, and the camera isn't sampled during a GIF Session,
    /// whose capture uses the same sampler.
    func liveFrame(_ feed: RemoteLiveFeed, connection: UUID?) async -> RemoteLiveFrame {
        let interval = RemoteLive.interval(for: feed, inSession: flow.activeSession != nil)
        // Each connection is paced on its own; nil (tests) isn't paced.
        if let connection {
            let key = "\(connection.uuidString).\(feed.rawValue)"
            if let last = lastLiveFrame[key] {
                let wait = .milliseconds(interval) - (uptime() - last)
                // A Remote that asks early waits here, so it can't speed the booth up.
                if wait > .milliseconds(interval / 5) { try? await sleep(wait) }
            }
            lastLiveFrame[key] = uptime()
        }
        let next = RemoteLive.interval(for: feed, inSession: flow.activeSession != nil)
        func none(_ reason: String) -> RemoteLiveFrame {
            RemoteLiveFrame(feed: feed, jpeg: nil, unavailable: reason, nextAfterMilliseconds: next)
        }
        switch feed {
        case .camera:
            if flow.activeSession == .gif { return none(RemoteLive.gifCapture) }
            guard let cameraFrames else { return none(RemoteLive.noCamera) }
            let frame = await cameraFrames(RemoteLive.cameraMaxWidth)
            guard let image = frame.image else { return none(frame.reason ?? RemoteLive.noCamera) }
            guard let jpeg = await RemoteLive.jpeg(image) else { return none(RemoteLive.noCamera) }
            return RemoteLiveFrame(feed: feed, jpeg: jpeg, unavailable: nil, nextAfterMilliseconds: next)
        case .screen:
            switch router.mode {
            case .operatorPin: return none(RemoteLive.pinPadOpen)
            case .operatorMode: return none(RemoteLive.operatorModeOpen)
            case .onboarding: return none(RemoteLive.settingUp)
            case .guest: break
            }
            guard let image = screenFrames(RemoteLive.screenMaxWidth), let jpeg = await RemoteLive.jpeg(image) else {
                return none("Couldn't draw the booth's screen")
            }
            // The PIN pad may have opened while it was encoded.
            guard router.mode == .guest else { return none(RemoteLive.pinPadOpen) }
            return RemoteLiveFrame(feed: feed, jpeg: jpeg, unavailable: nil, nextAfterMilliseconds: next)
        }
    }

    /// A connection's feeds end with it.
    private func forgetLiveFrames(_ connection: UUID) {
        lastLiveFrame = lastLiveFrame.filter { !$0.key.hasPrefix(connection.uuidString) }
    }

    // MARK: - Event setup

    /// Saves the settings a Remote changed. Only while the booth is idle on its guest screens: nothing
    /// changes under a Guest mid-Session, and Operator Mode (where the iPad edits the same Event) is closed.
    private func updateEventSetup(_ change: RemoteEventSetupChange) -> RemoteResult {
        if let blocker = setupBlocker { return .refused(blocker) }
        if let refusal = store.refusal(for: change) { return .refused(refusal) }
        let removedOverlay = store.apply(change)
        if removedOverlay { log("Event setup from a Remote removed the Overlay: it doesn't fit the new Collage Layout") }
        return .ok
    }

    /// Why Save in a Remote's Event setup would be refused now; nil when it would be accepted. Like
    /// `sessionBlocker`, but a missing camera doesn't matter: the breather has no Session either.
    var setupBlocker: RemoteRefusal? {
        switch router.mode {
        case .operatorPin: return .pinPadOpen
        case .operatorMode: return .operatorModeOpen
        case .onboarding: return .settingUp
        case .guest: break
        }
        if flow.isPinned || flow.activeSession != nil || (flow.screen != .attract && flow.screen != .breather) {
            return .sessionInProgress
        }
        return nil
    }

    // MARK: - Scare the next one

    /// Arming only sets a flag on the booth, so it's accepted at any time, mid-Session and with
    /// Operator Mode open too: nothing a Guest sees changes now, and the booth runs the scare inside the
    /// next Photo Session's countdown, the one thing a Remote may change there.
    private func armScare() -> RemoteResult {
        if let blocker = scareBlocker { return .refused(blocker) }
        return flow.armScare() ? .ok : .refused(.scareOff)
    }

    private var scareBlocker: RemoteRefusal? {
        store.event.jumpScare == .off ? .scareOff : nil
    }

    private func startSession(_ preset: SessionPreset) -> RemoteResult {
        if let blocker = sessionBlocker { return .refused(blocker) }
        let offered = offeredPresets
        guard offered.contains(preset) else {
            // A Message the Event offers but can't record right now (no Capture Card, say).
            let listed = preset == flow.event.primarySession || flow.event.extraSessions.contains(preset)
            return .refused(preset == .message && listed ? .guestbookUnavailable : .presetNotOffered)
        }
        if preset == .message, !flow.offersGuestbook { return .refused(.guestbookUnavailable) }
        // Exactly what a Guest's tap starts: it counts, saves and prints normally.
        flow.start(preset)
        return flow.activeSession != nil && !flow.isTestSession ? .ok : .refused(.didNotStart)
    }

    /// A Start Session naming a Preset this build doesn't know (`RemoteWire.unknownPresetStart`): it
    /// couldn't be decoded as a command, so it's refused here, with the reply a Remote waits for.
    func refuseUnknownPreset(_ start: (requestID: UUID, preset: String), from remote: String = "Remote") -> RemoteReply {
        log("Remote \(remote): startSession(\(start.preset.prefix(40))) → refused: \(RemoteRefusal.unknownPreset.message)")
        return RemoteReply(requestID: start.requestID, result: .refused(.unknownPreset))
    }

    private func startTestSession(_ kind: SessionKind) -> RemoteResult {
        if let blocker = sessionBlocker { return .refused(blocker) }
        if kind == .guestbook, !flow.recorder.isAvailable { return .refused(.guestbookUnavailable) }
        // Marked as a test and kept out of the Gallery, as at the iPad. The router is in guest
        // mode here, so this never closes Operator Mode under someone at the booth.
        router.startTestSession(kind)
        return flow.activeSession != nil && flow.isTestSession ? .ok : .refused(.didNotStart)
    }

    /// Why a Session (or Test Session) can't start from a Remote right now; nil when it can.
    var sessionBlocker: RemoteRefusal? {
        switch router.mode {
        case .operatorPin: return .pinPadOpen
        case .operatorMode: return .operatorModeOpen
        case .onboarding: return .settingUp
        case .guest: break
        }
        if flow.screen == .breather { return .noCamera }
        if flow.isPinned || flow.activeSession != nil || flow.screen != .attract { return .sessionInProgress }
        if flow.camera.connection == .gone { return .noCamera }
        return nil
    }

    // MARK: - Finish Session

    private enum FinishPlan {
        case finish(RemoteFinish)
        case refuse(RemoteRefusal)
    }

    /// What Finish Session does on the current screen, or why it's refused. The snapshot shows the
    /// same plan, so the phone's confirmation names what will happen.
    private var finishPlan: FinishPlan {
        switch router.mode {
        case .operatorPin: return .refuse(.pinPadOpen)
        case .operatorMode: return .refuse(.operatorModeOpen)
        case .onboarding: return .refuse(.settingUp)
        case .guest: break
        }
        if flow.isPinned { return .refuse(.noSession) }
        if flow.isTestSession { return .refuse(.testSessionRunning) }
        switch flow.screen {
        case .attract, .breather: return .refuse(.noSession)
        case .photoChoice, .gifChoice, .getReady, .countdown, .shotMoment, .gifCountdown, .gifCapture, .hangOn, .makingPrint:
            return .finish(.cancel)
        case .review, .gifReview: return .finish(flow.isGuestHolding ? .closeShareThenDone : .done)
        // Nonstop's quick review: the guest's Done, which ends the chain.
        case .quickReview: return .finish(.done)
        case .recording, .playback: return .finish(.keepMessage)
        case .thankYou: return .finish(.skipThankYou)
        }
    }

    private func finishSession() -> RemoteResult {
        switch finishPlan {
        case .refuse(let refusal): return .refused(refusal)
        case .finish(let action):
            // One tap lands on Attract: Done, close-share and keep-message skip Thank you.
            if action == .done || action == .closeShareThenDone || action == .keepMessage {
                flow.skipThankYouAfterFinish()
            }
            switch action {
            case .done: flow.finishReview()
            case .closeShareThenDone:
                // The share UI closes when the hold ends.
                flow.endGuestHold()
                flow.finishReview()
            case .keepMessage:
                if flow.screen == .playback { flow.finishPlayback() } else { flow.finishRecording() }
            case .cancel: flow.cancelByRemote()
            case .skipThankYou: flow.skipThankYou()
            }
            return .ok
        }
    }

    // MARK: - Reprint and Delete everywhere

    /// Why a reprint or delete can't run now; nil when it can. Unlike `sessionBlocker`, the breather
    /// (no camera) is fine: nothing here needs the camera.
    private var galleryCommandBlocker: RemoteRefusal? {
        switch router.mode {
        case .operatorPin: return .pinPadOpen
        case .operatorMode: return .operatorModeOpen
        case .onboarding: return .settingUp
        case .guest: break
        }
        if flow.isPinned || flow.activeSession != nil || (flow.screen != .attract && flow.screen != .breather) {
            return .sessionInProgress
        }
        return nil
    }

    private var journal: DeletionJournal { DeletionJournal(rootURL: store.rootURL) }

    /// Queues a Composite again, as Reprint in the iPad Gallery does.
    private func reprint(_ id: UUID, copies: Int, from remote: String, connection: UUID?) -> RemoteResult {
        noteGalleryActivity(connection)
        if let blocker = galleryCommandBlocker { return .refused(blocker) }
        if isGalleryLocked(for: connection) { return .refused(.eventLocked) }
        guard let composite = store.composites().first(where: { $0.id == id }) else {
            let other = store.gifs().contains { $0.id == id } || store.guestbookMessages().contains { $0.id == id }
            return .refused(other ? .notReprintable : .itemNotFound)
        }
        guard (1...4).contains(copies) else { return .refused(.badCopies) }
        guard store.event.printingEnabled else { return .refused(.printingOff) }
        // The Print Queue would only hold it.
        if deleting.contains(id) || journal.blocksDeletion(ofItem: id) { return .refused(.deletionInProgress) }
        queue.enqueue(store.reprintable(composite), copies: copies)
        store.eventLog.append(EventLogEntry(at: Date(), kind: .remoteReprint, session: nil, screen: nil,
                                            detail: "\(remote): \(id.uuidString), \(copies) \(copies == 1 ? "copy" : "copies")"))
        return .ok
    }

    /// Get QR code from the Remote's Gallery: uploads the Composite as the iPad
    /// Gallery's Get QR code does, whatever screen the booth is on (it never touches the Session). A
    /// Composite that already has a link answers with it at once.
    private func uploadForQRCode(_ id: UUID, connection: UUID?) async -> RemoteResult {
        noteGalleryActivity(connection)
        if isGalleryLocked(for: connection) { return .refused(.eventLocked) }
        guard let composite = store.composites().first(where: { $0.id == id }) else {
            let other = store.gifs().contains { $0.id == id } || store.guestbookMessages().contains { $0.id == id }
            return .refused(other ? .notUploadable : .itemNotFound)
        }
        if let url = composite.shareURL { return .shareLink(url) }
        guard !uploading.contains(id) else { return .refused(.uploadFailed("This photo is already uploading. Try again in a moment")) }
        uploading.insert(id)
        defer { uploading.remove(id) }
        do {
            let kept = try await shareUpload.upload(composite)
            guard let url = kept.shareURL else { return .refused(.uploadFailed("The site gave no link. Try again")) }
            return .shareLink(url)
        } catch {
            let failure = (error as? CompositeShareUpload.Failure) ?? .upload(.badResponse)
            switch failure {
            case .notFound: return .refused(.itemNotFound)
            case .notSetUp, .protectedEvent, .upload(.unauthorized):
                return .refused(.uploadUnavailable(failure.operatorMessage))
            default: return .refused(.uploadFailed(failure.operatorMessage))
            }
        }
    }

    /// The Gallery item a Remote names: the iPad Gallery's items, never a Test Session's.
    private func deletableItem(_ id: UUID) -> DeletableItem? {
        if let composite = store.composites().first(where: { $0.id == id }) { return .composite(composite) }
        if let gif = store.gifs().first(where: { $0.id == id }) { return .gif(gif) }
        if let message = store.guestbookMessages().first(where: { $0.id == id }) { return .message(message) }
        return nil
    }

    /// Deletes an item everywhere exactly as the iPad's delete page does (`EverywhereDeleter`):
    /// the booth plans it, so a Composite's Original Shots, Prints and collages go with it, and the local
    /// steps finish at once. The Photos copies the iPad would preselect are left for a tap at the booth
    /// (Photos items left behind): iOS would ask there, in front of Guests. Every check is the booth's own;
    /// the phone's confirm decides nothing.
    private func deleteEverywhere(_ id: UUID, from remote: String, connection: UUID?) async -> RemoteResult {
        noteGalleryActivity(connection)
        if let blocker = galleryCommandBlocker { return .refused(blocker) }
        // A locked Protected Event lists no Composites, so a plan would miss the collages (collages 04).
        if isGalleryLocked(for: connection) { return .refused(.eventLocked) }
        if deleting.contains(id) || journal.blocksDeletion(ofItem: id) { return .refused(.deletionInProgress) }
        guard let item = deletableItem(id) else { return .refused(.itemNotFound) }
        deleting.insert(id)
        defer { deleting.remove(id) }
        let deleter = EverywhereDeleter(store: store, printQueue: queue, index: photosIndex,
                                        photos: RemotePhotosAccess(library: photosLibrary, isAuthorized: photosAuthorized),
                                        originalsSave: { [weak flow] in flow?.originalsSave })
        deleter.afterStep = afterDeletionStep
        let plan = await deleter.plan(for: item)
        // The iPad may have opened Operator Mode, started a Session or locked the Event meanwhile.
        if let blocker = galleryCommandBlocker { return .refused(blocker) }
        if isGalleryLocked(for: connection) { return .refused(.eventLocked) }
        if plan.printingNow { return .refused(.itemPrinting) }
        if plan.photosIndexError != nil { return .refused(.photosIndexNeedsRepair) }
        // What the iPad's page preselects: the recorded copies, never "Same time" guesses.
        let photoIDs = Set(plan.photos.filter { $0.role != .nearby }.map(\.id))
        let outcome: EverywhereDeleter.Outcome
        do {
            outcome = try await deleter.delete(plan, photoIDs: photoIDs)
        } catch let error as EverywhereDeleter.DeletionError {
            switch error {
            case .stalePlan: return .refused(.itemChanged)
            case .photosIndexUnavailable: return .refused(.photosIndexNeedsRepair)
            case .locked: return .refused(.eventLocked)
            case .unfinishedDeletion: return .refused(.deletionInProgress)
            case .unfinishedLocally:
                logDeletion(id, from: remote, note: "partly; a relaunch finishes it")
                return .refused(.deleteUnfinished)
            }
        } catch PrintQueue.SourceDeletionError.printing {
            return .refused(.itemPrinting)
        } catch PrintQueue.SourceDeletionError.deletionInProgress {
            return .refused(.deletionInProgress)
        } catch {
            return .refused(RemoteRefusal(.deleteFailed, "Nothing was removed: \(error.localizedDescription)"))
        }
        switch outcome {
        case .deleted:
            logDeletion(id, from: remote, note: nil)
            return .deleted(photosCopiesLeft: 0)
        case .photosLeftBehind(let count):
            logDeletion(id, from: remote, note: "\(count) Photos cop\(count == 1 ? "y" : "ies") left at the booth")
            return .deleted(photosCopiesLeft: count)
        }
    }

    private func logDeletion(_ id: UUID, from remote: String, note: String?) {
        let detail = ["\(remote): \(id.uuidString)", note].compactMap { $0 }.joined(separator: ", ")
        store.eventLog.append(EventLogEntry(at: Date(), kind: .remoteDelete, session: nil, screen: nil, detail: detail))
    }

    /// The Presets a Guest could start right now, primary first.
    private var offeredPresets: [SessionPreset] {
        (flow.primaryPreset.map { [$0] } ?? []) + flow.extraPresets
    }

    // MARK: - Snapshot

    func snapshot() -> BoothSnapshot {
        let health = health()
        let finish = finishPlan
        let printingEnabled = store.event.printingEnabled
        // A printer that isn't ready reads "Sessions are digital-only" here; the level is unchanged.
        let reasons = PrintDecision.remoteReasons(
            StatusRules.reasons(for: health, printingEnabled: printingEnabled,
                                keepsOriginalShots: store.event.keepOriginals,
                                offersMessage: store.event.sessionKinds.offers(.guestbook)),
            health: health, printingEnabled: printingEnabled)
        let prints = queue.items.filter { $0.status != .done }.map { item in
            BoothSnapshot.PrintRow(
                id: item.id, status: item.status, copies: item.copies,
                position: queue.position(of: item.id),
                estimatedWaitSeconds: queue.estimatedWait(of: item.id).map { Int($0.components.seconds) },
                sessionAt: item.composite.createdAt, label: item.composite.layoutName,
                isTest: item.composite.isTest, sentToPrinter: queue.hasAcceptedJob(item.id),
                canRetry: queue.canRetry(item.id), canCancel: queue.canCancel(item.id),
                compositeID: item.composite.id)
        }
        var now = BoothSnapshot.Now(screen: flow.screen.name, session: flow.activeSession, preset: nil,
                                    isTest: flow.isTestSession, shot: flow.currentShot, chainItem: flow.chain?.item)
        now.setPreset(flow.activePreset)
        var snapshot = BoothSnapshot(
            boothName: boothName(),
            appVersion: appVersion,
            eventName: store.event.name,
            offeredPresets: offeredPresets,
            sessionCount: sessionCount(),
            printingEnabled: printingEnabled,
            health: health,
            level: reasons.first?.level ?? .green,
            reason: reasons.first?.message,
            mode: routerMode,
            now: now,
            queue: BoothSnapshot.Queue(isPaused: queue.isPaused, prints: prints),
            sessionBlocker: sessionBlocker,
            finishAction: { if case .finish(let action) = finish { action } else { nil } }(),
            finishBlocker: { if case .refuse(let refusal) = finish { refusal } else { nil } }(),
            scareArmed: flow.isScareArmed,
            scareBlocker: scareBlocker,
            setupBlocker: setupBlocker)
        // A v6 phone decodes only the Presets it knows; newer ones travel alongside.
        snapshot.offer(offeredPresets)
        snapshot.printsOnRequest = store.event.printsOnRequest ? true : nil
        return snapshot
    }

    private var routerMode: BoothSnapshot.RouterMode {
        switch router.mode {
        case .guest: return .guest
        case .operatorPin: return .pinPad
        case .operatorMode: return .operatorMode
        case .onboarding: return .setup
        }
    }

    private func sessionCount() -> Int {
        let log = store.eventLog
        let active = flow.activeSession != nil
        let chainItem = flow.chain?.item
        if let cached = cachedSessionCount, cached.url == log.url, cached.active == active, cached.chainItem == chainItem {
            return cached.count
        }
        let count = log.summary().sessions
        cachedSessionCount = (log.url, active, chainItem, count)
        return count
    }

    // MARK: - Gallery

    private struct GalleryEntry {
        var item: RemoteMediaItem
        var source: RemoteThumbnails.Source
    }

    /// The most a Remote may ask for in one page.
    static let maxPageSize = 100

    /// Answers a Gallery request. It only reads, so it's answered during a Session too, and
    /// thumbnails and full-size slices are made off the main actor, so snapshots keep going out meanwhile.
    func media(_ request: RemoteMediaRequest, from remote: String = "Remote", connection: UUID? = nil) async -> RemoteMediaReply {
        if case .liveFrame(let feed) = request.query {
            // Several a second: not logged, and not Gallery use.
            return RemoteMediaReply(requestID: request.id, result: .liveFrame(await liveFrame(feed, connection: connection)))
        }
        if case .eventSetup = request.query {
            // Settings, not guest content: no unlock needed, and reading them isn't Gallery use.
            log("Remote \(remote): \(request.query.logDescription)")
            return RemoteMediaReply(requestID: request.id, result: .eventSetup(store.remoteEventSetupForm))
        }
        noteGalleryActivity(connection)
        let result = await answer(request.query, connection: connection)
        switch request.query {
        case .listMedia:
            let outcome: String
            switch result {
            case .page(let page): outcome = "\(page.items.count) of \(page.total)"
            case .locked: outcome = "locked"
            default: outcome = "\(result)"
            }
            log("Remote \(remote): \(request.query.logDescription) → \(outcome)")
        case .fetchMedia(_, let offset, _):
            // A download's first chunk and anything refused; not every chunk.
            switch result {
            case .chunk(let chunk): if offset == 0 { log("Remote \(remote): \(request.query.logDescription) → \(chunk.total) bytes in all") }
            case .refused(let refusal): log("Remote \(remote): \(request.query.logDescription) → refused: \(refusal.message)")
            case .locked: log("Remote \(remote): \(request.query.logDescription) → locked")
            case .notFound: log("Remote \(remote): \(request.query.logDescription) → not found")
            case .page, .thumbnail, .eventSetup, .liveFrame: break
            }
        case .thumbnail, .eventSetup, .liveFrame, .printPreview:
            break
        }
        return RemoteMediaReply(requestID: request.id, result: result)
    }

    private func answer(_ query: RemoteMediaQuery, connection: UUID?) async -> RemoteMediaResult {
        guard !isGalleryLocked(for: connection) else { return .locked }
        switch query {
        case .listMedia(let page, let pageSize):
            let entries = galleryEntries()
            let size = min(max(pageSize, 1), Self.maxPageSize)
            let page = max(page, 0)
            let start = min(page * size, entries.count)
            let items = entries[start..<min(start + size, entries.count)].map(\.item)
            return .page(RemoteMediaPage(page: page, pageSize: size, items: items, total: entries.count))
        case .thumbnail(let id):
            // An item listed since the last listing (or never listed) is looked up afresh. A deleted
            // one's file is gone, so it answers notFound.
            if lastGallery[id] == nil { _ = galleryEntries() }
            guard let source = lastGallery[id]?.source ?? queuedCompositeSource(id) else { return .notFound }
            let thumbnailer = thumbnailer
            let jpeg = await Task.detached(priority: .utility) {
                await thumbnailer(source, RemoteMediaThumbnail.longEdge, RemoteMediaThumbnail.maxBytes)
            }.value
            // The iPad may have locked the Event meanwhile.
            guard !isGalleryLocked(for: connection) else { return .locked }
            return jpeg.map(RemoteMediaResult.thumbnail) ?? .notFound
        case .fetchMedia(let id, let offset, let length):
            if lastGallery[id] == nil { _ = galleryEntries() }
            guard let entry = lastGallery[id] else { return .notFound }
            // Guestbook Messages are tens of MB: v1 leaves them at the iPad.
            guard entry.item.canFetchFullSize else { return .refused(.noFullSize) }
            let reader = sliceReader
            let url = entry.source.url
            let length = min(length, RemoteMediaChunk.maxLength)
            let slice = await Task.detached(priority: .utility) { await reader(url, offset, length) }.value
            // The iPad may have locked the Event meanwhile (which also wipes the unlocked copy).
            guard !isGalleryLocked(for: connection) else { return .locked }
            switch slice {
            case .data(let data, let total):
                return .chunk(RemoteMediaChunk(total: total, offset: offset, data: data,
                                               contentType: RemoteMediaFiles.contentType(for: entry.item.kind)))
            case .outOfRange: return .refused(.outOfRange)
            // Deleted since it was listed.
            case .unreadable: return .notFound
            }
        case .eventSetup:
            return .eventSetup(store.remoteEventSetupForm)
        case .liveFrame(let feed):
            return .liveFrame(await liveFrame(feed, connection: connection))
        case .printPreview(let id):
            guard let source = queuedCompositeSource(id) else { return .notFound }
            let thumbnailer = thumbnailer
            let jpeg = await Task.detached(priority: .userInitiated) {
                await thumbnailer(source, RemotePrintPreview.longEdge, RemotePrintPreview.maxBytes)
            }.value
            guard !isGalleryLocked(for: connection) else { return .locked }
            return jpeg.map(RemoteMediaResult.thumbnail) ?? .notFound
        }
    }

    /// A Protected Event shows a Remote nothing until it's unlocked at the iPad, or this connection
    /// unlocked it itself. Another phone with the same pairing gets nothing from it.
    func isGalleryLocked(for connection: UUID?) -> Bool {
        guard store.event.isProtected else { return false }
        guard store.vaultState == .unlocked else { return true }
        if store.vaultHolders.contains(.booth) { return false }
        guard let connection else { return true }
        return !store.vaultHolders.contains(.remote(connection))
    }

    // MARK: - Unlock from the Remote

    /// A Remote's unlock ends after this long without a Gallery request or command from its connection.
    static let remoteUnlockIdleTimeout: Duration = .seconds(15 * 60)
    /// Wrong passwords from Remotes allowed per Event before the lockout.
    static let remoteUnlockMaxTries = 5
    static let remoteUnlockLockout: Duration = .seconds(10 * 60)

    /// Wrong Remote passwords for one Event, kept in memory across reconnects. Operator Mode's own
    /// unlock doesn't count here or stop because of it.
    private struct Attempts {
        var wrong = 0
        /// `uptime()` when the lockout ends.
        var lockedUntil: Duration?
    }

    private var attempts: [UUID: Attempts] = [:]
    /// Connection → when its Gallery was last used (`uptime()`), while it holds an unlock.
    private var remoteUnlocks: [UUID: Duration] = [:]
    private var expiryTasks: [UUID: Task<Void, Never>] = [:]
    /// One Remote unlock at a time: a phone can't run guesses in parallel.
    private var unlocking = false

    /// Time since this Host started, on its clock.
    private let uptime: @Sendable () -> Duration
    private let sleep: @Sendable (Duration) async throws -> Void

    private static func uptime<C: Clock>(on clock: C) -> @Sendable () -> Duration where C.Duration == Duration {
        let start = clock.now
        return { start.duration(to: clock.now) }
    }

    /// Unlocks the current Protected Event for this connection through Operator Mode's own path
    /// (`EventStore.unlock(password:for:)`). Wrong passwords count per Event; the fifth starts a
    /// 10-minute lockout in which no password is even tried. The password is never logged or kept.
    private func unlockEvent(_ password: RemotePassword, from remote: String, connection: UUID?) async -> RemoteResult {
        guard store.event.isProtected else { return .refused(.notProtected) }
        // Unlocking decrypts every item: never with someone at the iPad or a Guest mid-Session.
        if let blocker = galleryCommandBlocker { return .refused(blocker) }
        guard let connection else { return .refused(.unlockInterrupted) }
        let event = store.event
        if let wait = lockoutLeft(for: event.id) { return .refused(.tooManyTries(minutesLeft: Self.minutes(wait))) }
        if unlocking || store.unlockProgress != nil { return .refused(.unlockBusy) }
        unlocking = true
        defer { unlocking = false }
        do {
            try await store.unlock(password: password.revealed, for: .remote(connection))
        } catch EventVault.VaultError.wrongPassword {
            guard store.event.id == event.id else { return .refused(.unlockInterrupted) }
            var record = attempts[event.id] ?? Attempts()
            record.wrong += 1
            if record.wrong >= Self.remoteUnlockMaxTries {
                record = Attempts(wrong: 0, lockedUntil: uptime() + Self.remoteUnlockLockout)
                attempts[event.id] = record
                logUnlock("\(remote): \(Self.remoteUnlockMaxTries) wrong passwords; Remote unlocking waits 10 minutes")
                return .refused(.tooManyTries(minutesLeft: Self.minutes(Self.remoteUnlockLockout)))
            }
            attempts[event.id] = record
            return .refused(.wrongPassword(triesLeft: Self.remoteUnlockMaxTries - record.wrong))
        } catch {
            return .refused(RemoteRefusal(.unlockInterrupted, "Couldn't unlock: \(error.localizedDescription)"))
        }
        // The iPad may have switched Events or locked meanwhile (the store then gives up quietly).
        guard store.event.id == event.id, store.vaultHolders.contains(.remote(connection)) else {
            return .refused(.unlockInterrupted)
        }
        attempts[event.id] = nil
        remoteUnlocks[connection] = uptime()
        startExpiry(for: connection)
        logUnlock("\(remote): unlocked for its Gallery")
        return .ok
    }

    /// The lockout's time left for an Event; nil when a password may be tried. An ended lockout
    /// starts the count again.
    private func lockoutLeft(for eventID: UUID) -> Duration? {
        guard let until = attempts[eventID]?.lockedUntil else { return nil }
        let left = until - uptime()
        if left > .zero { return left }
        attempts[eventID] = nil
        return nil
    }

    private static func minutes(_ duration: Duration) -> Int {
        max(1, Int((duration.components.seconds + 59) / 60))
    }

    private func logUnlock(_ detail: String) {
        store.eventLog.append(EventLogEntry(at: Date(), kind: .remoteUnlock, session: nil, screen: nil, detail: detail))
    }

    /// A Gallery request or command from a connection that holds an unlock restarts its 15 minutes.
    private func noteGalleryActivity(_ connection: UUID?) {
        guard let connection, remoteUnlocks[connection] != nil else { return }
        remoteUnlocks[connection] = uptime()
    }

    private func startExpiry(for connection: UUID) {
        expiryTasks[connection]?.cancel()
        expiryTasks[connection] = Task { [weak self, sleep] in
            while !Task.isCancelled {
                guard let self, let last = self.remoteUnlocks[connection] else { return }
                let left = last + Self.remoteUnlockIdleTimeout - self.uptime()
                if left <= .zero {
                    self.log("Remote unlock: 15 minutes without Gallery use; locking")
                    self.endRemoteUnlock(connection)
                    return
                }
                do { try await sleep(left) } catch { return }
            }
        }
    }

    /// Ends a connection's unlock: it disconnected, its time ran out, or pairing was reset. The key
    /// goes unless the iPad also holds it.
    func endRemoteUnlock(_ connection: UUID) {
        expiryTasks.removeValue(forKey: connection)?.cancel()
        guard remoteUnlocks.removeValue(forKey: connection) != nil else { return }
        if store.vaultHolders.contains(.remote(connection)) { store.release(.remote(connection)) }
    }

    /// A connection closed (or the server stopped): its unlock, if any, ends now.
    func connectionEnded(_ connection: UUID) {
        endRemoteUnlock(connection)
        forgetLiveFrames(connection)
    }

    /// A waiting Print's Composite, for the Print Queue's thumbnails and large preview on the Remote,
    /// a Test Session's too (the Gallery leaves those out). Only a Composite still in the queue is looked up.
    private func queuedCompositeSource(_ id: UUID) -> RemoteThumbnails.Source? {
        guard queue.items.contains(where: { $0.status != .done && $0.composite.id == id }) else { return nil }
        guard let composite = store.composites(includingTests: true).first(where: { $0.id == id })
        else { return nil }
        return .init(url: composite.fileURL, kind: .composite)
    }

    /// Every Composite, GIF and Guestbook Message, newest first, as the iPad Gallery shows them:
    /// Test Sessions never appear.
    private func galleryEntries() -> [GalleryEntry] {
        let canUpload = shareUpload.isOffered
        let composites = store.composites().map { composite in
            GalleryEntry(item: RemoteMediaItem(id: composite.id, kind: .composite, createdAt: composite.createdAt,
                                               layoutName: composite.layoutName, canFetchFullSize: true, canReprint: true,
                                               shareURL: composite.shareURL,
                                               canUploadForQRCode: canUpload && composite.shareURL == nil),
                         source: .init(url: composite.fileURL, kind: .composite))
        }
        let gifs = store.gifs().map { gif in
            GalleryEntry(item: RemoteMediaItem(id: gif.id, kind: .gif, createdAt: gif.createdAt, layoutName: nil,
                                               canFetchFullSize: true, canReprint: false),
                         source: .init(url: gif.fileURL, kind: .gif))
        }
        let messages = store.guestbookMessages().map { message in
            GalleryEntry(item: RemoteMediaItem(id: message.id, kind: .message, createdAt: message.recordedAt, layoutName: nil,
                                               canFetchFullSize: false, canReprint: false),
                         source: .init(url: message.fileURL, kind: .message, duration: message.duration))
        }
        let entries = (composites + gifs + messages).sorted {
            $0.item.createdAt != $1.item.createdAt ? $0.item.createdAt > $1.item.createdAt : $0.item.id.uuidString > $1.item.id.uuidString
        }
        lastGallery = Dictionary(entries.map { ($0.item.id, $0) }, uniquingKeysWith: { first, _ in first })
        return entries
    }
}

/// The Photos library as a Remote's deletion sees it: it finds the recorded copies only if the booth
/// already has access (asking would show an alert in front of Guests), and it never deletes them, since
/// iOS asks to confirm at the booth. The deleter then keeps them in the journal as Photos items left
/// behind, as when the Operator cancels the confirmation on the iPad.
@MainActor
struct RemotePhotosAccess: PhotosLibraryAccess {
    let library: any PhotosLibraryAccess
    let isAuthorized: @MainActor () -> Bool

    struct WaitsForTheBooth: LocalizedError {
        var errorDescription: String? { "Photos copies wait for a tap at the booth" }
    }

    func authorize() async -> Bool { isAuthorized() }
    func existing(_ ids: [String]) -> [String] { library.existing(ids) }
    func ids(createdFrom start: Date, to end: Date, videos: Bool) -> [String] {
        library.ids(createdFrom: start, to: end, videos: videos)
    }
    func delete(_ ids: [String]) async throws { throw WaitsForTheBooth() }
}
