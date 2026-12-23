import Foundation

/// Launch arguments for the kiosk (the POC's own probe flags stay in `LaunchOptions`).
///
/// - `-diagnostics`: show the POC `ContentView` instead of the kiosk (CameraFlowUITests pass it).
/// - `-cameraAudit`: record every setting the Sony body reports, instead of starting the booth
///   (`CameraAuditSession`).
/// - `-fakeDevices`: use fake devices on a real iPad (always on in the simulator).
/// - `-hardwareTest`: for a run on the real kit. In the test sandbox no sheet reaches the printer
///   (Prints wait in the Print Queue, `PrintQueue.sheetLimit`); outside it guest Sessions are tests and drop
///   their Prints, as before.
/// - `-hardwarePrint`: with `-hardwareTest` in the sandbox, one sheet of this launch may reach the printer.
/// - `-screen <name>`: pin the UI to one screen with sample data, for screenshots. Implies fakes.
/// - `-skipOnboarding`: never show first-time setup (UI tests that start from a fresh install).
/// - `-role booth|remote`: open in this role without saving it (`AppRoleStore`).
/// - `-remoteDemoBooth`: in Remote role, also run a booth on fake devices inside the app, paired
///   and on loopback (`RemoteDemoBooth`), so UI tests drive the Remote's actions on one simulator.
/// - `-fakeAssistant ready|noKey|offline`: Design with AI talks to `FakeAssistantProvider.designDemo()`
///   with an in-memory placeholder key (none for `noKey`) and a fixed connection (none for `offline`).
/// - `-qrCode ready|fail`: with `-freshStore` or a screen preview, the Event shows a QR code on Review
///   (`Event.qrCodeOnReview`), uploaded by `FakePhotoUploader` (which fails for `fail`) with an
///   in-memory placeholder token. Screen previews use the fake uploader without it too.
/// - `-remoteDemoGallery <n>`: the demo booth's Gallery also holds n more Composites (paging tests).
/// - `-remoteGalleryPageSize <n>`: the Remote's Gallery lists n items a page.
/// - `-remoteDemoProtected`: the demo booth's Event is a locked Protected Event.
/// - `-testSandbox`: keep everything in the test sandbox (`storage`), never the booth's data.
/// - `-shortTimeouts`: with `-testSandbox`, the idle timeouts a guest or Operator waits out are short
///   (`ShortTimeouts`), so a test can check them without waiting minutes. Ignored outside the sandbox.
enum KioskLaunch {
    static let arguments = ProcessInfo.processInfo.arguments

    static let diagnostics = arguments.contains("-diagnostics")
    static let cameraAudit = arguments.contains("-cameraAudit")
    static let fakeDevicesRequested = arguments.contains("-fakeDevices")
    static let hardwareTest = arguments.contains("-hardwareTest")
    static let previewPrintingEnabled = arguments.contains("-printingOn")
    /// With `-printingOn`, a `-screen` preview's Event prints only when a guest taps Print on Review.
    static let previewPrintsOnRequest = arguments.contains("-printOnRequest")
    /// Turns Pose hints on for `-screen` previews, so the countdown screenshots show one.
    static let previewPoseHints = arguments.contains("-poseHints")
    /// `-fakeGroupSize single|small|large` gives the Pose hints a fixed group size, for previews and demos.
    static let fakeGroupSize: GroupSizeBucket? = {
        guard let index = arguments.firstIndex(of: "-fakeGroupSize"), index + 1 < arguments.count else { return nil }
        return GroupSizeBucket(rawValue: arguments[index + 1])
    }()
    /// Which Pose Hint the pinned countdown previews show (`-poseHint group.hug`); default the first anyone one.
    static let previewPoseHintID: String? = {
        guard let index = arguments.firstIndex(of: "-poseHint"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }()
    /// `-orientation portrait|landscape|automatic`: which way up this launch's booth stands, whatever
    /// the Operator set (`BoothOrientation`); `saved` is the Operator's setting. Not named after the
    /// setting's key: UserDefaults reads launch arguments, so that would hide what the Operator picks.
    static let boothOrientation: String? = {
        guard let i = arguments.firstIndex(of: "-orientation"), i + 1 < arguments.count, arguments[i + 1] != "saved" else { return nil }
        return arguments[i + 1]
    }()
    static let skipOnboarding = arguments.contains("-skipOnboarding")
    static let remoteDemoBooth = arguments.contains("-remoteDemoBooth")
    static let remoteDemoGalleryExtras: Int = {
        guard let i = arguments.firstIndex(of: "-remoteDemoGallery"), i + 1 < arguments.count else { return 0 }
        return max(Int(arguments[i + 1]) ?? 0, 0)
    }()
    static let remoteGalleryPageSize: Int? = {
        guard let i = arguments.firstIndex(of: "-remoteGalleryPageSize"), i + 1 < arguments.count else { return nil }
        return Int(arguments[i + 1])
    }()
    /// `-remoteDemoProtected`: the demo booth's current Event is a Protected Event, locked, with
    /// `RemoteDemoBooth.protectedPassword`.
    static let remoteDemoProtected = arguments.contains("-remoteDemoProtected")

    /// First-time setup shows on a device that hasn't finished it, except in tests and previews
    /// (`-screen onboarding` opens it on purpose).
    static func showsOnboarding(completed: Bool) -> Bool {
        !completed && screen == nil && !skipOnboarding && !isHostingUnitTests
    }

    static let theme: BoothLookID? = {
        guard let i = arguments.firstIndex(of: "-theme"), i + 1 < arguments.count else { return nil }
        return BoothLookID(storedValue: arguments[i + 1])
    }()

    static let previewGifStyle: GifStyle? = {
        guard let i = arguments.firstIndex(of: "-gifStyle"), i + 1 < arguments.count else { return nil }
        return GifStyle(rawValue: arguments[i + 1])
    }()

    static let previewEventName: String? = {
        guard let i = arguments.firstIndex(of: "-eventName"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }()

    /// `-onboardingStep <name>`: with `-screen onboarding`, open first-time setup on this page.
    static let onboardingStep: OnboardingStep? = {
        guard screen != nil, let i = arguments.firstIndex(of: "-onboardingStep"), i + 1 < arguments.count else { return nil }
        return OnboardingStep.allCases.first { "\($0)" == arguments[i + 1] }
    }()

    static let role: AppRole? = {
        guard let i = arguments.firstIndex(of: "-role"), i + 1 < arguments.count else { return nil }
        return AppRole(rawValue: arguments[i + 1])
    }()

    static let screen: ScreenPreview? = {
        guard let i = arguments.firstIndex(of: "-screen"), i + 1 < arguments.count else { return nil }
        return ScreenPreview(rawValue: arguments[i + 1])
    }()

    /// `-fallbackAfter <seconds>`: wrap the fake camera so the Fallback Camera takes over after this long
    /// (hardware always uses 60 s).
    static let fallbackAfter: Duration? = {
        guard let i = arguments.firstIndex(of: "-fallbackAfter"), i + 1 < arguments.count,
              let seconds = Double(arguments[i + 1]) else { return nil }
        return .milliseconds(Int(seconds * 1000))
    }()

    /// `-cameraMode auto|mainCamera|ipadCamera`: start with this camera mode (preview launches only).
    static let cameraMode: CameraMode? = {
        guard let i = arguments.firstIndex(of: "-cameraMode"), i + 1 < arguments.count else { return nil }
        return CameraMode(rawValue: arguments[i + 1])
    }()

    /// `-dropMainCamera`: start with the fake Sony unplugged (UI tests and previews).
    static let dropMainCamera = arguments.contains("-dropMainCamera")

    /// `-cardCopyOff`: the fake Sony isn't saving Shots to its card.
    static let cardCopyOff = arguments.contains("-cardCopyOff")

    /// `-cameraInAFS`: the fake Sony reports AF-S as its focus mode (it reports AF-C otherwise).
    static let cameraInAFS = arguments.contains("-cameraInAFS")

    /// `-printQueuePaused`: with `-screen operatorStatus`, start with the Print Queue paused and two Prints waiting;
    /// with `-screen gallery`, paused and empty.
    static let printQueuePaused = arguments.contains("-printQueuePaused")

    /// `-idleWarning`: with `-screen operatorStatus`, show the "Closing Operator Mode" banner.
    static let idleWarning = arguments.contains("-idleWarning")

    /// With a screen preview, seed a rescued Composite and its save error for Operator UI checks.
    static let recoverySamples = arguments.contains("-recoverySamples")
    /// With a screen preview, seed two deletions whose Photos copies were left behind (`PreviewPhotosLibrary`).
    static let photosLeftBehindSamples = arguments.contains("-photosLeftBehindSamples")
    /// `-freshStore`: a guest-mode launch on a throwaway store (UI tests that create Events).
    static let freshStore = arguments.contains("-freshStore")
    /// `-collageSamples`: with `-freshStore`, seed a Composite and a collage made from its Shots (`CollageSamples`).
    static let collageSamples = arguments.contains("-collageSamples")
    /// `-layoutSwitch`: with `-freshStore` or a screen preview, the throwaway Event lets guests switch
    /// Layouts on Review (`guestLayoutSwitch`).
    static let layoutSwitch = arguments.contains("-layoutSwitch")
    /// `-collageLayout <id>`: with `-freshStore` or a screen preview, the throwaway Event's Collage Layout.
    static let collageLayoutID: String? = {
        guard let i = arguments.firstIndex(of: "-collageLayout"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }()

    /// `-countdownShot <n>`: with `-screen countdown` or `-screen shotMoment`, show Shot n (1-based, at most the
    /// Layout's Shots). Default 2 for the countdown and 1 for the Shot moment, as far as the Layout goes.
    static let previewShot: Int? = {
        guard let i = arguments.firstIndex(of: "-countdownShot"), i + 1 < arguments.count else { return nil }
        return Int(arguments[i + 1])
    }()

    /// This process is the host app of the unit tests: don't start devices or timers.
    static let isHostingUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    enum FakeAssistant: String, Sendable { case ready, noKey, offline }

    enum FakeQRCode: String, Sendable { case ready, fail }

    static let fakeQRCode: FakeQRCode? = {
        guard let i = arguments.firstIndex(of: "-qrCode") else { return nil }
        return i + 1 < arguments.count ? FakeQRCode(rawValue: arguments[i + 1]) ?? .ready : .ready
    }()

    static let fakeAssistant: FakeAssistant? = {
        guard let i = arguments.firstIndex(of: "-fakeAssistant") else { return nil }
        return i + 1 < arguments.count ? FakeAssistant(rawValue: arguments[i + 1]) ?? .ready : .ready
    }()

    static var usesFakeDevices: Bool {
        isSimulator || fakeDevicesRequested || screen != nil || isHostingUnitTests
    }

    // MARK: - Test sandbox

    /// `-testSandbox`: every store, the UserDefaults suite, the Keychain services and the Remote's
    /// pairing use the test sandbox (`BoothStorage.sandbox()`, wiped at launch), and nothing is saved
    /// to the Photo Library (`PhotoLibrary`). Every UI test and the unit-test host launch with it, so
    /// a run on the booth iPad leaves the booth's data exactly as it was.
    static let testSandbox = arguments.contains("-testSandbox")

    /// `-sandboxFootprint` (with `-testSandbox`): what the booth kept outside the sandbox when this
    /// launch started, shown in the UI for the sandbox guard UI test (`SandboxFootprintTag`).
    static let launchFootprint: BoothFootprint? =
        testSandbox && arguments.contains("-sandboxFootprint") ? BoothFootprint.take(of: .booth) : nil

    /// The one root decision every store reads: the booth's places, or the test sandbox.
    static let storage: BoothStorage = {
        guard testSandbox else { return .booth }
        _ = launchFootprint
        let sandbox = BoothStorage.sandbox()
        sandbox.wipe()
        return sandbox
    }()

    static let hardwarePrint = arguments.contains("-hardwarePrint")

    /// `-shortTimeouts`, honoured only in the test sandbox: the booth itself always keeps the real timeouts.
    static let shortTimeouts = shortTimeoutsApply(requested: arguments.contains("-shortTimeouts"), inSandbox: testSandbox)

    static func shortTimeoutsApply(requested: Bool, inSandbox: Bool) -> Bool { requested && inSandbox }
    /// `-hardwareTest` marks guest Sessions as tests only outside the test sandbox: in the sandbox they
    /// can't reach the booth's Gallery anyway.
    static var hardwareTestSessions: Bool { hardwareTestMarksSessions(hardwareTest: hardwareTest, inSandbox: storage.isSandbox) }

    static func hardwareTestMarksSessions(hardwareTest: Bool, inSandbox: Bool) -> Bool { hardwareTest && !inSandbox }

    /// The Print Queue's `sheetLimit` for this launch. Only in the test sandbox, which the next launch
    /// wipes, does `-hardwareTest` hold Prints in the queue (0 sheets, or 1 with `-hardwarePrint`). Outside
    /// it a held Print would print on the booth's next normal launch, so there `-hardwareTest` stays as
    /// before: its test Sessions drop their Prints (`hardwareTestSessions`) and nothing is held.
    static func hardwareTestSheetLimit(hardwareTest: Bool, hardwarePrint: Bool, inSandbox: Bool) -> Int? {
        guard hardwareTest, inSandbox else { return nil }
        return hardwarePrint ? 1 : 0
    }

    /// `-fakeShutterPress <ms>`: the fake Sony reports its full-press (S2) this long after `takeShot()`,
    /// and its release delay is the saved one, as the A7 III does (`FakeMainCamera.shutterPressDelay`).
    /// Fake devices only; the real Sony always reports S2.
    static let fakeShutterPress: Duration? = {
        guard let i = arguments.firstIndex(of: "-fakeShutterPress"), i + 1 < arguments.count,
              let milliseconds = Int(arguments[i + 1]) else { return nil }
        return .milliseconds(max(milliseconds, 0))
    }()
}

/// Screens `-screen <name>` can pin.
enum ScreenPreview: String, CaseIterable, Sendable {
    case splash, attract, attractAll, attractPhotoOnly, attractShowcase, countdown, shotMoment, makingPrint, makingPrintSingle, review, getReady, recording
    case playback, thankYou, hangOn, breather, shareOptions, shareEmail, shareSent
    case photoChoice, gifChoice, gifCountdown, gifCapture, gifReview, reviewSingle
    case operatorPin, operatorStatus, testSession, printerSettings, operatorCamera, operatorFallback, layoutBuilder, reelSheet
    /// The pages of This Event, and Layouts & Overlay's Layout picker.
    case eventStart, eventLook, eventLayouts, eventLayoutPicker, eventSession, eventPrinting
    case operatorDevice, operatorEvents
    case operatorRemote
    case photosLeftBehind
    case onboarding
    case remoteBooths, remoteDashboard, remoteLost
    case aiAssistant
    case gallery, collageBuilder, collageBuilderEmpty
    case remoteGallery, remoteGalleryLocked, remoteGalleryViewer
    /// The Remote's Event setup on a sample setup.
    case remoteEventSetup
    /// The Remote's Live screen on a sample frame.
    case remoteLive
    case reviewLayouts, reviewLayoutsPortrait
    case jumpScare
    case gifRecording, gifDone
    /// The printer isn't ready, so the Session is digital-only.
    case makingPrintDigital, reviewDigital, thankYouDigital
    /// The Gallery with a Retaken Composite, its Retaken filter chosen.
    case galleryRetaken
    /// Nonstop's quick review, the chain's third photo.
    case quickReview
    /// The Attract Screen offering every Preset, Nonstop included.
    case attractNonstop
    /// Nonstop's "Still going?" check-in, the chain's tenth photo.
    case quickReviewCheckIn
    /// Printer settings → Print head dead zone.
    case deadZoneSettings
    /// Name & Look → Logo lab, with a sample thin purple script logo.
    case logoLab
    /// Review with its QR code, uploaded by the fake uploader.
    case reviewQRCode
    /// Device & tools → QR code sharing, with a placeholder token saved.
    case qrSharing
    /// Operator Mode → Printer → Print a photo crop editor with a sample photo.
    case manualPhotoPrint

    /// Opens the app in Remote role (`RemoteModel.applyScreenPreview`).
    var isRemote: Bool {
        switch self {
        case .remoteBooths, .remoteDashboard, .remoteLost: return true
        case .remoteGallery, .remoteGalleryLocked, .remoteGalleryViewer, .remoteEventSetup, .remoteLive: return true
        default: return false
        }
    }
}

/// The timeouts `-shortTimeouts` uses in the test sandbox, for tests that wait them out. The booth keeps the
/// defaults: `KioskRouter.operatorIdleTimeout`, `SessionFlow.Timings()`, `AttractRecentsModel.Timings()`.
enum ShortTimeouts {
    /// Operator Mode left alone closes after this, the last `KioskRouter.idleWarning` counting down (booth: 120 s).
    static let operatorIdle = Duration.seconds(20)

    /// Review and Thank you time out quickly; the guest hold limit too, so a walked-away guest moves on.
    static var sessionFlow: SessionFlow.Timings {
        var timings = SessionFlow.Timings()
        timings.reviewOverride = .seconds(3)
        timings.reviewTouchWait = .seconds(3)
        timings.reviewAfterShare = .seconds(3)
        timings.reviewHoldCap = .seconds(15)
        timings.guestHoldLimit = .seconds(10)
        timings.choice = .seconds(5)
        timings.thankYou = .seconds(1)
        return timings
    }

    /// The showcase starts after 10 s without a touch (booth: 60 s).
    static var attractRecents: AttractRecentsModel.Timings {
        var timings = AttractRecentsModel.Timings()
        timings.idleBeforeShowcase = .seconds(10)
        return timings
    }
}

@MainActor
extension KioskLaunch {
    /// The router's Operator idle timeout for this launch.
    static var operatorIdleTimeout: Duration { shortTimeouts ? ShortTimeouts.operatorIdle : KioskRouter.operatorIdleTimeout }
    /// The guest flow's timings for this launch.
    static var sessionTimings: SessionFlow.Timings { shortTimeouts ? ShortTimeouts.sessionFlow : SessionFlow.Timings() }
    /// The Attract Screen's recents and showcase timings for this launch.
    static var attractRecentsTimings: AttractRecentsModel.Timings { shortTimeouts ? ShortTimeouts.attractRecents : AttractRecentsModel.Timings() }
}
