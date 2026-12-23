import Foundation

/// A Session's timings on the real kit (`SessionFlow.kitTimings`): each guest screen it showed with the seconds
/// since it began (`countdown@0.00`), each Shot from the shutter release to its download arriving,
/// each flash's offset from "0" (negative when early), and the last flash to Review appearing.
struct KitTimings: Equatable, Sendable {
    var screens: [String] = []
    var shotDownloads: [Duration] = []
    var flashOffsets: [Duration] = []
    var reviewAfterFlash: Duration?
    /// Each Shot the Main Camera reported its full-press (S2) for: S2 after
    /// `takeShot()`, the flash after S2 as shown, and the release delay it used. Guest Shots and the
    /// Operator's Shutter Test (`SessionFlow.noteShutterTest`) both fill them.
    var shutterPresses: [Duration] = []
    var flashesAfterPress: [Duration] = []
    var releaseDelays: [Duration] = []
}

/// How `KitTimings` values are written as text.
enum KitReadout {
    /// Whole milliseconds (the S2 timings are tens of ms).
    static func milliseconds(_ duration: Duration) -> String {
        String(Int((duration / .milliseconds(1)).rounded()))
    }

    /// Seconds with two decimals.
    static func seconds(_ duration: Duration) -> String {
        let value = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        return String(format: "%.2f", value)
    }
}
