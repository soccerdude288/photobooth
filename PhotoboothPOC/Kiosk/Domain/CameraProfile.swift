import Foundation

/// The Main Camera settings the Operator saves on an Event, reapplied whenever the camera connects.
/// The exposure mode itself is set on the camera's dial (`DialMode`). A nil value means
/// "leave it to the camera" (Auto).
struct CameraProfile: Codable, Hashable, Sendable {
    /// ISO, or nil for Auto ISO.
    var iso: Int?
    /// Shutter speed as shown on the camera, e.g. "1/125"; nil leaves it alone.
    var shutterSpeed: String?
    /// f-number, e.g. 4.0; nil leaves it alone.
    var aperture: Double?
    var whiteBalance: WhiteBalance
    var focusMode: FocusMode

    init(iso: Int? = nil, shutterSpeed: String? = nil, aperture: Double? = nil,
         whiteBalance: WhiteBalance = .auto, focusMode: FocusMode = .afSingle) {
        self.iso = iso
        self.shutterSpeed = shutterSpeed
        self.aperture = aperture
        self.whiteBalance = whiteBalance
        self.focusMode = focusMode
    }
}

enum WhiteBalance: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case auto, daylight, shade, cloudy, tungsten, fluorescent, flash
    var id: Self { self }
}

enum FocusMode: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    /// AF-S
    case afSingle
    /// AF-C
    case afContinuous
    /// DMF
    case directManual
    /// MF
    case manual
    var id: Self { self }
}

/// The exposure mode on the Main Camera's dial (read-only to the app).
enum DialMode: String, Codable, Hashable, Sendable, CaseIterable {
    case auto, program, aperturePriority, shutterPriority, manual, movie, other

    /// How Operator Mode names it ("M (Manual)").
    var label: String {
        switch self {
        case .auto: return "Auto"
        case .program: return "P (Program)"
        case .aperturePriority: return "A (Aperture priority)"
        case .shutterPriority: return "S (Shutter priority)"
        case .manual: return "M (Manual)"
        case .movie: return "Movie"
        case .other: return "Other"
        }
    }
}
