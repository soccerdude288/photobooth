import Foundation

/// What a designed print template is for.
enum PrintKind: String, Codable, Hashable, Sendable, CaseIterable {
    /// One Shot.
    case single
    /// Three Shots, two identical 2×6 strips on one 4×6.
    case strip
    /// Three or four Shots on one 4×6.
    case collage
}

enum LockupAlignment: String, Codable, Hashable, Sendable {
    case centre, leading
    /// One row: name at the leading edge, date at the trailing edge.
    case spread
}

/// One framed area of a print: a strip pair has two, everything else one. Rects are canvas
/// fractions like the rest of a Layout, and are clamped to the safe area when drawn.
struct PrintPanel: Codable, Hashable, Sendable {
    /// Where the Look's border is drawn.
    var frame: LayoutRect?
    /// The name and date lockup beside a logo.
    var lockup: LayoutRect
    /// The lockup when the Event has no logo: it takes the logo's room too.
    var lockupAlone: LayoutRect
    var logo: LayoutRect?
    var alignment: LockupAlignment = .centre
    var aloneAlignment: LockupAlignment?
    /// Largest Event-name size in canvas pixels; the name shrinks (or wraps) to fit.
    var nameSize: Double = 110
}

/// The designed dressing of a print template: which Look it belongs to and where the border,
/// logo and name/date lockup go. A Layout without one is geometry only.
struct PrintDesign: Codable, Hashable, Sendable {
    var lookID: String
    var kind: PrintKind
    var panels: [PrintPanel]
    /// Optional composition name when a Look ships bespoke artwork per template (e.g. "folio",
    /// "cathedral", "album", "invitation", "window"). Nil keeps the Look's default ornament.
    var variant: String? = nil
}
