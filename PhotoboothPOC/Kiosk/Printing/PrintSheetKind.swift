import Foundation

/// What kind of sheet a Print is. A Photo strip pair is one 4×6 sheet carrying two identical 2×6
/// strips (`BuiltInLayouts.stripPair`, `plainStripPair`, `wideBorderStrips`); the DNP cuts it in half when it's asked for the
/// two-up media, and everything else is a whole 4×6.
enum PrintSheetKind: Equatable, Sendable {
    case photo
    case strips

    /// The Layouts printed as two cut strips: the plain strip pairs plus every Look's designed strip.
    static let stripLayoutIDs: Set<String> = Set(
        [BuiltInLayouts.stripPair.id, BuiltInLayouts.plainStripPair.id, BuiltInLayouts.wideBorderStrips.id]
            + PrintTemplates.all.filter { $0.design?.kind == .strip }.map(\.id)
    )

    init(_ composite: Composite) { self.init(layoutID: composite.layoutID) }

    init(layoutID: String) {
        self = Self.stripLayoutIDs.contains(layoutID) ? .strips : .photo
    }
}

extension Layout {
    /// Printed as two cut 2×6 strips: the Layouts a Photo strip Session can use.
    var printsAsStrips: Bool { Self.printsAsStrips(id: id) }

    static func printsAsStrips(id: String) -> Bool { PrintSheetKind(layoutID: id) == .strips }
}
