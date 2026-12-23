import Foundation

/// Chooses the Pose Hint for each countdown of a Session: a new one every Shot, no repeat while an
/// unused one is left in the pool. `reset()` starts a Session; a retake carries on. Uses the
/// shared `SeededGenerator`, so a seed always gives the same order.
struct PoseHintPicker {
    private var generator: SeededGenerator
    private let catalog: [PoseHint]
    /// Ids shown this Session, oldest first.
    private(set) var used: [String] = []

    init(seed: UInt64, catalog: [PoseHint] = PoseHintCatalog.all) {
        generator = SeededGenerator(seed: seed)
        self.catalog = catalog
    }

    /// What the current countdown has seen of the group.
    private(set) var countdown = CountdownAudience()

    mutating func reset() { used = []; countdown = CountdownAudience() }

    /// A new countdown begins (not a retried one, which keeps its hint).
    mutating func startCountdown() { countdown = CountdownAudience() }

    /// A hint of `kind` for the group size known now: the anyone hints while it's unknown, and never
    /// a single hint once this countdown has seen a group.
    mutating func next(kind: PoseHint.Kind, bucket: GroupSizeBucket?) -> PoseHint? {
        countdown.note(bucket)
        return next(kind: kind, audience: countdown.audience(for: bucket))
    }

    /// A group showed up while `shown` (an anyone or single hint) is on screen: the group hint to
    /// show instead, or nil to keep `shown`. `shown` stays used, so it doesn't come back this Session.
    mutating func upgrade(_ shown: PoseHint, bucket: GroupSizeBucket?) -> PoseHint? {
        countdown.note(bucket)
        guard countdown.sawGroup, shown.audience != .group else { return nil }
        return next(kind: shown.kind, audience: .group)
    }

    /// A hint of `kind` for `audience`. Falls back to the anyone hints when none suits that
    /// audience; nil only if the catalog has nothing of that kind at all.
    mutating func next(kind: PoseHint.Kind, audience: PoseHint.Audience = .anyone) -> PoseHint? {
        var pool = catalog.filter { $0.kind == kind && $0.audience == audience }
        if pool.isEmpty { pool = catalog.filter { $0.kind == kind && $0.audience == .anyone } }
        guard !pool.isEmpty else { return nil }
        var fresh = pool.filter { !used.contains($0.id) }
        if fresh.isEmpty {
            // The pool is spent: start it over, but never straight after itself.
            let last = used.last
            used.removeAll { id in pool.contains { $0.id == id } }
            fresh = pool.filter { $0.id != last }
            if fresh.isEmpty { fresh = pool }
        }
        let choice = fresh.randomElement(using: &generator) ?? fresh[0]
        used.append(choice.id)
        return choice
    }
}

/// One countdown's view of the group: once it has seen a group, it stays a group countdown, so a
/// guest stepping out (or hidden for a moment) never turns a group's hint into a solo pose.
struct CountdownAudience: Equatable {
    private(set) var sawGroup = false

    mutating func note(_ bucket: GroupSizeBucket?) {
        if bucket?.audience == .group { sawGroup = true }
    }

    /// Group once a group was seen; otherwise the bucket's own audience, or anyone while unknown.
    func audience(for bucket: GroupSizeBucket?) -> PoseHint.Audience {
        sawGroup ? .group : bucket?.audience ?? .anyone
    }
}
