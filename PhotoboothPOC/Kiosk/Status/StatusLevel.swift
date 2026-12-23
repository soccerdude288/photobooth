import Foundation

/// What the Status Light shows. Ordered by severity (`green < yellow < red`).
enum StatusLevel: Int, Codable, Hashable, Sendable, CaseIterable, Comparable {
    /// All good. Steady.
    case green
    /// Attention soon (paper low, Fallback Camera, Capture Card down, storage low). Slow pulse.
    case yellow
    /// Act now (printer out of paper or ink, Print Queue failing, camera gone, storage nearly full). Fast blink.
    case red

    static func < (lhs: StatusLevel, rhs: StatusLevel) -> Bool { lhs.rawValue < rhs.rawValue }
}
