import Foundation
import Testing
@testable import PhotoboothPOC

/// The Layout cycle's shuffled rounds.
struct LayoutCycleTests {
    private let set = ["a", "b", "c", "d"]

    /// Draws `count` ids, carrying the round on, as the flow does.
    private func draws(_ count: Int, from set: [String], available: Set<String>? = nil,
                       seed: UInt64, round start: ShuffledRound<String> = ShuffledRound()) -> (ids: [String], round: ShuffledRound<String>) {
        var generator = SeededGenerator(seed: seed)
        var round = start
        var ids: [String] = []
        for _ in 0..<count {
            guard let next = LayoutCycle.next(set: set, available: available ?? Set(set), round: round, random: &generator) else { break }
            ids.append(next.id)
            round = next.round
        }
        return (ids, round)
    }

    @Test func everyLayoutOncePerRound() {
        for seed in 1...20 as ClosedRange<UInt64> {
            let ids = draws(12, from: set, seed: seed).ids
            for round in stride(from: 0, to: 12, by: set.count) {
                #expect(Set(ids[round..<round + set.count]) == Set(set), "seed \(seed) round at \(round)")
            }
        }
    }

    @Test func neverTheSameTwiceInARowAcrossReshuffles() {
        for seed in 1...200 as ClosedRange<UInt64> {
            for size in 2...4 {
                let ids = draws(60, from: Array(set.prefix(size)), seed: seed).ids
                #expect(ids.count == 60)
                for pair in zip(ids, ids.dropFirst()) { #expect(pair.0 != pair.1, "seed \(seed), \(size) Layouts") }
            }
        }
    }

    @Test func theOrderIsShuffledNotFixed() {
        let orders = Set((1...30 as ClosedRange<UInt64>).map { draws(4, from: set, seed: $0).ids })
        #expect(orders.count > 3)
    }

    @Test func aSeedGivesTheSameOrder() {
        #expect(draws(10, from: set, seed: 7).ids == draws(10, from: set, seed: 7).ids)
    }

    @Test func missingLayoutsAreSkipped() {
        let available: Set<String> = ["a", "c"]
        for seed in 1...20 as ClosedRange<UInt64> {
            let ids = draws(8, from: set, available: available, seed: seed).ids
            #expect(ids.count == 8)
            #expect(Set(ids) == available)
            for pair in zip(ids, ids.dropFirst()) { #expect(pair.0 != pair.1) }
        }
    }

    @Test func aLayoutDeletedMidRoundIsSkippedWithoutRestarting() throws {
        var generator = SeededGenerator(seed: 3)
        let first = try #require(LayoutCycle.next(set: set, available: Set(set), round: ShuffledRound(), random: &generator))
        let rest = Set(set).subtracting([first.id])
        let gone = try #require(rest.first)
        // The round carries on through the others, never offering `gone`.
        var round = first.round
        var seen: [String] = [first.id]
        for _ in 0..<2 {
            let next = try #require(LayoutCycle.next(set: set, available: Set(set).subtracting([gone]), round: round, random: &generator))
            seen.append(next.id)
            round = next.round
        }
        #expect(Set(seen).count == 3)
        #expect(!seen.contains(gone))
    }

    @Test func nothingAvailableGivesNil() {
        var generator = SeededGenerator(seed: 1)
        #expect(LayoutCycle.next(set: set, available: [], round: ShuffledRound(), random: &generator) == nil)
        #expect(LayoutCycle.next(set: [], available: Set(set), round: ShuffledRound(), random: &generator) == nil)
    }

    @Test func aSetOfOneReturnsIt() {
        #expect(draws(5, from: ["a"], seed: 1).ids == ["a", "a", "a", "a", "a"])
        // Duplicates in the set count once.
        #expect(!LayoutCycle.isActive(["a", "a"]))
        #expect(!LayoutCycle.isActive([]))
        #expect(LayoutCycle.isActive(["a", "b"]))
    }

    @Test func aSetOfOneAvailableOfTwoReturnsIt() {
        #expect(draws(4, from: ["a", "b"], available: ["b"], seed: 5).ids == ["b", "b", "b", "b"])
    }

    @Test func editingTheSetMidRoundStartsANewRound() throws {
        var generator = SeededGenerator(seed: 11)
        let first = try #require(LayoutCycle.next(set: set, available: Set(set), round: ShuffledRound(), random: &generator))
        let edited = ["a", "b", "e"]
        let next = try #require(LayoutCycle.next(set: edited, available: Set(edited), round: first.round, random: &generator))
        #expect(Set(next.round.order) == Set(edited))
        #expect(next.round.position == 1)
        // A full round of the new set, each once.
        var round = ShuffledRound<String>()
        var ids: [String] = []
        round = first.round
        for _ in 0..<3 {
            let n = try #require(LayoutCycle.next(set: edited, available: Set(edited), round: round, random: &generator))
            ids.append(n.id); round = n.round
        }
        #expect(Set(ids) == Set(edited))
        // An edit doesn't let the Layout just used come straight back.
        #expect(ids.first != first.id)
    }

    @Test func aPeekDoesntUseUpTheTurn() throws {
        var generator = SeededGenerator(seed: 9)
        var round = ShuffledRound<String>()
        let peeked = try #require(round.peek(from: set, using: &generator))
        #expect(round.position == 0)
        let again = try #require(round.peek(from: set, using: &generator))
        #expect(again == peeked)
        #expect(round.draw(from: set, using: &generator) == peeked)
        #expect(round.position == 1)
    }

    @Test func roundTripsThroughJSON() throws {
        var round = draws(6, from: set, seed: 4).round
        round.position = 2
        let decoded = try JSONDecoder().decode(ShuffledRound<String>.self, from: JSONEncoder().encode(round))
        #expect(decoded == round)
        var event = Event(name: "Cycle")
        event.layoutCycleIDs = ["strip", "polaroid"]
        event.layoutCycleRound = round
        let back = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(back.layoutCycleIDs == ["strip", "polaroid"])
        #expect(back.layoutCycleRound == round)
    }

    @Test func aRoundOfAnotherIDTypeWorks() {
        var generator = SeededGenerator(seed: 2)
        var round = ShuffledRound<Int>()
        let ids = (0..<9).compactMap { _ in round.draw(from: [1, 2, 3], using: &generator) }
        for start in stride(from: 0, to: 9, by: 3) { #expect(Set(ids[start..<start + 3]) == [1, 2, 3]) }
    }

    @Test func oldEventJSONDecodesWithCyclingOff() throws {
        let json = #"{"id":"11111111-1111-1111-1111-111111111111","name":"Old","layoutID":"heroAndTwo"}"#
        let event = try JSONDecoder().decode(Event.self, from: Data(json.utf8))
        #expect(event.layoutCycleIDs.isEmpty)
        #expect(event.layoutCycleRound == ShuffledRound())
        #expect(!LayoutCycle.isActive(event.layoutCycleIDs))
    }
}
