import Foundation

/// Shuffled rounds over a set of ids: each id once per round in a random order, then a reshuffle
/// that never starts with the id that ended the last round. Generic so other pickers can reuse it
/// (the Layout cycle here; a mix of Session types in party mode).
///
/// A round is a value that is saved with its owner (it is `Codable`), so a relaunch carries on where
/// it was. It remembers the pool it was shuffled from: when the pool changes, the next draw starts
/// a new round (but still avoids repeating `last`).
struct ShuffledRound<ID: Hashable & Codable & Sendable>: Codable, Hashable, Sendable {
    /// The current round's order: every id of the pool it was shuffled from, available or not.
    var order: [ID] = []
    /// How much of `order` has been used; the next draw starts here.
    var position = 0
    /// The id drawn last, kept across reshuffles and pool changes.
    var last: ID?

    init(order: [ID] = [], position: Int = 0, last: ID? = nil) {
        self.order = order
        self.position = position
        self.last = last
    }

    /// The next id from `pool`, skipping ids `isAvailable` refuses (a deleted Layout), or nil when
    /// none is available. Advances the round. A pool with one id always returns it.
    mutating func draw(from pool: [ID], where isAvailable: (ID) -> Bool = { _ in true },
                       using random: inout some RandomNumberGenerator) -> ID? {
        let pool = Self.unique(pool)
        if Set(order) != Set(pool) { order = []; position = 0 }
        if let id = takeNext(where: isAvailable) { return id }
        // The round is spent (or there was none): shuffle a new one.
        let available = pool.filter(isAvailable)
        guard !available.isEmpty else { order = []; position = 0; return nil }
        order = pool.shuffled(using: &random)
        position = 0
        // Never straight after itself: if the round would open with `last`, swap in another.
        if available.count > 1, let first = order.firstIndex(where: isAvailable), order[first] == last,
           let other = order.indices.filter({ $0 != first && isAvailable(order[$0]) }).randomElement(using: &random) {
            order.swapAt(first, other)
        }
        return takeNext(where: isAvailable)
    }

    /// What `draw` would return, without using it up: a new round it had to shuffle is kept so the
    /// real draw agrees. For a Test Session, which shows the next Layout but doesn't take its turn.
    mutating func peek(from pool: [ID], where isAvailable: (ID) -> Bool = { _ in true },
                       using random: inout some RandomNumberGenerator) -> ID? {
        let before = last
        guard let id = draw(from: pool, where: isAvailable, using: &random) else { return nil }
        // `draw` leaves `position` just past the id it returned: step back onto it.
        position -= 1
        last = before
        return id
    }

    private mutating func takeNext(where isAvailable: (ID) -> Bool) -> ID? {
        while position < order.count {
            let id = order[position]
            position += 1
            if isAvailable(id) { last = id; return id }
        }
        return nil
    }

    private static func unique(_ ids: [ID]) -> [ID] {
        var seen = Set<ID>()
        return ids.filter { seen.insert($0).inserted }
    }
}

/// Which Layout the next Collage Session uses when the Event cycles through a set (`Event.layoutCycleIDs`).
enum LayoutCycle {
    /// Cycling needs two or more Layouts; a set of one is the same as off.
    static func isActive(_ set: [String]) -> Bool { Set(set).count >= 2 }

    /// The Layout id to use next and the round after using it. `available` is the ids still in the
    /// library; a missing id is skipped. Nil when none of `set` is available. A round for an
    /// edited set is discarded; `lastUsed` (when the round has none) still isn't repeated first.
    static func next(set: [String], available: Set<String>, round: ShuffledRound<String>, lastUsed: String? = nil,
                     random: inout some RandomNumberGenerator) -> (id: String, round: ShuffledRound<String>)? {
        var round = round
        if round.last == nil { round.last = lastUsed }
        guard let id = round.draw(from: set, where: { available.contains($0) }, using: &random) else { return nil }
        return (id, round)
    }
}
