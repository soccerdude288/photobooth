import CoreGraphics

/// The four original Layouts, kept so Events and tests that name them keep working. Each maps to a
/// built-in `Layout` (same id) in `BuiltInLayouts`; newer templates exist only as `Layout` values.
enum LayoutPreset: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case single
    /// Landscape: one large 3:2 slot on the left, two small 3:2 slots stacked on the right, footer band.
    case heroAndTwo
    /// Portrait 1200×1800: three slots stacked, with a footer.
    case stripOfThree
    /// Landscape 2×2.
    case classicFourUp

    var id: Self { self }

    /// The built-in Layout this preset names.
    var layout: Layout { BuiltInLayouts.layout(id: rawValue)! }

    /// Number of photo slots in the Layout.
    var slotCount: Int {
        switch self {
        case .single: return 1
        case .heroAndTwo, .stripOfThree: return 3
        case .classicFourUp: return 4
        }
    }

    /// Canvas size in pixels (1800×1200 landscape or 1200×1800 portrait, 300 dpi).
    var canvasSize: CGSize {
        switch self {
        case .single, .heroAndTwo, .classicFourUp: return CGSize(width: 1800, height: 1200)
        case .stripOfThree: return CGSize(width: 1200, height: 1800)
        }
    }

    var isPortrait: Bool { canvasSize.height > canvasSize.width }

    var displayName: String {
        switch self {
        case .single: return "Single"
        case .heroAndTwo: return "Hero and two"
        case .stripOfThree: return "Strip of three"
        case .classicFourUp: return "Classic four-up"
        }
    }

    /// Keep faces and text at least this far (px) from every canvas edge; printers crop borderless prints.
    static let safeAreaInset: CGFloat = 40
}
