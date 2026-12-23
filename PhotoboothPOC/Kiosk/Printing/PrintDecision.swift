import Foundation

/// Whether a Photo Session's Composite is printed, or the Session goes digital-only.
/// A pure function of what the booth knows about the printer.
enum PrintDecision: Equatable, Sendable {
    case print
    case digital

    /// - `printingEnabled`: the Event prints. Off is never a Print.
    /// - `printerConfigured`: a printer host is set. Printing on with none set is digital.
    /// - `status`: `offline`, `outOfPaper` and `outOfInk` are not ready. A low-paper warning is not a
    ///   status: the printer is still `ready`, so it queues.
    /// - `hasReported`: the printer has answered a poll (or failed one) since launch. `IPPPhotoPrinter`
    ///   starts `.offline`, so until it has reported the booth queues as before.
    /// - `queuePaused`: the Operator paused the Print Queue on purpose, so Prints still queue and wait.
    static func decide(printingEnabled: Bool, printerConfigured: Bool, status: PrinterStatus,
                       hasReported: Bool, queuePaused: Bool) -> PrintDecision {
        guard printingEnabled, printerConfigured else { return .digital }
        if queuePaused || !hasReported { return .print }
        return status == .ready ? .print : .digital
    }

    /// The Remote's status line when the printer isn't ready and Sessions are digital-only.
    static let remoteStatusLine = "Printer not ready — Sessions are digital-only"

    /// The printer reasons `StatusRules` raises, by their text.
    private static let printerStatusReasons: Set<String> = [
        "Printer is offline", "Printer is out of paper", "Printer is out of ink",
    ]

    /// The reasons the Remote shows. A printer-not-ready reason reads "Printer not ready — Sessions are
    /// digital-only" when `health` says the booth would go digital; its level (the Status Light) is
    /// untouched. Derived from the fields the Remote already gets, so the protocol version stays. A
    /// booth that hasn't heard from its printer yet looks the same here, for the one poll that lasts.
    static func remoteReasons(_ reasons: [StatusReason], health: DeviceHealth, printingEnabled: Bool) -> [StatusReason] {
        let decision = decide(printingEnabled: printingEnabled, printerConfigured: true, status: health.printerStatus,
                              hasReported: true, queuePaused: health.printQueuePaused)
        guard decision == .digital else { return reasons }
        return reasons.map {
            printerStatusReasons.contains($0.message) ? StatusReason(level: $0.level, message: remoteStatusLine) : $0
        }
    }
}
