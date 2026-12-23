import Foundation

/// The Remote dashboard's rules, apart from its views: how fresh the booth's state is, when to
/// alert, which actions are open and how the booth's activity reads.
enum RemoteDashboard {
    /// How far to trust what's on screen. Measured from when this phone last heard from the booth,
    /// never from the booth's own clock, which may differ.
    enum Freshness: Equatable, Sendable {
        /// Heard from the booth in the last `staleAfter`.
        case fresh
        /// "Updated n s ago".
        case stale(seconds: Int)
        /// "Lost the booth", with why. The link keeps trying unless the problem is final.
        case lost(BoothLink.Problem)
    }

    static let staleAfter: TimeInterval = 3
    static let lostAfter: TimeInterval = 10

    static func freshness(phase: BoothLink.Phase, lastMessageAt: Date?, now: Date) -> Freshness {
        var problem: BoothLink.Problem?
        if case .waiting(let waiting) = phase { problem = waiting }
        if let problem, problem.isFinal { return .lost(problem) }
        guard let lastMessageAt else { return .lost(problem ?? .noAnswer) }
        let age = now.timeIntervalSince(lastMessageAt)
        if age >= lostAfter { return .lost(problem ?? .noAnswer) }
        if age >= staleAfter { return .stale(seconds: Int(age)) }
        return .fresh
    }

    /// Actions go to the booth only over a live link.
    static func isConnected(phase: BoothLink.Phase, freshness: Freshness) -> Bool {
        if case .lost = freshness { return false }
        return phase == .connected
    }

    /// The haptic and sound: only a change into red, not the first snapshot or a reconnect that's
    /// still red.
    static func turnedRed(from old: StatusLevel?, to new: StatusLevel?) -> Bool {
        guard let old, let new else { return false }
        return old != .red && new == .red
    }

    /// Why Start Session and Test Session are off right now; nil when the booth would accept them.
    /// The booth still decides.
    static func sessionBlocker(_ snapshot: BoothSnapshot, connected: Bool) -> String? {
        guard connected else { return "Not connected to the booth" }
        return snapshot.sessionBlocker?.message
    }

    /// Why Finish Session is off right now; nil when the booth would accept it. The booth still decides.
    static func finishBlocker(_ snapshot: BoothSnapshot, connected: Bool) -> String? {
        guard connected else { return "Not connected to the booth" }
        guard snapshot.finishAction != nil else { return (snapshot.finishBlocker ?? .noSession).message }
        return nil
    }

    /// The Finish Session confirmation: its button and what will happen at the booth.
    struct FinishConfirmation: Equatable {
        var button: String
        var message: String
        var isDestructive: Bool
        /// Only a Cancel (it throws the Session away) asks first; the other actions send at once.
        var asksFirst: Bool { isDestructive }
    }

    /// The Finish button's label: what one tap does. Before Review it is Cancel Session (and asks first);
    /// otherwise the booth saves as for Done and lands on the Attract Screen with no Thank you.
    static func finishButtonTitle(_ snapshot: BoothSnapshot) -> String {
        guard let confirmation = finishConfirmation(snapshot) else { return "Finish Session" }
        return confirmation.asksFirst ? confirmation.button : "Finish → Attract"
    }

    static func finishConfirmation(_ snapshot: BoothSnapshot) -> FinishConfirmation? {
        guard let action = snapshot.finishAction else { return nil }
        let kept: String
        switch snapshot.now.session {
        case .gif: kept = "The GIF is kept"
        default:
            // Nonstop never prints, even at an Event that does; one that prints on request doesn't on Done.
            let prints = snapshot.printingEnabled && snapshot.now.shownPreset?.neverPrints != true
                && snapshot.printsOnRequest != true
            kept = prints ? "The photo is saved and sent to print" : "The photo is saved"
        }
        switch action {
        case .done:
            return .init(button: "Finish → Attract", message: "\(kept), as if the guest tapped Done. The booth skips Thank you.", isDestructive: false)
        case .closeShareThenDone:
            return .init(button: "Finish → Attract",
                         message: "The guest's share screen closes. \(kept), as if they tapped Done. The booth skips Thank you.", isDestructive: false)
        case .keepMessage:
            return .init(button: "Finish → Attract", message: "The Message is kept, as if the guest tapped Done. The booth skips Thank you.", isDestructive: false)
        case .cancel:
            return .init(button: "Cancel Session",
                         message: "Nothing is saved or printed, as if the guest tapped Start over.", isDestructive: true)
        case .skipThankYou:
            return .init(button: "Finish → Attract", message: "The booth goes straight back to the Attract Screen.", isDestructive: false)
        }
    }

    /// What the result line says after the booth replies (nil: no reply).
    static func outcome(of command: RemoteCommand, _ result: RemoteResult?) -> String {
        switch result {
        case .ok: return done(command)
        case .deleted(let left):
            return left == 0 ? "Removed everywhere" : "Removed. Photos copies wait for a tap at the booth"
        case .shareLink: return "QR code ready"
        case .refused(let refusal): return "Refused: \(refusal.message)"
        case nil: return "No answer from the booth. Check the dashboard before trying again."
        }
    }

    /// "ok", "deleted:<Photos copies left>", "refused:<code>" or "noAnswer", for UI tests.
    static func outcomeValue(_ result: RemoteResult?) -> String {
        switch result {
        case .ok: return "ok"
        case .deleted(let left): return "deleted:\(left)"
        case .shareLink: return "shareLink"
        case .refused(let refusal): return "refused:\(refusal.code)"
        case nil: return "noAnswer"
        }
    }

    private static func done(_ command: RemoteCommand) -> String {
        switch command {
        case .startSession(let preset): return "Started a \(preset.displayName) Session"
        case .startTestSession(let kind): return "Started a \(kind.remoteTitle) Test Session"
        case .pauseQueue: return "Printing paused"
        case .resumeQueue: return "Printing resumed"
        case .retryPrint: return "Retrying the Print"
        case .cancelPrint: return "Print cancelled"
        case .cancelPrints(let ids): return ids.count == 1 ? "Print cancelled" : "\(ids.count) Prints cancelled"
        case .clearQueue: return "Waiting Prints cleared"
        case .finishSession: return "Session finished"
        case .reprint(_, let copies): return "Sent \(copies) \(copies == 1 ? "copy" : "copies") to the Print Queue"
        case .deleteEverywhere: return "Removed everywhere"
        case .unlockEvent: return "Unlocked"
        case .armScare: return "Armed: the next photo Session gets a scare"
        case .disarmScare: return "Disarmed"
        case .updateEventSetup: return "Event setup saved"
        case .takePhoto: return "Taking a photo: \(RemoteLive.takePhotoCountdown) s countdown at the booth"
        case .uploadForQRCode: return "QR code ready"
        }
    }

    // MARK: - Scare the next one

    /// The jump scare's row: hidden when the booth predates it or the Event has the scare Off.
    struct ScareRow: Equatable {
        var armed: Bool
        /// Why the button is off; nil when the booth would accept.
        var blocker: String?
    }

    static func scareRow(_ snapshot: BoothSnapshot, connected: Bool) -> ScareRow? {
        guard let armed = snapshot.scareArmed else { return nil }
        if snapshot.scareBlocker?.kind == .scareOff, !armed { return nil }
        return ScareRow(armed: armed, blocker: connected ? snapshot.scareBlocker?.message : notConnected)
    }

    static let notConnected = "Not connected to the booth"

    // MARK: - Now

    /// What the booth is doing, in a line.
    static func now(_ snapshot: BoothSnapshot) -> String {
        switch snapshot.mode {
        case .operatorMode: return "Operator Mode is open at the booth"
        case .pinPad: return "Someone is entering the PIN at the booth"
        case .setup: return "The setup guide is open at the booth"
        case .guest: break
        }
        let now = snapshot.now
        switch now.screen {
        case "attract": return "Attract Screen · waiting for guests"
        case "breather": return "Breather · no camera available"
        case "hangOn": return "Hang on · the camera is reconnecting"
        default: break
        }
        var what = now.shownPreset?.displayName ?? now.session?.remoteTitle ?? "Session"
        // A chain's item: "Nonstop singles, photo 3".
        if let item = now.chainItem { what += ", \(now.shownPreset == .nonstop ? "photo" : "item") \(item)" }
        var parts = [now.isTest ? "Test Session · \(what)" : what, screenTitle(now.screen)]
        if now.shot > 0, now.chainItem == nil, now.screen == "countdown" || now.screen == "shotMoment" { parts.append("Shot \(now.shot)") }
        return parts.joined(separator: " · ")
    }

    private static func screenTitle(_ name: String) -> String {
        switch name {
        case "photoChoice": return "Choosing photo or GIF"
        case "gifChoice": return "Choosing a GIF"
        case "countdown", "gifCountdown": return "Countdown"
        case "shotMoment": return "Taking a Shot"
        case "gifCapture": return "Recording the GIF"
        case "makingPrint": return "Making the Print"
        case "review", "gifReview": return "Review"
        case "quickReview": return "Quick review"
        case "getReady": return "Get ready"
        case "recording": return "Recording a message"
        case "playback": return "Playing the message back"
        case "thankYou": return "Thank you"
        default: return name
        }
    }

    // MARK: - Print Queue

    /// "2nd in line · about 2 min".
    static func placeInLine(_ row: BoothSnapshot.PrintRow) -> String? {
        guard row.status == .waiting, let position = row.position else { return nil }
        var parts = ["#\(position) in line"]
        if let wait = row.estimatedWaitSeconds { parts.append(wait < 60 ? "under a minute" : "about \((wait + 30) / 60) min") }
        return parts.joined(separator: " · ")
    }
}

extension SessionKind {
    /// Test Session titles, as Operator Mode names them.
    var remoteTitle: String {
        switch self {
        case .photo: return "Photo"
        case .gif: return "GIF"
        case .guestbook: return "Guestbook"
        }
    }

    /// The Remote's Test Session tile icons.
    var remoteSymbol: String {
        switch self {
        case .photo: return "camera"
        case .gif: return "arrow.left.arrow.right"
        case .guestbook: return "video"
        }
    }
}

extension Print.Status {
    /// How the Operator's Print Queue describes a Print. `sentToPrinter`: the printer accepted a
    /// sheet that isn't confirmed yet; it's checked, not resent.
    func operatorText(sentToPrinter sent: Bool) -> String {
        switch self {
        case .printing: "Printing"
        case .waiting: sent ? "Sent · checking with the printer" : "Waiting"
        case .failed(let reason): sent ? "Failed · \(reason) · Retry checks the printer first" : "Failed · \(reason)"
        case .done: "Done"
        }
    }
}
