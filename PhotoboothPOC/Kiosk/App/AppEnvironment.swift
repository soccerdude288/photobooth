import Foundation
import Observation
import UIKit

/// The kiosk's dependency container. Built once at launch: fakes in the simulator, with
/// `-fakeDevices` or `-screen`, real adapters otherwise. Injected into SwiftUI with
/// `.environment(_:)` (KioskRootView also injects `flow`, `printQueue`, `store` and `router`).
@Observable
@MainActor
final class AppEnvironment {
    let usesFakeDevices: Bool
    let camera: any MainCamera
    let preview: any PreviewSource
    let recorder: any GuestbookRecorder
    let printer: any PhotoPrinter
    let store: EventStore
    let photosIndex: PhotoLibraryIndex
    let printQueue: PrintQueue
    let flow: SessionFlow
    let router: KioskRouter
    /// The camera that switches to the front camera when the Main Camera stays gone, if wrapped.
    let switchingCamera: SwitchingMainCamera?
    /// The Sony adapter on hardware (for Sony-only readouts such as the focus mode).
    var sonyCamera: SonyMainCamera? { (switchingCamera?.primary ?? camera) as? SonyMainCamera }
    /// The fakes, when in use, so tooling can flip failure knobs.
    let fakes: FakeDevices?
    /// The Operator Remote: the booth's pairing, the rules for remote commands and the listener.
    let boothPairing: BoothPairingStore
    let remoteHost: RemoteHost
    let remoteServer: RemoteServer
    /// "Use as remote" in Operator Mode (set by `AppShell`).
    @ObservationIgnored var onUseAsRemote: () -> Void = {}

    /// The POC objects the real adapters wrap; also what Diagnostics (`ContentView`) shows.
    let pocCamera: CameraController
    let pocHDMI: HDMICapture
    let pocGIF: GIFMaker

    /// Device storage and battery, refreshed every 10 s once started.
    private(set) var device = DeviceStatus()
    /// When the Main Camera stopped being connected (nil while connected).
    private(set) var cameraUnavailableSince: Date?
    /// Ticks once a second once started, so time-based status rules re-evaluate.
    private(set) var now = Date()

    @ObservationIgnored private var started = false
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var lastQueuePersistenceError: String?
    @ObservationIgnored private var lastPhotosIndexError: String?

    init(
        usesFakeDevices: Bool,
        camera: any MainCamera,
        preview: any PreviewSource,
        recorder: any GuestbookRecorder,
        printer: any PhotoPrinter,
        store: EventStore,
        fakes: FakeDevices?,
        pocCamera: CameraController,
        pocHDMI: HDMICapture,
        pocGIF: GIFMaker,
        printQueueURL: URL? = nil,
        photosIndex: PhotoLibraryIndex = .shared,
        pairingSecrets: (any SecretStore)? = nil,
        advertisesRemote: Bool = true
    ) {
        self.usesFakeDevices = usesFakeDevices
        self.camera = camera
        self.preview = preview
        self.recorder = recorder
        self.printer = printer
        self.store = store
        // The print head dead-zone workaround finds the Operator's own Layouts here too (`PrintDeadZone`).
        PrintDeadZoneStore.shared.layoutLookup = { [weak store] id in
            store?.layouts.layout(id: id) ?? BuiltInLayouts.layout(id: id)
        }
        self.photosIndex = photosIndex
        self.fakes = fakes
        self.pocCamera = pocCamera
        self.pocHDMI = pocHDMI
        self.pocGIF = pocGIF
        // Interrupted deletions finish before the Print Queue, the Gallery or the Remote read an Event.
        // A Composite or Event whose deletion replay couldn't finish keeps its Prints held, never sent.
        store.replayDeletionJournal(index: photosIndex)
        let journal = DeletionJournal(rootURL: store.rootURL)
        let queue = PrintQueue(printer: printer, storageURL: printQueueURL,
                               heldComposites: journal.heldItems(), heldFolders: journal.heldFolders())
        // A kit run (`-hardwareTest`) in the sandbox never uses paper, except the one sheet `-hardwarePrint` allows.
        if KioskLaunch.hardwareTest {
            queue.sheetLimit = KioskLaunch.hardwareTestSheetLimit(hardwareTest: true, hardwarePrint: KioskLaunch.hardwarePrint,
                                                                  inSandbox: KioskLaunch.storage.isSandbox)
        }
        self.printQueue = queue
        let liveGifCamera = usesFakeDevices ? nil : LiveGifCamera(hdmi: pocHDMI, camera: pocCamera,
                                                                  switchingCamera: camera as? SwitchingMainCamera)
        let gifCamera: any GifCamera = liveGifCamera ?? FakeGifCamera()
        let flow = SessionFlow(camera: camera, recorder: recorder, printQueue: queue, store: store,
                               gifCamera: gifCamera, timings: KioskLaunch.sessionTimings,
                               hardwareTestMode: KioskLaunch.hardwareTestSessions)
        self.flow = flow
        if let bucket = KioskLaunch.fakeGroupSize {
            flow.groupSizeSource = FakeGroupSizeSource(bucket: bucket)
        } else if !usesFakeDevices {
            // Counts people in the preview for Pose hints, from frames prepared off the main actor.
            // It shares the Capture Card's sampler with the GIFs, so it stays off it while a GIF is captured.
            flow.groupSizeSource = GroupSizeDetector(
                frame: { await liveGifCamera?.countingFrame() },
                canSample: { [weak flow] in GroupSizeDetector.samples(on: flow?.screen) })
        }
        if !usesFakeDevices {
            // Nonstop's "Still going?" check-in: a thumbs-up in the preview keeps the chain going. Full width,
            // since a hand across the room is small; nothing else samples during the check-in.
            flow.thumbsUpSource = ThumbsUpDetector(frame: { await liveGifCamera?.countingFrame(maxWidth: 1920) })
        }
        let router = KioskRouter(flow: flow, store: store, operatorIdleTimeout: KioskLaunch.operatorIdleTimeout)
        self.router = router
        self.switchingCamera = camera as? SwitchingMainCamera
        // Previews and tests never touch the real pairing in the Keychain (the sandbox has its own service).
        let pairing = BoothPairingStore(store: pairingSecrets
            ?? (KioskLaunch.screen != nil || KioskLaunch.isHostingUnitTests ? InMemorySecretStore() : KeychainSecretStore()),
                                        namePrefix: KioskLaunch.storage.boothNamePrefix)
        self.boothPairing = pairing
        let remoteHost = RemoteHost(router: router, flow: flow, queue: queue, store: store, health: { DeviceHealth() },
                                    boothName: { pairing.pairing.name }, photosIndex: photosIndex,
                                    log: { [weak pocCamera] in Self.log($0, to: pocCamera) })
        self.remoteHost = remoteHost
        if let frames = preview as? RemoteFrameSource {
            remoteHost.cameraFrames = { [weak frames] width in
                await frames?.remoteFrame(maxWidth: width) ?? (nil, RemoteLive.noCamera)
            }
        }
        self.remoteServer = RemoteServer(host: remoteHost, advertises: advertisesRemote, log: { [weak pocCamera] in Self.log($0, to: pocCamera) })
        // The Fallback Camera is only swapped back in between Sessions.
        switchingCamera?.isSessionRunning = { [weak flow] in
            guard let flow else { return false }
            return flow.screen != .attract && flow.screen != .breather
        }
        photosIndex.reportFailures { [weak self] error in
            Task { @MainActor [weak self] in
                self?.recordPhotosIndexFailure(error)
            }
        }
        queue.onPersistenceFailure = { [weak self] _ in self?.refreshPersistenceErrors() }
        refreshPersistenceErrors()
        remoteHost.health = { [weak self] in self?.deviceHealth ?? DeviceHealth() }
    }

    /// The environment for this launch (see `KioskLaunch`).
    static func forLaunch() -> AppEnvironment {
        let pocCamera = CameraController()
        let pocHDMI = HDMICapture()
        let pocGIF = GIFMaker()

        let store: EventStore
        if KioskLaunch.screen != nil || KioskLaunch.isHostingUnitTests || KioskLaunch.freshStore {
            // Sample data in a throwaway folder; never touches the real Event.
            let root = KioskLaunch.storage.temporaryURL.appendingPathComponent("KioskPreview-\(UUID().uuidString)")
            let defaults = KioskLaunch.storage.defaults(named: "KioskPreview")
            store = EventStore(rootURL: root, defaults: defaults, defaultEventName: "Jess's Party")
        } else {
            store = EventStore()
        }
        let queueURL = store.rootURL.appendingPathComponent(PrintQueue.fileName)

        let env: AppEnvironment
        if KioskLaunch.usesFakeDevices {
            let fakes = FakeDevices()
            if KioskLaunch.dropMainCamera { fakes.camera.simulateDrop() }
            if KioskLaunch.cardCopyOff { fakes.camera.savesToCard = false }
            if KioskLaunch.cameraInAFS { fakes.camera.focusModeName = "AF-S" }
            if let press = KioskLaunch.fakeShutterPress {
                fakes.camera.shutterPressDelay = press
                fakes.camera.shutterReleaseDelay = ShutterTiming.releaseDelay()
            }
            fakes.recorder.requiresCaptureCard = false
            var camera: any MainCamera = fakes.camera
            var preview: any PreviewSource = fakes.preview
            let after = KioskLaunch.fallbackAfter ?? (KioskLaunch.screen == .operatorFallback ? .seconds(1) : .seconds(60))
            // Screen previews keep one wait, so a dropped fake Sony there looks as it always has.
            let firstAfter = KioskLaunch.screen == nil ? min(SwitchingMainCamera.launchCheck, after) : after
            // Preview launches keep their camera mode out of the real saved one.
            let defaults = KioskLaunch.screen != nil || KioskLaunch.isHostingUnitTests
                ? KioskLaunch.storage.defaults(named: "KioskPreview") : KioskLaunch.storage.defaults
            if let mode = KioskLaunch.cameraMode { defaults.set(mode.rawValue, forKey: SwitchingMainCamera.modeKey) }
            else if KioskLaunch.screen != nil { defaults.removeObject(forKey: SwitchingMainCamera.modeKey) }
            let switching = SwitchingMainCamera(primary: fakes.camera, fallback: FakeFallbackCamera(), fallbackAfter: after,
                                                firstFallbackAfter: firstAfter,
                                                defaults: defaults)
            camera = switching
            preview = SwitchingPreviewSource(base: fakes.preview, camera: switching)
            env = AppEnvironment(usesFakeDevices: true, camera: camera, preview: preview,
                                 recorder: fakes.recorder, printer: fakes.printer, store: store, fakes: fakes,
                                 pocCamera: pocCamera, pocHDMI: pocHDMI, pocGIF: pocGIF, printQueueURL: queueURL)
        } else {
            let printer: any PhotoPrinter = BoothPrinter.saved()
            // On either device, Auto gives the Main Camera the launch check (behind the launch
            // splash) before starting the Fallback Camera; a Sony plugged in later takes back over on Attract.
            let sony = SwitchingMainCamera(primary: SonyMainCamera(controller: pocCamera), fallback: FrontFallbackCamera(),
                                           firstFallbackAfter: SwitchingMainCamera.launchCheck)
            let card = HDMIGuestbookRecorder(hdmi: pocHDMI)
            let preview = SwitchingPreviewSource(base: HDMIPreviewSource(hdmi: pocHDMI, camera: pocCamera), camera: sony)
            // The booth iPad records Guestbook Messages from the Capture Card only, and hides "Leave a
            // message" while it's unplugged. A device that can't take a Capture Card (iPhone)
            // records from its front camera instead.
            let recorder: any GuestbookRecorder
            let guestPreview: any PreviewSource
            if DeviceCapabilities.supportsExternalCameras {
                recorder = card
                guestPreview = preview
            } else {
                let available = AvailableGuestbookRecorder(card: card, front: FrontGuestbookRecorder(switchingCamera: sony))
                recorder = available
                guestPreview = GuestbookPreviewSource(base: preview, recorder: available)
            }
            env = AppEnvironment(usesFakeDevices: false, camera: sony,
                                 preview: guestPreview,
                                 recorder: recorder, printer: printer,
                                 store: store, fakes: nil,
                                 pocCamera: pocCamera, pocHDMI: pocHDMI, pocGIF: pocGIF, printQueueURL: queueURL)
        }
        if KioskLaunch.screen != nil {
            if let theme = KioskLaunch.theme { env.store.event.themeID = theme }
            if let name = KioskLaunch.previewEventName { env.store.event.name = name }
        }
        if KioskLaunch.screen != nil || KioskLaunch.freshStore {
            if KioskLaunch.layoutSwitch { env.store.event.guestLayoutSwitch = true }
            if KioskLaunch.fakeQRCode != nil { env.store.event.qrCodeOnReview = true }
            if let id = KioskLaunch.collageLayoutID { env.store.event.layoutID = id }
        }
        if let screen = KioskLaunch.screen { env.applyScreenPreview(screen) }
        if KioskLaunch.collageSamples, KioskLaunch.freshStore { CollageSamples.seed(in: env.store) }
        if KioskLaunch.showsOnboarding(completed: store.onboardingCompleted) { env.router.startOnboarding() }
        return env
    }

    /// Starts the devices, the guest flow's idle monitor and the health monitor. Call once the UI
    /// is on screen (ImageCaptureCore authorization can hang if requested earlier). Idempotent.
    func start() async {
        guard !started, !KioskLaunch.isHostingUnitTests else { return }
        started = true
        flow.start()
        PhotoSounds.prepare()
        switchingCamera?.start()
        startMonitor()
        // Screen previews show sample Remotes instead of listening.
        if KioskLaunch.screen == nil { remoteServer.start(pairing: boothPairing.pairing) }
        if !usesFakeDevices {
            // Camera and microphone access decide whether the front camera can record the Guestbook.
            if let front = (recorder as? AvailableGuestbookRecorder)?.front as? FrontGuestbookRecorder { await front.authorize() }
            await pocCamera.start()
            pocHDMI.log = { [weak pocCamera] in Self.log("HDMI: \($0)", to: pocCamera) }
            switchingCamera?.log = { [weak pocCamera] in Self.log("Camera: \($0)", to: pocCamera) }
            (switchingCamera?.fallback as? FrontFallbackCamera)?.log = { [weak pocCamera] in Self.log("Front: \($0)", to: pocCamera) }
            pocGIF.log = { [weak pocCamera] in Self.log("GIF: \($0)", to: pocCamera) }
            flow.log = { [weak pocCamera] in Self.log($0, to: pocCamera) }
            await pocHDMI.start()
        }
    }

    /// Before this device becomes a Remote: stops listening, the health monitor, the guest flow and
    /// the Print Queue (a sheet already at the printer finishes).
    func shutDown() {
        remoteServer.stop()
        monitor?.cancel()
        monitor = nil
        flow.stop()
        printQueue.stop()
        Self.log("Role: switched to Remote", to: pocCamera)
        if !KioskLaunch.isHostingUnitTests { UIApplication.shared.isIdleTimerDisabled = false }
    }

    /// "Reset Remote pairing": a new secret, and every connected Remote is dropped at once.
    func resetRemotePairing() {
        boothPairing.reset()
        if started && KioskLaunch.screen == nil {
            remoteServer.start(pairing: boothPairing.pairing)
        } else {
            remoteServer.stop()
        }
        Self.log("Remote: pairing reset", to: pocCamera)
    }

    /// A kiosk log line: into the POC camera log (on screen in Diagnostics, and the booth's
    /// `Documents/camera-log.txt`), or in a test sandbox into the sandbox's own camera log.
    static func log(_ text: String, to pocCamera: CameraController?) {
        if KioskLaunch.storage.isSandbox { SandboxLog.append(text) } else { pocCamera?.append(text) }
    }

    // MARK: - Health

    var deviceHealth: DeviceHealth {
        DeviceHealth(
            takenAt: now,
            camera: camera.connection,
            cameraUnavailableSince: cameraUnavailableSince,
            cameraBatteryPercent: camera.batteryPercent,
            cameraDialMode: camera.dialMode,
            cameraSavesToCard: camera.savesToCard,
            cameraSingleShotDrive: camera.singleShotDrive,
            cameraCardShotsRemaining: camera.cardShotsRemaining,
            cameraOverheating: camera.isOverheating,
            fallbackCameraInUse: camera.isFallbackCamera,
            fallbackCameraForced: switchingCamera?.isFallbackForced ?? false,
            mainCameraConnection: switchingCamera?.primary.connection ?? (camera.isFallbackCamera ? .gone : camera.connection),
            cameraModel: camera.displayName,
            cameraFocusMode: camera.focusModeName,
            previewSource: preview.activeSource,
            supportsCaptureCard: DeviceCapabilities.supportsExternalCameras,
            captureCardConnected: preview.isCaptureCardConnected,
            guestbookAvailable: recorder.isAvailable,
            guestbookLastMessageSilent: recorder.lastMessageSilent,
            printerStatus: printer.status,
            paperRemaining: printer.paperRemaining,
            paperCapacity: printer.paperCapacity,
            inkRemaining: printer.inkRemaining,
            printQueueFailing: printQueue.isFailing,
            printQueuePending: printQueue.pendingCount,
            printQueuePaused: printQueue.isPaused,
            printQueueLocked: printQueue.lockedCount,
            storageError: store.lastError ?? photosIndex.persistenceError,
            printQueuePersistenceError: printQueue.persistenceError,
            deviceStorageFreeBytes: device.storageFreeBytes,
            deviceStorageTotalBytes: device.storageTotalBytes,
            deviceBatteryLevel: device.batteryLevel,
            deviceCharging: device.isCharging
        )
    }

    var statusLevel: StatusLevel { StatusRules.level(for: deviceHealth, printingEnabled: store.event.printingEnabled,
                                                         keepsOriginalShots: store.event.keepOriginals,
                                                         offersMessage: store.event.sessionKinds.offers(.guestbook)) }

    /// Adapter failures may arrive outside the guest flow. Record each continuous failure once,
    /// including a restored corrupt file, so acknowledgement and a later successful save keep history.
    func refreshPersistenceErrors() {
        let queueError = printQueue.persistenceError
        if let queueError, queueError != lastQueuePersistenceError {
            store.saveErrors.record(message: queueError, operation: "Print Queue")
        }
        lastQueuePersistenceError = queueError
        let indexError = photosIndex.persistenceError
        if let indexError { recordPhotosIndexFailure(indexError) }
        lastPhotosIndexError = indexError
    }

    private func recordPhotosIndexFailure(_ error: String) {
        guard error != lastPhotosIndexError else { return }
        store.saveErrors.record(message: error, operation: "Photos index")
        lastPhotosIndexError = error
    }

    private func startMonitor() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        device = DeviceStatus.current()
        monitor = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                guard let self else { return }
                self.now = Date()
                self.refreshPersistenceErrors()
                if self.camera.connection == .connected {
                    self.cameraUnavailableSince = nil
                } else if self.cameraUnavailableSince == nil {
                    self.cameraUnavailableSince = self.now
                }
                ticks += 1
                if ticks % 10 == 0 { self.device = DeviceStatus.current() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: - Screen previews (-screen)

    /// Gives the Attract previews a few finished items to show (once; the simulator's store persists).
    private func seedRecentSamples(composite: UIImage?) {
        guard store.composites().isEmpty, store.gifs().isEmpty else { return }
        if let jpeg = composite?.jpegData(compressionQuality: 0.85) {
            for _ in 0..<2 { _ = try? store.saveComposite(jpegData: jpeg, layout: store.collageLayout) }
        }
        let frames = (1...5).compactMap { PartyScene.image(size: CGSize(width: 800, height: 560), time: Double($0), lit: true, variant: $0)?.cgImage }
        if let gif = GifEncoder.encode(frames, style: .stopMotion) { _ = try? store.saveGif(data: gif, style: .stopMotion) }
    }

    /// Pins the UI to one screen with sample data.
    func applyScreenPreview(_ preview: ScreenPreview) {
        store.event.printingEnabled = KioskLaunch.previewPrintingEnabled
        store.event.printsOnRequest = KioskLaunch.previewPrintsOnRequest
        store.event.poseHints = KioskLaunch.previewPoseHints
        // The preview defaults outlive each launch; a hint left by `-screen onboarding` mustn't show up in later screenshots.
        store.operatorHoldHintPending = false
        // Review's Layout row: guests may switch, on the default landscape Layout or a portrait one.
        if preview == .reviewLayouts || preview == .reviewLayoutsPortrait { store.event.guestLayoutSwitch = true }
        if preview == .reviewLayoutsPortrait { store.event.layoutID = BuiltInLayouts.stripOfThree.id }
        let thumbnails = (1...Layout.maxShots).compactMap {
            PartyScene.image(size: CGSize(width: 1500, height: 1000), time: Double($0) * 1.3, lit: true, variant: $0)
        }
        let composite = flow.renderer.render(shots: thumbnails, layout: store.collageLayout, overlay: store.overlayImage(),
                                             caption: FooterCaption(eventName: store.event.name), images: store.layouts.images,
                                             logo: store.logoImage(for: .corner), paperLogo: store.logoImage(for: .paper),
                                             logoBacking: store.logoBacking(for: .corner))
        let message = GuestbookMessage(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("sample.mov"),
                                       duration: 12)
        if KioskLaunch.screen != nil, KioskLaunch.recoverySamples,
           let jpeg = composite.jpegData(compressionQuality: 0.85) {
            _ = try? store.recoverComposite(jpegData: jpeg, layout: store.collageLayout, isTest: false,
                                           event: store.event, reason: "Sample Event save failure")
            store.reportSaveFailure(CocoaError(.fileWriteOutOfSpace), operation: "Sample Composite", event: store.event)
        }
        switch preview {
        case .attract:
            seedRecentSamples(composite: composite)
            flow.pin(.attract)
        case .splash:
            // `KioskRootView` pins the launch splash over the Attract Screen.
            flow.pin(.attract)
        case .attractAll:
            store.event.sessionKinds = .all
            store.event.extraSessions = [.single, .stopMotion, .boomerang, .message]
            seedRecentSamples(composite: composite)
            flow.pin(.attract)
        case .attractPhotoOnly:
            fakes?.preview.isCaptureCardConnected = false
            fakes?.recorder.isEnabled = false
            seedRecentSamples(composite: composite)
            flow.pin(.attract)
        case .attractShowcase:
            seedRecentSamples(composite: composite)
            flow.pin(.attract)
        case .attractNonstop:
            store.event.sessionKinds = .all
            store.event.extraSessions = [.single, .nonstop, .stopMotion, .boomerang, .message]
            seedRecentSamples(composite: composite)
            flow.pin(.attract)
        case .countdown:
            // Shot 2 as far as the Layout goes (a Single has one), so the frame mask has a Shot to frame.
            let shot = min(max(KioskLaunch.previewShot ?? 2, 1), store.collageLayout.shotCount)
            flow.pin(.countdown(shot: shot, remaining: 3), shotThumbnails: Array(thumbnails.prefix(shot - 1)))
        case .jumpScare:
            store.event.jumpScare = .oneIn8
            flow.pinJumpScare()
        case .shotMoment:
            let shot = min(max(KioskLaunch.previewShot ?? 1, 1), store.collageLayout.shotCount)
            flow.pin(.shotMoment(shot: shot), shotThumbnails: Array(thumbnails.prefix(shot)))
        case .makingPrint: flow.pin(.makingPrint, shotThumbnails: Array(thumbnails.prefix(3)))
        case .makingPrintSingle: flow.pin(.makingPrint, shotThumbnails: Array(thumbnails.prefix(1)))
        case .review: flow.pin(.review, shotThumbnails: thumbnails, compositeImage: composite)
        case .makingPrintDigital:
            store.event.printingEnabled = true
            fakes?.printer.simulateOffline()
            flow.pin(.makingPrint, shotThumbnails: Array(thumbnails.prefix(3)))
        case .reviewDigital:
            store.event.printingEnabled = true
            fakes?.printer.simulateOffline()
            flow.pin(.review, shotThumbnails: thumbnails, compositeImage: composite)
        case .thankYouDigital:
            store.event.printingEnabled = true
            fakes?.printer.simulateOffline()
            flow.pin(.thankYou)
        case .shareOptions, .shareEmail, .shareSent: flow.pin(.review, shotThumbnails: thumbnails, compositeImage: composite)
        case .reviewQRCode:
            store.event.qrCodeOnReview = true
            flow.pin(.review, shotThumbnails: thumbnails, compositeImage: composite)
        case .reviewLayouts, .reviewLayoutsPortrait:
            flow.pin(.review, shotThumbnails: Array(thumbnails.prefix(store.collageLayout.shotCount)), compositeImage: composite)
        case .reviewSingle:
            let single = flow.renderer.render(shots: Array(thumbnails.prefix(1)), layout: store.singleLayout, overlay: nil,
                                              caption: FooterCaption(eventName: store.event.name), images: store.layouts.images,
                                              logo: store.logoImage(for: .corner), paperLogo: store.logoImage(for: .paper),
                                              logoBacking: store.logoBacking(for: .corner))
            flow.pin(.review, shotThumbnails: Array(thumbnails.prefix(1)), compositeImage: single)
        case .quickReview, .quickReviewCheckIn:
            let single = flow.renderer.render(shots: Array(thumbnails.dropFirst(2).prefix(1)), layout: store.singleLayout, overlay: nil,
                                              caption: FooterCaption(eventName: store.event.name), images: store.layouts.images,
                                              logo: store.logoImage(for: .corner), paperLogo: store.logoImage(for: .paper),
                                              logoBacking: store.logoBacking(for: .corner))
            let checkIn = preview == .quickReviewCheckIn
            flow.pinQuickReview(compositeImage: single, item: checkIn ? 10 : 3, checkIn: checkIn)
        case .photoChoice: flow.pin(.photoChoice)
        case .gifChoice: flow.pin(.gifChoice)
        case .gifCountdown: flow.pin(.gifCountdown(remaining: 3))
        case .gifCapture:
            flow.pin(KioskLaunch.previewGifStyle == .boomerang ? .gifCapture(frame: 0, total: 0) : .gifCapture(frame: 3, total: 5))
            if KioskLaunch.previewGifStyle == .boomerang { flow.pinBoomerang(banner: .recording) }
        case .gifRecording:
            flow.pin(.gifCapture(frame: 0, total: 0))
            flow.pinBoomerang(banner: .recording)
        case .gifDone:
            flow.pin(.gifCapture(frame: 0, total: 0))
            flow.pinBoomerang(banner: .done)
        case .gifReview:
            // A pose's real size, so the card's fit shows as it will.
            let frames = (1...5).compactMap { PartyScene.image(size: CGSize(width: 1280, height: 860), time: Double($0), lit: true, variant: $0)?.cgImage }
            flow.pin(.gifReview, gifData: GifEncoder.encode(frames, style: .stopMotion))
        case .getReady: flow.pin(.getReady(remaining: 3))
        case .recording: flow.pin(.recording(elapsed: 12))
        case .playback: flow.pin(.playback, guestbookMessage: message)
        case .thankYou: flow.pin(.thankYou)
        case .hangOn:
            fakes?.camera.connection = .reconnecting
            flow.pin(.hangOn, shotThumbnails: Array(thumbnails.prefix(1)))
        case .breather:
            fakes?.camera.connection = .gone
            flow.pin(.breather)
        case .operatorPin:
            flow.pin(.attract)
            router.requestOperatorMode()
        case .operatorStatus, .photosLeftBehind:
            if preview == .photosLeftBehind || KioskLaunch.photosLeftBehindSamples { PreviewPhotosLibrary.seedSamples(in: store) }
            if KioskLaunch.dropMainCamera { fakes?.camera.simulateDrop() }
            if KioskLaunch.printQueuePaused, let jpeg = composite.jpegData(compressionQuality: 0.85) {
                // Paused first, so the fake printer doesn't print the samples straight away.
                printQueue.pause()
                for copies in [1, 2] {
                    if let sample = try? store.saveComposite(jpegData: jpeg, layout: store.collageLayout) {
                        printQueue.enqueue(sample, copies: copies)
                    }
                }
            }
            flow.pin(.attract)
            router.openOperatorMode(.status)
            if KioskLaunch.idleWarning { router.previewIdleWarning() }
        case .testSession:
            flow.pin(.attract)
            router.openOperatorMode(.testSession)
        case .printerSettings, .deadZoneSettings, .manualPhotoPrint:
            if KioskLaunch.printQueuePaused { printQueue.pause() }
            flow.pin(.attract)
            router.openOperatorMode(.printer)
        case .eventStart:
            flow.pin(.attract)
            router.openOperatorMode(.startScreen)
        case .eventLook:
            flow.pin(.attract)
            router.openOperatorMode(.nameAndLook)
        case .logoLab:
            // `OperatorRoute.previewPath` pushes the lab over Name & Look.
            LogoLabSample.seed(store)
            flow.pin(.attract)
            router.openOperatorMode(.nameAndLook)
        case .eventLayouts, .eventLayoutPicker, .layoutBuilder:
            // LayoutsView opens the picker, or the builder on a sample Layout, when it sees those screens.
            flow.pin(.attract)
            router.openOperatorMode(.layouts)
        case .eventSession:
            flow.pin(.attract)
            router.openOperatorMode(.session)
        case .eventPrinting:
            flow.pin(.attract)
            router.openOperatorMode(.printing)
        case .operatorCamera:
            flow.pin(.attract)
            router.openOperatorMode(.camera)
        case .operatorDevice:
            flow.pin(.attract)
            router.openOperatorMode(.device)
        case .operatorEvents:
            flow.pin(.attract)
            router.openOperatorMode(.events)
        case .reelSheet:
            // Sample photos and a GIF so the reel sheet has something to count.
            for i in 0..<4 {
                if let jpeg = thumbnails[i % thumbnails.count].jpegData(compressionQuality: 0.8) { _ = try? store.saveComposite(jpegData: jpeg, layout: store.singleLayout) }
            }
            let frames = (1...4).compactMap { PartyScene.image(size: CGSize(width: 800, height: 560), time: Double($0), lit: true, variant: $0)?.cgImage }
            if let gif = GifEncoder.encode(frames, style: .stopMotion) { _ = try? store.saveGif(data: gif, style: .stopMotion) }
            flow.pin(.attract)
            router.openOperatorMode(.events)
        case .operatorFallback:
            // The fake Sony is gone; the wrapper (1 s) switches to the fake iPad camera.
            fakes?.camera.simulateDrop()
            flow.pin(.attract)
            router.openOperatorMode(.status)
        case .onboarding:
            flow.pin(.attract)
            router.startOnboarding()
        case .aiAssistant, .qrSharing:
            flow.pin(.attract)
            router.openOperatorMode(.device)
        case .gallery, .collageBuilder:
            // Two Sessions' Original Shots; `GalleryView` opens the collage builder for `collageBuilder`.
            store.seedOriginalShotSamples(renderer: flow.renderer)
            if KioskLaunch.printQueuePaused { printQueue.pause() }
            flow.pin(.attract)
            router.openOperatorMode(.gallery)
        case .collageBuilderEmpty:
            store.event.keepOriginals = false
            flow.pin(.attract)
            router.openOperatorMode(.gallery)
        case .galleryRetaken:
            // The two sample Sessions, plus a third the guests retook (`GalleryView` opens on Retaken).
            store.seedOriginalShotSamples(renderer: flow.renderer)
            if let jpeg = PartyScene.image(size: CGSize(width: 1500, height: 1000), time: 5.3, lit: true, variant: 6)?
                .jpegData(compressionQuality: 0.85),
               let saved = try? store.saveComposite(jpegData: jpeg, layout: store.singleLayout) {
                _ = try? store.markRetaken(saved, jpeg: jpeg)
            }
            flow.pin(.attract)
            router.openOperatorMode(.gallery)
        case .remoteBooths, .remoteDashboard, .remoteLost, .remoteGallery, .remoteGalleryLocked, .remoteGalleryViewer, .remoteEventSetup, .remoteLive:
            // Remote role (`RemoteModel.applyScreenPreview`); no booth is built for these.
            break
        case .operatorRemote:
            // Sample Remotes; previews never listen (`start()`).
            remoteServer.showPreviewRemotes([
                .init(id: UUID(), name: "Sam's iPhone", since: now.addingTimeInterval(-42 * 60)),
                .init(id: UUID(), name: "Assistant's iPhone", since: now.addingTimeInterval(-5 * 60)),
            ])
            flow.pin(.attract)
            router.openOperatorMode(.remote)
        }
    }
}

/// Device storage and battery.
struct DeviceStatus: Hashable, Sendable {
    var storageFreeBytes: Int64?
    var storageTotalBytes: Int64?
    /// 0...1, nil when unknown (simulator).
    var batteryLevel: Double?
    var isCharging = false

    @MainActor
    static func current() -> DeviceStatus {
        var status = DeviceStatus()
        let home = URL(fileURLWithPath: NSHomeDirectory())
        if let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            status.storageFreeBytes = values.volumeAvailableCapacityForImportantUsage
            status.storageTotalBytes = values.volumeTotalCapacity.map(Int64.init)
        }
        let device = UIDevice.current
        if device.batteryLevel >= 0 { status.batteryLevel = Double(device.batteryLevel) }
        status.isCharging = device.batteryState == .charging || device.batteryState == .full
        return status
    }
}
