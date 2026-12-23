import Foundation

/// What the booth assumes about its printer before the printer says anything: how much media a
/// fresh roll holds, how long a sheet takes, and when to warn that it's running out. The booth's
/// printer is a DNP DS40 behind a Pi print server. The booth counts sheets
/// itself unless the Pi's driver reports a count, and the Operator changes the roll size in Printer settings.
struct PrinterProfile: Equatable, Sendable {
    let name: String
    /// Sheets on a full roll: 400 prints of 4×6 media on a DS40. A 2×6 strip sheet is one 4×6 sheet.
    let mediaCapacity: Int
    /// About how long one sheet takes from Print to ejected, used for the guest-facing wait, plus the
    /// print server. The DS40 takes about 9 s for a 4×6 on high speed and 11.7 s on high quality.
    let secondsPerSheet: Int

    static let dnpDS40 = PrinterProfile(name: "DNP DS40", mediaCapacity: 400, secondsPerSheet: 13)
    /// The booth's earlier printer, which the DS40 replaced.
    static let dnpDSRX1HS = PrinterProfile(name: "DNP DS-RX1HS", mediaCapacity: 700, secondsPerSheet: 15)

    /// The booth's printer. One profile at a time; the seam is here for a second printer.
    static let current = dnpDS40

    /// Roll sizes saved only because they were an earlier printer's default: a booth that never changed the
    /// RX1HS's 700 gets the current printer's roll instead of a count 300 sheets too high.
    static let retiredDefaultCapacities: Set<Int> = [dnpDSRX1HS.mediaCapacity]

    /// The roll size saved in Printer settings, or the current printer's when none (or a retired default) is saved.
    static func savedCapacity(_ saved: Int?) -> Int {
        guard let saved, !retiredDefaultCapacities.contains(saved) || saved == current.mediaCapacity else {
            return current.mediaCapacity
        }
        return saved
    }

    /// Yellow "running low" at this many sheets left: a fifth of the roll, at least 3, at most 35, so
    /// a 400-sheet roll warns with 35 left (a few parties' worth) instead of 80.
    func lowMediaThreshold(capacity: Int) -> Double {
        min(max(3, Double(capacity) * 0.2), 35)
    }

    func isLow(remaining: Int, capacity: Int) -> Bool {
        Double(remaining) <= lowMediaThreshold(capacity: capacity)
    }
}
