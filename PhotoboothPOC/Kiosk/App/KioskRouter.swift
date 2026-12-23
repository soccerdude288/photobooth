import Foundation
import Observation

/// Operator Mode's pages: the Event card, then the sidebar's groups (`OperatorGroup`).
enum OperatorSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    /// The sidebar's Event card: every Event, export and clean-up.
    case events
    case status, gallery, testSession
    case startScreen, nameAndLook, layouts, session, printing
    case camera, printer, remote, device

    var id: Self { self }

    var title: String {
        switch self {
        case .events: return "Events"
        case .status: return "Status"
        case .gallery: return "Gallery"
        case .testSession: return "Test Session"
        case .startScreen: return "Start screen"
        case .nameAndLook: return "Name & Look"
        case .layouts: return "Layouts & Overlay"
        case .session: return "Session"
        case .printing: return "Printing & saving"
        case .camera: return "Camera"
        case .printer: return "Printer"
        case .remote: return "Remote"
        case .device: return "Device & tools"
        }
    }

    var systemImage: String {
        switch self {
        case .events: return "calendar"
        case .status: return "gauge.with.dots.needle.33percent"
        case .gallery: return "photo.on.rectangle"
        case .testSession: return "checkmark.seal"
        case .startScreen: return "hand.tap"
        case .nameAndLook: return "paintpalette"
        case .layouts: return "rectangle.3.group"
        case .session: return "timer"
        case .printing: return "square.and.arrow.down"
        case .camera: return "camera.aperture"
        case .printer: return "printer"
        case .remote: return "iphone.radiowaves.left.and.right"
        case .device: return "gearshape"
        }
    }
}

/// The sidebar's groups: what a change on their pages affects.
enum OperatorGroup: String, CaseIterable, Identifiable, Sendable {
    case live, event, booth

    var id: Self { self }

    var title: String {
        switch self {
        case .live: return "Live"
        case .event: return "This Event"
        case .booth: return "This booth"
        }
    }

    var sections: [OperatorSection] {
        switch self {
        case .live: return [.status, .gallery, .testSession]
        case .event: return [.startScreen, .nameAndLook, .layouts, .session, .printing]
        case .booth: return [.camera, .printer, .remote, .device]
        }
    }
}

/// Guest screens ⇄ PIN ⇄ Operator Mode, and first-time setup before any of them.
@Observable
@MainActor
final class KioskRouter {
    enum Mode: Hashable, Sendable {
        /// Guest screens (SessionFlow drives which one).
        case guest
        /// PIN pad over the blurred guest layer.
        case operatorPin
        /// Operator Mode (replaces the guest layer).
        case operatorMode
        /// First-time setup (replaces the guest layer). No idle timeout: the Operator is reading.
        case onboarding

        /// Screens for the Operator, laid out as forms: portrait on a phone (`OrientationPolicy`).
        var isOperatorFacing: Bool { self == .operatorMode || self == .onboarding }
    }

    private(set) var mode: Mode = .guest
    /// The Operator Mode sidebar selection. Nil is the landing: a regular-width split view shows
    /// Status, a collapsed (compact-width) one shows the section list.
    var operatorSection: OperatorSection?
    /// Wrong PIN attempts since the pad opened (for a shake / message).
    private(set) var failedPINAttempts = 0
    /// Seconds until Operator Mode closes, during the last `idleWarning` of its idle timeout; nil otherwise.
    private(set) var idleWarningSecondsLeft: Int?

    @ObservationIgnored private let flow: SessionFlow
    @ObservationIgnored private let store: EventStore
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var idleTimer: Task<Void, Never>?
    @ObservationIgnored private var idleHolds = 0
    /// Idle time before Operator Mode closes: `operatorIdleTimeout`, shorter only in a test (`-shortTimeouts`).
    @ObservationIgnored private let operatorIdle: Duration

    /// Idle time before the PIN pad cancels (nobody has unlocked anything yet).
    static let pinIdleTimeout = Duration.seconds(20)
    /// Idle time before Operator Mode (and a replayed guide) closes, warning included.
    nonisolated static let operatorIdleTimeout = Duration.seconds(120)
    /// The last stretch of `operatorIdleTimeout`, spent showing "Closing Operator Mode in N s".
    static let idleWarning = Duration.seconds(10)

    init(flow: SessionFlow, store: EventStore, clock: any Clock<Duration> = ContinuousClock(),
         operatorIdleTimeout: Duration = KioskRouter.operatorIdleTimeout) {
        self.flow = flow
        self.store = store
        self.clock = clock
        self.operatorIdle = max(operatorIdleTimeout, Self.idleWarning)
    }

    /// The Operator held the Status Light for `OperatorEntryHold.duration`.
    func requestOperatorMode() {
        guard mode == .guest else { return }
        // Holding the light is what the one-time hint teaches; once done, it's learned.
        store.operatorHoldHintPending = false
        // A Session never runs on behind the blurred PIN pad: opening it cancels the Session
        // (a guest on Review still gets their Print).
        if flow.activeSession != nil || flow.screen == .photoChoice || flow.screen == .gifChoice { flow.cancelSession() }
        failedPINAttempts = 0
        mode = .operatorPin
        noteActivity()
    }

    /// Checks a PIN. On success opens Operator Mode (abandoning any guest Session).
    @discardableResult
    func submitPIN(_ pin: String) -> Bool {
        guard mode == .operatorPin else { return false }
        guard pin == store.operatorPIN else {
            failedPINAttempts += 1
            noteActivity()
            return false
        }
        openOperatorMode()
        return true
    }

    /// Cancel on the PIN pad (or its 20 s idle timeout): back to the guest screens.
    func cancelPIN() {
        guard mode == .operatorPin else { return }
        stopIdleTimer()
        idleHolds = 0
        mode = .guest
    }

    /// Opens Operator Mode without a PIN (used after `submitPIN` and by `-screen`), on the landing
    /// or on one section.
    func openOperatorMode(_ section: OperatorSection? = nil) {
        flow.cancelSession()
        operatorSection = section
        mode = .operatorMode
        noteActivity()
    }

    /// `-idleWarning` previews: shows the warning banner without waiting 110 s (a touch dismisses it).
    func previewIdleWarning() {
        guard mode == .operatorMode else { return }
        idleWarningSecondsLeft = 7
    }

    /// Test Session: leaves Operator Mode and runs a Session marked as a test (kept out of the
    /// gallery). Afterwards the booth is back on the Attract Screen.
    func startTestSession(_ kind: SessionKind = .photo) {
        exitOperatorMode()
        switch kind {
        case .photo: flow.startPhoto(isTest: true)
        case .gif: flow.chooseGif(.stopMotion, isTest: true)
        case .guestbook: flow.startGuestbook(isTest: true)
        }
    }

    // MARK: - First-time setup

    /// The guide was opened again from Operator Mode, so it keeps Operator Mode's idle timeout:
    /// the PIN pad has been passed, and a guest mustn't find the settings left open.
    private(set) var isReplayingOnboarding = false

    /// Shows first-time setup: at launch on a new device (no timeout; nothing is protected yet),
    /// or again from Operator Mode (with its timeout).
    func startOnboarding() {
        let replay = mode == .operatorMode
        stopIdleTimer()
        idleHolds = 0
        flow.cancelSession()
        operatorSection = nil
        isReplayingOnboarding = replay
        mode = .onboarding
        if replay { noteActivity() }
    }

    /// Setup finished or skipped: remember it, point the Operator at the Status Light once, and
    /// open the booth on the Attract Screen.
    func finishOnboarding() {
        guard mode == .onboarding else { return }
        stopIdleTimer()
        idleHolds = 0
        isReplayingOnboarding = false
        store.release(.booth)
        store.onboardingCompleted = true
        store.operatorHoldHintPending = true
        mode = .guest
    }

    /// Screens the idle timeout guards.
    private var hasIdleTimeout: Bool {
        mode == .operatorPin || mode == .operatorMode || (mode == .onboarding && isReplayingOnboarding)
    }

    private func stopIdleTimer() {
        idleTimer?.cancel()
        idleTimer = nil
        idleWarningSecondsLeft = nil
    }

    /// Resets the idle timeout (and dismisses its warning) on an Operator touch. The PIN pad cancels
    /// after 20 s; Operator Mode closes after 2 minutes, counting down the last 10 s.
    func noteActivity() {
        guard hasIdleTimeout, idleHolds == 0 else { return }
        stopIdleTimer()
        let pad = mode == .operatorPin
        idleTimer = Task { [weak self, clock, operatorIdle] in
            do {
                if pad {
                    try await clock.sleep(for: Self.pinIdleTimeout)
                } else {
                    try await clock.sleep(for: operatorIdle - Self.idleWarning)
                    var left = Int(Self.idleWarning.components.seconds)
                    while left > 0 {
                        guard let self, !Task.isCancelled else { return }
                        self.idleWarningSecondsLeft = left
                        try await clock.sleep(for: .seconds(1))
                        left -= 1
                    }
                }
            } catch { return }
            guard let self, !Task.isCancelled else { return }
            if self.mode == .operatorPin { self.cancelPIN() }
            else if self.mode == .operatorMode || self.mode == .onboarding { self.exitOperatorMode() }
        }
    }

    /// System sheets and the software keyboard receive touches outside the Operator view.
    /// Nested presentations each keep a hold until the last one closes.
    func beginIdleHold() {
        guard hasIdleTimeout, mode != .operatorPin else { return }
        idleHolds += 1
        stopIdleTimer()
    }

    func endIdleHold() {
        guard idleHolds > 0 else { return }
        idleHolds -= 1
        if idleHolds == 0 { noteActivity() }
    }

    /// "Back to booth" (or the idle timeout, also from a replayed guide): returns to the Attract Screen.
    /// A Protected Event locks again, unless a Remote holds its own unlock.
    func exitOperatorMode() {
        store.release(.booth)
        stopIdleTimer()
        idleHolds = 0
        isReplayingOnboarding = false
        flow.cancelSession()
        operatorSection = nil
        mode = .guest
    }
}
