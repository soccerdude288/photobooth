import Observation
import SwiftUI

// The kiosk talks to hardware only through these protocols. Each has a Fake* implementation
// (simulator, `-fakeDevices`, tests) and a real adapter. All are main-actor classes that are
// `@Observable`, so SwiftUI views and `DeviceHealth` update when their properties change.

// MARK: - Main Camera

enum CameraConnection: String, Codable, Hashable, Sendable {
    /// Ready to take Shots.
    case connected
    /// Plugged in but not ready yet (opening a session, handshaking).
    case reconnecting
    /// No Main Camera.
    case gone
}

/// The Sony A7 III that takes Shots.
@MainActor
protocol MainCamera: AnyObject, Observable {
    var connection: CameraConnection { get }
    /// Model name for Operator Mode (never shown to guests).
    var displayName: String? { get }
    /// 0–100, nil when unknown.
    var batteryPercent: Int? { get }
    /// Shots left on the memory card, nil when unknown.
    var cardShotsRemaining: Int? { get }
    var isOverheating: Bool { get }
    /// Exposure mode on the camera's dial, nil when unknown.
    var dialMode: DialMode? { get }
    /// Whether the camera also saves each Shot to its memory card (Still Img Save Dest at
    /// PC+Camera), nil when unknown.
    var savesToCard: Bool? { get }
    /// Whether the camera's drive mode is Single, nil when unknown (or not a Sony). Anything else
    /// (continuous, self-timer) fires several frames or a late one for one press.
    var singleShotDrive: Bool? { get }
    /// The focus mode on the camera's body ("AF-C", "AF-S", …), nil when unknown or not applicable
    /// (the Fallback Camera).
    var focusModeName: String? { get }
    /// True when this camera is the device's front camera standing in for the Main Camera.
    var isFallbackCamera: Bool { get }
    /// How long before the countdown ends to begin a Shot, accounting for shutter lag.
    var shutterLead: Duration { get }
    /// From the full-press (S2) going out to the exposure: the flash shows this long after the
    /// moment `shutterPressed(within:)` reports (`ShutterTiming`).
    var shutterReleaseDelay: Duration { get }

    /// Fires the shutter and returns the downloaded Shot (unmirrored). Throws if the camera is
    /// not connected, drops mid-Shot, or no image arrives.
    func takeShot() async throws -> Shot
    /// Starts focusing ahead of the next `takeShot()` (a held half-press on the Sony), so the
    /// countdown's last seconds are spent focusing and the Shot fires without a focus wait.
    func prepareShot()
    /// Stops a `prepareShot()` without taking a Shot.
    func cancelPreparedShot()
    /// Focuses again while prepared (for a focus mode that locks when focusing starts).
    func refocus()
    /// Waits for the camera to send the full-press (S2) of the Shot being started, and returns how
    /// long after this call it went out. Call it right after starting `takeShot()`, in the same
    /// main-actor turn: only a press sent after the call counts, so a Shot never gets the previous
    /// Shot's moment. Nil on timeout, on disconnect, when cancelled, and at once for a camera that
    /// doesn't report it (the Fallback Camera keeps today's timing).
    func shutterPressed(within timeout: Duration) async -> Duration?
    /// Applies the Event's Camera Profile, one setting at a time.
    func apply(_ profile: CameraProfile) async
}

extension MainCamera {
    var singleShotDrive: Bool? { nil }
    var focusModeName: String? { nil }
    var isFallbackCamera: Bool { false }
    var shutterLead: Duration { .zero }
    var shutterReleaseDelay: Duration { .zero }
    func prepareShot() {}
    func cancelPreparedShot() {}
    func refocus() {}
    func shutterPressed(within timeout: Duration) async -> Duration? { nil }
}

// MARK: - Preview

enum PreviewSourceKind: String, Codable, Hashable, Sendable {
    /// The Capture Card's HDMI feed (preferred, 1080p).
    case captureCard
    /// The Main Camera's USB live view (when the Capture Card is down).
    case usbLiveView
    /// The device's front camera (Fallback Camera).
    case fallbackCamera
    /// Nothing to show.
    case none
}

/// The live preview behind the guest screens.
///
/// **Mirroring:** the view a source returns is already mirrored like a selfie camera and fills
/// its frame (aspect fill, clipped). Screens must not mirror it again. Shots, Composites and
/// Prints are never mirrored.
///
/// **One instance on screen:** the real source wraps a single `AVCaptureSession`; keep at most
/// one preview view on screen at a time (use `LivePreviewLayer` once, blur the guest layer for
/// overlays like the PIN pad instead of adding a second preview).
@MainActor
protocol PreviewSource: AnyObject, Observable {
    var activeSource: PreviewSourceKind { get }
    /// Whether the Capture Card is plugged in with a signal. When false, Guestbook Sessions are
    /// unavailable and the preview falls back to USB live view.
    var isCaptureCardConnected: Bool { get }
    /// A fresh view showing the live preview, mirrored, filling its frame.
    func makeView() -> AnyView
    /// What the preview shows, for the frame mask on Countdown. Nil when it shows nothing.
    var framing: PreviewFraming? { get }
}

// MARK: - Guestbook recorder

/// Records Guestbook Messages with microphone audio.
@MainActor
protocol GuestbookRecorder: AnyObject, Observable {
    /// Whether a Guestbook Session can run right now.
    var isAvailable: Bool { get }
    var isRecording: Bool { get }
    /// Starts recording to a temporary file.
    func start() async throws
    /// Stops and returns the finished message (file in a temporary location; the flow moves it
    /// into the Event with `EventStore.importGuestbookMessage`).
    func stop() async throws -> GuestbookMessage
    /// Gets the camera ready before Get ready (the front camera starts here; the Capture Card is always running).
    func prepare() async throws
    /// Releases what `prepare()` took. Safe to call more than once, and while still recording (the take is discarded).
    func finishSession()
    /// The last Message recorded no sound (Status warns); false until a recorder can tell.
    var lastMessageSilent: Bool { get }
}

extension GuestbookRecorder {
    func prepare() async throws {}
    func finishSession() {}
    var lastMessageSilent: Bool { false }
}

/// A recorder with a camera of its own, whose preview the guest sees while it is prepared.
@MainActor
protocol PreviewingGuestbookRecorder: GuestbookRecorder {
    /// Between `prepare()` and `finishSession()`: Get ready and Recording show `makePreviewView()`.
    var isPrepared: Bool { get }
    /// Mirrored like a selfie camera, per the `PreviewSource` contract.
    func makePreviewView() -> AnyView
}

// MARK: - Printer

enum PrinterStatus: String, Codable, Hashable, Sendable {
    case ready, offline, outOfPaper, outOfInk

    var displayName: String {
        switch self {
        case .ready: return "Ready"
        case .offline: return "Offline"
        case .outOfPaper: return "Out of paper"
        case .outOfInk: return "Out of ink"
        }
    }
}

/// The booth's printer: the DNP DS40 (4×6, about 13 s per Print, a 400-sheet roll) behind a CUPS print server over IPP,
/// another IPP printer or queue, or any AirPrint printer (`BoothPrinter`).
@MainActor
protocol PhotoPrinter: AnyObject, Observable {
    var status: PrinterStatus { get }
    /// Sheets left on the roll, nil when the printer can't tell.
    var paperRemaining: Int? { get }
    /// Roll size (400 for the DS40), set in Printer settings.
    var paperCapacity: Int { get set }
    /// Ink left, 0...1, nil when unknown.
    var inkRemaining: Double? { get }
    /// Prints `copies` copies and returns when the printer has finished them. Throws if the
    /// printer can't print; the Print Queue keeps the job and retries.
    /// Note: conforming types must call `Swift.print(...)` for console logging.
    func print(_ composite: Composite, copies: Int) async throws
    /// Prints one sheet. `accepted` runs as soon as the printer has taken the job, before waiting
    /// on it, so the Print Queue can save it. Throws while the outcome is still unknown.
    func printSheet(_ composite: Composite,
                    accepted: @MainActor (AcceptedPrintJob) -> Void) async throws -> AcceptedJobOutcome
    /// Asks about a sheet accepted earlier and waits while the printer still has it.
    /// Throws while the printer can't be asked; the job must not be sent again then.
    func resume(_ job: AcceptedPrintJob) async throws -> AcceptedJobOutcome
    /// Operator reloaded the paper cassette; reset the app-side count to capacity.
    func paperReloaded()
    /// A printer host is set. Printers that can't be unconfigured say yes.
    var isConfigured: Bool { get }
    /// The printer has answered (or failed to answer) a status poll since launch. Until then `status`
    /// is a guess, and the booth doesn't treat it as "not ready" (`PrintDecision`).
    var hasReportedStatus: Bool { get }
    /// Paper sizes this printer advertises (ready first, then supported). Always non-empty;
    /// defaults to `[.fourBySix]` before the printer reports its media.
    var availablePaperSizes: [PrintPaperSize] { get }
}

extension PhotoPrinter {
    var isConfigured: Bool { true }
    var hasReportedStatus: Bool { true }
    var availablePaperSizes: [PrintPaperSize] { [.fourBySix] }

    /// Printers that can't name their jobs finish the sheet inside `print`.
    func printSheet(_ composite: Composite,
                    accepted: @MainActor (AcceptedPrintJob) -> Void) async throws -> AcceptedJobOutcome {
        try await print(composite, copies: 1)
        return .completed
    }

    func resume(_ job: AcceptedPrintJob) async throws -> AcceptedJobOutcome { .unknown }
}

/// A sheet the printer has accepted (an IPP job id). Saved with its Print so a lost poll or a
/// relaunch asks the printer about it instead of printing it twice.
struct AcceptedPrintJob: Codable, Hashable, Sendable {
    let id: Int
    /// The printer that accepted it; no other printer can answer for it.
    let printerURI: String
    /// Unique per sheet, so a job id reused after a printer restart isn't taken for this one.
    let name: String
    let acceptedAt: Date
}

/// How an accepted sheet ended.
enum AcceptedJobOutcome: Equatable, Sendable {
    case completed
    /// Cancelled or aborted at the printer without a sheet; sending it again is safe.
    case ended(reason: String)
    /// The printer has no record of it (restarted or replaced). It may or may not have printed.
    case unknown
}
