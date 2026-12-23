import Foundation

/// How many guests are in frame, in the three steps the hints care about.
enum GroupSizeBucket: String, Equatable, Comparable, Sendable {
    case single, small, large

    /// 1 is a single guest, 2–4 a small group, 5 or more a large one. Nil for 0 or less: nobody
    /// was found, which is "unsure", not "empty".
    init?(count: Int) {
        switch count {
        case ..<1: return nil
        case 1: self = .single
        case 2...4: self = .small
        default: self = .large
        }
    }

    /// Which hints suit it. Small and large groups share the group set.
    var audience: PoseHint.Audience { self == .single ? .single : .group }

    private var rank: Int {
        switch self {
        case .single: return 1
        case .small: return 2
        case .large: return 3
        }
    }

    static func < (a: GroupSizeBucket, b: GroupSizeBucket) -> Bool { a.rank < b.rank }
}

/// Turns a stream of noisy people counts into a steady bucket, so the hint doesn't flicker as
/// guests shuffle. Pure: the caller supplies the time.
///
/// **Up fast, down slow.** Detection undercounts (people overlap, turn away, step in late) far more
/// often than it overcounts, so a bigger bucket takes effect on its first reading, and a smaller one
/// only after `downHold` of readings that are all below the current one. The first bucket, when
/// nothing is held yet, is a single guest only after `initialHold` of steady 1s; a group reading in
/// that time takes over at once, so a second guest stepping in never finds "single" locked in.
struct GroupSizeTracker {
    /// How long readings must all be below the current bucket before it steps down.
    var downHold: TimeInterval = 1.5
    /// How long the first reading of a single guest must hold before it is trusted.
    var initialHold: TimeInterval = 0.5
    /// How long with no usable reading (no samples, or only counts of 0) before the bucket is dropped.
    var staleAfter: TimeInterval = 2.0

    private(set) var current: GroupSizeBucket?
    /// While stepping down (or waiting out the first single): when it began and the biggest bucket
    /// seen since, which is where it lands.
    private var lowerSince: TimeInterval?
    private var lowerBest: GroupSizeBucket?
    private var lastUsableAt: TimeInterval?

    /// The steady bucket at `time`; nil when unsure or when readings have stopped.
    func bucket(at time: TimeInterval) -> GroupSizeBucket? {
        guard let lastUsableAt, time - lastUsableAt < staleAfter else { return nil }
        return current
    }

    mutating func record(count: Int, at time: TimeInterval) {
        guard let seen = GroupSizeBucket(count: count) else {
            // Nobody found: a gap, not a change. The held bucket survives a short one, and a wait
            // to step down starts over (an unsure reading is no evidence the group left).
            clearLower()
            return
        }
        lastUsableAt = time
        if let current, seen == current {
            clearLower()
        } else if current.map({ seen > $0 }) ?? (seen > .single) {
            // Up fast: one reading is enough.
            current = seen
            clearLower()
        } else {
            // Below the current bucket (or a first single): wait for it to hold.
            if let since = lowerSince, let best = lowerBest {
                lowerBest = max(best, seen)
                if time - since >= (current == nil ? initialHold : downHold) {
                    current = lowerBest
                    clearLower()
                }
            } else {
                lowerSince = time
                lowerBest = seen
            }
        }
    }

    private mutating func clearLower() {
        lowerSince = nil
        lowerBest = nil
    }

    mutating func reset() { self = GroupSizeTracker(downHold: downHold, initialHold: initialHold, staleAfter: staleAfter) }
}

/// Where the hints learn the group size. The real one counts people in preview frames.
@MainActor
protocol GroupSizeSource: AnyObject {
    /// The steady bucket now; nil when unknown, which gives the anyone hints.
    var bucket: GroupSizeBucket? { get }
    /// A Session with Pose hints began: start sensing (nothing runs between Sessions).
    func startSensing()
    /// The Session ended.
    func stopSensing()
    /// A Shot is about to fire (`prepareShot()`): take no samples until `unpark()`, so nothing
    /// competes with the shutter, the flash and the download. The bucket is kept.
    func park()
    /// The Shot moment ended, or the Shot didn't happen: sample again.
    func unpark()
}

extension GroupSizeSource {
    func park() {}
    func unpark() {}
}

/// A source the tests and `-fakeDevices` drive by hand.
@MainActor
final class FakeGroupSizeSource: GroupSizeSource {
    var bucket: GroupSizeBucket?
    private(set) var isSensing = false
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var isParked = false
    private(set) var parkCount = 0

    init(bucket: GroupSizeBucket? = nil) { self.bucket = bucket }

    func startSensing() { isSensing = true; isParked = false; startCount += 1 }
    func stopSensing() { isSensing = false; isParked = false; stopCount += 1 }
    func park() { if !isParked { parkCount += 1 }; isParked = true }
    func unpark() { isParked = false }
}
