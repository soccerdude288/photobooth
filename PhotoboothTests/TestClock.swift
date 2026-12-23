import Foundation

/// A manual clock for deterministic tests. Time only moves when a test calls `advance(by:)`;
/// sleepers due by then are resumed in deadline order, and the main actor is given time to run
/// whatever they unblocked before time moves on.
final class TestClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private struct Sleeper {
        let id: UInt64
        let deadline: Instant
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var _now = Instant(offset: .zero)
    private var sleepers: [Sleeper] = []
    private var cancelledBeforeRegistering: Set<UInt64> = []
    private var nextID: UInt64 = 0

    var now: Instant { lock.withLock { _now } }
    var minimumResolution: Duration { .zero }

    /// Time elapsed since the clock was created.
    var elapsed: Duration { now.offset }

    func sleep(until deadline: Instant, tolerance: Duration? = nil) async throws {
        try Task.checkCancellation()
        let id: UInt64 = lock.withLock {
            nextID += 1
            return nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let resumeNow: Result<Void, Error>? = lock.withLock {
                    if cancelledBeforeRegistering.remove(id) != nil { return .failure(CancellationError()) }
                    if deadline <= _now { return .success(()) }
                    sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
                    return nil
                }
                if let resumeNow { continuation.resume(with: resumeNow) }
            }
        } onCancel: {
            let sleeper: Sleeper? = lock.withLock {
                if let i = sleepers.firstIndex(where: { $0.id == id }) { return sleepers.remove(at: i) }
                cancelledBeforeRegistering.insert(id)
                return nil
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Moves time forward by `duration`, waking sleepers in deadline order and letting the main
    /// actor settle after each wake-up.
    @MainActor
    func advance(by duration: Duration) async {
        let target = now.advanced(by: duration)
        await settle()
        while true {
            let due: [Sleeper] = lock.withLock {
                guard let next = sleepers.map(\.deadline).min(), next <= target else { return [] }
                _now = next
                let ready = sleepers.filter { $0.deadline <= next }
                sleepers.removeAll { $0.deadline <= next }
                return ready
            }
            if due.isEmpty { break }
            for sleeper in due { sleeper.continuation.resume() }
            await settle()
        }
        lock.withLock { _now = target }
        await settle()
    }

    /// Advances in `step`s until `condition` holds or `limit` passes. Returns whether it held.
    @MainActor
    func advance(until condition: @MainActor () -> Bool, step: Duration = .milliseconds(250),
                 limit: Duration = .seconds(120)) async -> Bool {
        let start = now
        while !condition() {
            if start.duration(to: now) >= limit { return false }
            await advance(by: step)
        }
        return true
    }

    /// Lets main-actor work unblocked by a wake-up run to its next suspension point.
    @MainActor
    func settle() async {
        for _ in 0..<60 { await Task.yield() }
    }
}
