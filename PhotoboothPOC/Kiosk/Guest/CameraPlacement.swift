import SwiftUI

/// Where the Main Camera sits relative to the iPad. A booth-level setting (it's how the hardware
/// is mounted, not part of an Event), stored in UserDefaults `cameraPlacement`.
enum CameraPlacement: String, CaseIterable, Codable, Sendable {
    case above, below, left, right

    static let defaultsKey = "cameraPlacement"

    var arrowSymbol: String {
        switch self {
        case .above: return "arrow.up"
        case .below: return "arrow.down"
        case .left: return "arrow.left"
        case .right: return "arrow.right"
        }
    }

    var lookCopy: String {
        switch self {
        case .above: return "Look up at the camera"
        case .below: return "Look down at the camera"
        case .left: return "Look left at the camera"
        case .right: return "Look right at the camera"
        }
    }

    /// Operator Mode picker label.
    var title: String { rawValue.capitalized }
}

extension EnvironmentValues {
    @Entry var cameraPlacement: CameraPlacement = .above
}
