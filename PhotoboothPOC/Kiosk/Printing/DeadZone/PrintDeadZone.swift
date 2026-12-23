import CoreGraphics
import Foundation
import Observation

// TEMPORARY WORKAROUND (2026-11-22): my DNP DS-RX1HS had a damaged
// print head that left a blank band about 10 mm wide along an edge of every sheet. Everything for it lives
// in `Printing/DeadZone/`; the print path reaches it only through `PrintImage.sheetJPEG(for:)`. It is off by
// default; turn it on in Printer settings → Print head dead zone.

/// Where the printer can't print, and what the booth does about it. Applied only to the sheet sent to the
/// printer; saved Composites, shares and the Gallery never change.
///
/// Each edge has its own band width (0 = none), so a head that leaves both ends blank is covered too. Edges are
/// the sheet's as the calibration print labels them: the 4×6 held upright in portrait, the way the booth sends
/// every sheet (`PrintImage`). A landscape Composite is turned a quarter onto that sheet, so its own edges map to
/// different ones; the preview shows where the bands fall.
struct PrintDeadZone: Codable, Equatable, Sendable {
    enum Edge: String, Codable, CaseIterable, Identifiable, Sendable {
        case top, bottom, left, right
        var id: Self { self }
        var displayName: String { rawValue.capitalized }
    }

    enum Mode: String, Codable, CaseIterable, Identifiable, Sendable {
        /// Scale the whole sheet (each strip, on a strip sheet) into what's left between the bands, keeping its
        /// shape, centred.
        case shrinkToFit
        /// Move the sheet away from the bands (between them when opposite edges both have one); whatever passes
        /// the far edge is cropped.
        case shift
        var id: Self { self }
        var displayName: String { self == .shrinkToFit ? "Shrink to fit" : "Shift" }
    }

    var isEnabled = false
    /// Band widths in mm; 0 is no band.
    var top = 0.0
    var bottom = 10.0
    var left = 0.0
    var right = 0.0
    var mode: Mode = .shrinkToFit

    /// 0 turns an edge's band off.
    static let widthRange: ClosedRange<Double> = 0...40
    static let widthStep = 0.5
    static let defaultWidth = 10.0
    /// The sheet is 300 dpi.
    static let pixelsPerMM: CGFloat = 300 / 25.4

    init(isEnabled: Bool = false, widths: [Edge: Double] = [.bottom: defaultWidth], mode: Mode = .shrinkToFit) {
        self.isEnabled = isEnabled
        top = widths[.top] ?? 0
        bottom = widths[.bottom] ?? 0
        left = widths[.left] ?? 0
        right = widths[.right] ?? 0
        self.mode = mode
    }

    /// One edge's band width in mm, clamped to `widthRange`.
    subscript(edge: Edge) -> Double {
        get {
            let raw = switch edge {
            case .top: top
            case .bottom: bottom
            case .left: left
            case .right: right
            }
            return min(max(raw, Self.widthRange.lowerBound), Self.widthRange.upperBound)
        }
        set {
            switch edge {
            case .top: top = newValue
            case .bottom: bottom = newValue
            case .left: left = newValue
            case .right: right = newValue
            }
        }
    }

    /// The edges with a band, in `Edge` order.
    var activeEdges: [Edge] { Edge.allCases.filter { self[$0] > 0 } }

    /// An edge's band width in sheet pixels, rounded up so no blank pixel is left uncovered.
    func widthPixels(_ edge: Edge) -> CGFloat { (CGFloat(self[edge]) * Self.pixelsPerMM).rounded(.up) }

    /// "Top 10 mm, bottom 6 mm, shrink to fit".
    var summary: String {
        let bands = activeEdges.map { "\($0.displayName) \(Self.format(self[$0])) mm" }
        guard !bands.isEmpty else { return "No bands set" }
        let joined = bands.enumerated().map { $0.offset == 0 ? $0.element : $0.element.lowercased() }.joined(separator: ", ")
        return "\(joined), \(mode.displayName.lowercased())"
    }

    static func format(_ mm: Double) -> String { mm.formatted(.number.precision(.fractionLength(0...1))) }

    // Unknown or missing values fall back to the defaults, so a future field never loses the saved setting.
    // Build 49 saved one `edge` and its `widthMM`; that becomes that edge's band.
    private enum CodingKeys: String, CodingKey { case isEnabled, top, bottom, left, right, mode, edge, widthMM }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? false
        mode = (try? c.decodeIfPresent(Mode.self, forKey: .mode)) ?? .shrinkToFit
        let widths: [Edge: Double?] = [
            .top: try? c.decodeIfPresent(Double.self, forKey: .top),
            .bottom: try? c.decodeIfPresent(Double.self, forKey: .bottom),
            .left: try? c.decodeIfPresent(Double.self, forKey: .left),
            .right: try? c.decodeIfPresent(Double.self, forKey: .right),
        ]
        if widths.values.contains(where: { $0 != nil }) {
            for edge in Edge.allCases { self[edge] = (widths[edge] ?? nil) ?? 0 }
        } else {
            let edge = (try? c.decodeIfPresent(Edge.self, forKey: .edge)) ?? .bottom
            let width = (try? c.decodeIfPresent(Double.self, forKey: .widthMM)) ?? Self.defaultWidth
            for each in Edge.allCases { self[each] = each == edge ? width : 0 }
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encode(top, forKey: .top)
        try c.encode(bottom, forKey: .bottom)
        try c.encode(left, forKey: .left)
        try c.encode(right, forKey: .right)
        try c.encode(mode, forKey: .mode)
    }
}

/// The saved dead zone, kept in the booth's defaults so it survives a restart, and how the print path finds a
/// Composite's Layout (for its background colour and whether it already keeps the band clear).
@Observable
@MainActor
final class PrintDeadZoneStore {
    static let shared = PrintDeadZoneStore()
    static let key = "printDeadZone"

    var zone: PrintDeadZone {
        didSet { if zone != oldValue { save() } }
    }

    /// Set by `AppEnvironment` to the Layout library, so the Operator's own Layouts resolve too.
    @ObservationIgnored var layoutLookup: (String) -> Layout? = BuiltInLayouts.layout(id:)
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = KioskLaunch.storage.defaults) {
        self.defaults = defaults
        zone = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(PrintDeadZone.self, from: $0) }
            ?? PrintDeadZone()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(zone) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
