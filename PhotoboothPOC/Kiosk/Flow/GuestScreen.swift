import Foundation

/// The guest screen on display. `SessionFlow.screen` drives `KioskRootView`'s switch.
/// Shot numbers are 1-based.
enum GuestScreen: Hashable, Sendable {
    /// Idle between Sessions.
    case attract
    case photoChoice
    case gifChoice
    case gifCountdown(remaining: Int)
    case gifCapture(frame: Int, total: Int)
    case gifReview
    /// Counting down to Shot `shot`; `remaining` seconds left (never 0: the Shot fires at 0).
    /// Total for the ring: `SessionFlow.countdownTotal`.
    case countdown(shot: Int, remaining: Int)
    /// The flash / frozen moment after Shot `shot` fired (~1 s).
    case shotMoment(shot: Int)
    /// Waiting for the last Shot and rendering the Composite.
    case makingPrint
    /// The Composite, "Printing now" (`SessionFlow.reviewDuration`, from `Event.reviewSeconds`).
    case review
    /// Guestbook 3-2-1 before recording.
    case getReady(remaining: Int)
    /// Recording a Guestbook Message; `elapsed` whole seconds so far (0..<limit).
    /// Time left: `SessionFlow.recordingSecondsLeft`.
    case recording(elapsed: Int)
    /// Replaying the Guestbook Message (`SessionFlow.currentGuestbookMessage`).
    case playback
    /// End of every Session (~3 s).
    case thankYou
    /// The Main Camera dropped mid-Session; waiting up to ~30 s for it.
    case hangOn
    /// No camera at all; guests can't start a Session.
    case breather
    /// A Nonstop Single's photo with Again and Done (~6 s, `SessionFlow.Timings.quickReview`). It is
    /// already saved; Again chains the next Single.
    case quickReview

    /// A stable name for logs, accessibility identifiers and `-screen`.
    var name: String {
        switch self {
        case .attract: return "attract"
        case .photoChoice: return "photoChoice"
        case .gifChoice: return "gifChoice"
        case .gifCountdown: return "gifCountdown"
        case .gifCapture: return "gifCapture"
        case .gifReview: return "gifReview"
        case .countdown: return "countdown"
        case .shotMoment: return "shotMoment"
        case .makingPrint: return "makingPrint"
        case .review: return "review"
        case .getReady: return "getReady"
        case .recording: return "recording"
        case .playback: return "playback"
        case .thankYou: return "thankYou"
        case .hangOn: return "hangOn"
        case .breather: return "breather"
        case .quickReview: return "quickReview"
        }
    }
}
