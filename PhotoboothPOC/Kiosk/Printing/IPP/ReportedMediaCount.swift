import Foundation

/// The prints left on the media, as the printer's driver reports it through a CUPS queue.
///
/// Gutenprint's dye-sub backend (the DNP driver on the Pi) asks the
/// printer for its media count before and after each job, and when CUPS hands it a `ReportLevels`
/// command (`IPPClient.reportLevels`). It reports the count as a marker: `marker-levels` is a
/// percentage of the roll, and `marker-message` carries the exact count, "400 native prints remaining
/// on 4x6 media". CUPS keeps the last report and returns it in Get-Printer-Attributes, with
/// `marker-change-time` set when it arrived.
///
/// UNVERIFIED (needs the DS40): the message's exact wording for the DS40 on the
/// Pi's Gutenprint, and whether the queue's PPD takes `ReportLevels`.
struct ReportedMediaCount: Equatable, Sendable {
    let remaining: Int
    /// Changes whenever CUPS records a new report, so a reading taken before the Operator reloaded media
    /// isn't taken again afterwards.
    let stamp: String

    static func read(from reply: IPPMessage) -> ReportedMediaCount? {
        let messages = reply.values("marker-message").compactMap(\.text)
        guard let remaining = messages.lazy.compactMap(count(in:)).first else { return nil }
        let changed = reply.values("marker-change-time").first?.int ?? 0
        return ReportedMediaCount(remaining: remaining, stamp: "\(changed):\(remaining)")
    }

    /// "700 native prints remaining on 4x6 media" → 700. Gutenprint's other messages ("Unknown remaining
    /// prints…", "One or more remaining prints…", "Unable to query…") carry no count.
    static func count(in message: String) -> Int? {
        guard let pattern = try? Regex(#"(\d+)\s+(?:native\s+)?prints?\s+remaining"#).ignoresCase(),
              let match = message.firstMatch(of: pattern), let digits = match.output[1].substring else { return nil }
        return Int(digits)
    }
}
