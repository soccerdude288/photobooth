import os

/// Signposts for the preview's frame times, read in Instruments on the kit:
/// add the os_signpost instrument, or look under Points of Interest.
///
/// - "Group size sample": one detector sample, frame preparation and counting.
/// - "Group size parked": from `prepareShot()` until the Shot moment ends; no samples inside it.
/// - "Live view frame": a USB live-view frame decoded off the main actor, until it is published.
/// - "Preview update": an event each time the preview view's body runs.
enum PreviewSignposts {
    struct Interval: Sendable {
        let name: StaticString
        let state: OSSignpostIntervalState
    }

    static let signposter = OSSignposter(subsystem: "PhotoboothPOC.preview", category: .pointsOfInterest)

    static func beginSample() -> Interval { begin("Group size sample") }
    static func beginParked() -> Interval { begin("Group size parked") }
    static func beginLiveViewFrame() -> Interval { begin("Live view frame") }

    static func previewUpdated() { signposter.emitEvent("Preview update") }

    static func end(_ interval: Interval?) {
        guard let interval else { return }
        signposter.endInterval(interval.name, interval.state)
    }

    private static func begin(_ name: StaticString) -> Interval {
        Interval(name: name, state: signposter.beginInterval(name, id: signposter.makeSignpostID()))
    }
}
