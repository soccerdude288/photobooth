import SwiftUI

/// Which way up this booth stands. A booth-level setting (how the hardware is mounted, like
/// `CameraPlacement`), stored in UserDefaults `boothOrientation`. Until the Operator chooses, a
/// phone stands portrait and an iPad landscape.
enum BoothOrientation: String, CaseIterable, Codable, Sendable {
    case portrait, landscape
    /// Follows the device, but only between Sessions (`OrientationPolicy`).
    case automatic

    static let defaultsKey = "boothOrientation"

    /// What a booth that was never set uses.
    static func standard(screenShortSide: CGFloat) -> BoothOrientation {
        screenShortSide < OrientationPolicy.phoneShortSide ? .portrait : .landscape
    }

    /// The stored choice, or this device's standard one. A value this build doesn't know counts as unset.
    static func resolve(stored: String?, screenShortSide: CGFloat) -> BoothOrientation {
        stored.flatMap(BoothOrientation.init(rawValue:)) ?? standard(screenShortSide: screenShortSide)
    }

    /// The choice for this launch: `-orientation` (tests and screenshots) first.
    static func current(screenShortSide: CGFloat) -> BoothOrientation {
        resolve(stored: KioskLaunch.boothOrientation ?? KioskLaunch.storage.defaults.string(forKey: defaultsKey),
                screenShortSide: screenShortSide)
    }

    /// Operator Mode picker label.
    var title: String { rawValue.capitalized }

    /// What the choice means, under the picker.
    var explanation: String {
        switch self {
        case .portrait: "Guests use the booth upright. The Main Camera's photos stay landscape; the front camera takes portrait ones."
        case .landscape: "Guests use the booth on its side."
        case .automatic: "The booth follows this device, but only on the start screen: it never turns during a Session."
        }
    }
}
