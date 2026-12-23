import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

@MainActor
struct AttractRecentsTests {
    private func composite(_ seconds: Double, test: Bool = false) -> Composite {
        Composite(createdAt: Date(timeIntervalSince1970: seconds), layoutPreset: .heroAndTwo,
                  fileURL: URL(fileURLWithPath: "/tmp/c\(seconds).jpg"), isTest: test)
    }

    private func gif(_ seconds: Double, test: Bool = false) -> Gif {
        Gif(createdAt: Date(timeIntervalSince1970: seconds), style: .boomerang,
            fileURL: URL(fileURLWithPath: "/tmp/g\(seconds).gif"), isTest: test)
    }

    private let stub: @Sendable (RecentItem) -> RecentMedia? = { _ in RecentMedia(frames: [UIImage()]) }

    private func model(clock: TestClock, showcase: Bool = true) async -> AttractRecentsModel {
        let m = AttractRecentsModel(clock: clock, loader: stub)
        m.apply(showRecents: true, showcase: showcase)
        await m.refresh(composites: [composite(1), composite(3)], gifs: [gif(2)])
        return m
    }

    @Test func selectionIsNewestFirstAndSkipsTests() {
        let items = RecentItem.select(composites: [composite(1), composite(5, test: true), composite(4)],
                                      gifs: [gif(3), gif(9, test: true), gif(2)])
        #expect(items.map(\.createdAt.timeIntervalSince1970) == [4, 3, 2, 1])
        #expect(items.map(\.kind) == [.composite, .gif, .gif, .composite])
    }

    @Test func selectionIsBounded() {
        let many = (1...20).map { composite(Double($0)) }
        #expect(RecentItem.select(composites: many, gifs: [], limit: 6).count == 6)
        #expect(RecentItem.select(composites: many, gifs: [], limit: 6).first?.createdAt.timeIntervalSince1970 == 20)
        #expect(RecentItem.select(composites: [], gifs: []).isEmpty)
    }

    @Test func rotatesEveryFourSeconds() async {
        let clock = TestClock()
        let m = await model(clock: clock)
        let task = Task { await m.run() }
        defer { task.cancel() }
        #expect(m.index == 0)
        await clock.advance(by: .seconds(3))
        #expect(m.index == 0)
        await clock.advance(by: .seconds(1))
        #expect(m.index == 1)
        await clock.advance(by: .seconds(8))
        #expect(m.index == 0) // wrapped around three items
    }

    @Test func nothingToShowStaysHidden() async {
        let clock = TestClock()
        let m = AttractRecentsModel(clock: clock, loader: stub)
        await m.refresh(composites: [], gifs: [])
        let task = Task { await m.run() }
        defer { task.cancel() }
        await clock.advance(by: .seconds(120))
        #expect(m.current == nil)
        #expect(!m.showcaseActive)
    }

    @Test func itemsThatFailToDecodeAreSkipped() async {
        let m = AttractRecentsModel(clock: TestClock(), loader: { $0.kind == .gif ? nil : RecentMedia(frames: [UIImage()]) })
        await m.refresh(composites: [composite(1)], gifs: [gif(2)])
        #expect(m.items.count == 1)
        #expect(m.items.first?.kind == .composite)
    }

    @Test func settingOffHidesEverything() async {
        let m = await model(clock: TestClock())
        m.apply(showRecents: false, showcase: true)
        #expect(m.current == nil)
        m.apply(showRecents: true, showcase: true)
        #expect(m.current != nil)
    }

    @Test func showcaseStartsAfterIdleAndEndsByItself() async {
        let clock = TestClock()
        let m = await model(clock: clock)
        let task = Task { await m.run() }
        defer { task.cancel() }
        await clock.advance(by: .seconds(59))
        #expect(m.mode == .strip)
        await clock.advance(by: .seconds(1))
        #expect(m.mode == .showcase)
        await clock.advance(by: .seconds(14))
        #expect(m.mode == .showcase)
        await clock.advance(by: .seconds(1))
        #expect(m.mode == .strip)
        // And the idle clock restarts.
        await clock.advance(by: .seconds(59))
        #expect(m.mode == .strip)
        await clock.advance(by: .seconds(1))
        #expect(m.mode == .showcase)
    }

    @Test func touchReturnsToLiveViewAndRestartsIdle() async {
        let clock = TestClock()
        let m = await model(clock: clock)
        let task = Task { await m.run() }
        defer { task.cancel() }
        await clock.advance(by: .seconds(60))
        #expect(m.mode == .showcase)
        m.touched()
        #expect(m.mode == .strip)
        await clock.advance(by: .seconds(59))
        #expect(m.mode == .strip)
        await clock.advance(by: .seconds(1))
        #expect(m.mode == .showcase)
    }

    @Test func touchInStripPostponesShowcase() async {
        let clock = TestClock()
        let m = await model(clock: clock)
        let task = Task { await m.run() }
        defer { task.cancel() }
        await clock.advance(by: .seconds(40))
        m.touched()
        await clock.advance(by: .seconds(40))
        #expect(m.mode == .strip)
        await clock.advance(by: .seconds(20))
        #expect(m.mode == .showcase)
    }

    @Test func showcaseOffNeverShowcases() async {
        let clock = TestClock()
        let m = await model(clock: clock, showcase: false)
        let task = Task { await m.run() }
        defer { task.cancel() }
        await clock.advance(by: .seconds(300))
        #expect(m.mode == .strip)
        #expect(m.current != nil)
    }

    @Test func eventSettingsDefaultOnAndDecodeFromOldEvents() throws {
        #expect(Event(name: "x").showRecentOnStart)
        #expect(Event(name: "x").showcaseWhenIdle)
        let old = try JSONDecoder().decode(Event.self, from: Data(#"{"name":"Old"}"#.utf8))
        #expect(old.showRecentOnStart && old.showcaseWhenIdle)
        var off = Event(name: "x")
        off.showRecentOnStart = false
        let round = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(off))
        #expect(!round.showRecentOnStart)
    }
}
