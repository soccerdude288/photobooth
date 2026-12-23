import Foundation
import Testing
@testable import PhotoboothPOC

struct GroupSizeTests {
    @Test func countsFallIntoBuckets() {
        #expect(GroupSizeBucket(count: 0) == nil)
        #expect(GroupSizeBucket(count: -1) == nil)
        #expect(GroupSizeBucket(count: 1) == .single)
        #expect(GroupSizeBucket(count: 2) == .small)
        #expect(GroupSizeBucket(count: 4) == .small)
        #expect(GroupSizeBucket(count: 5) == .large)
        #expect(GroupSizeBucket(count: 12) == .large)
    }

    @Test func bucketsChooseTheirAudience() {
        #expect(GroupSizeBucket.single.audience == .single)
        #expect(GroupSizeBucket.small.audience == .group)
        #expect(GroupSizeBucket.large.audience == .group)
    }

    @Test func noSamplesMeansUnknown() {
        let tracker = GroupSizeTracker()
        #expect(tracker.bucket(at: 0) == nil)
        #expect(tracker.bucket(at: 100) == nil)
    }

    @Test func theFirstBucketIsHeldBeforeItIsTrusted() {
        var tracker = GroupSizeTracker()
        tracker.record(count: 1, at: 0)
        #expect(tracker.bucket(at: 0) == nil)
        tracker.record(count: 1, at: 0.3)
        #expect(tracker.bucket(at: 0.3) == nil)
        tracker.record(count: 1, at: 0.5)
        #expect(tracker.bucket(at: 0.5) == .single)
    }

    @Test func aBiggerGroupTakesEffectOnItsFirstReading() {
        // Readings 1, 3: group at once (up fast), from a held single or from nothing yet.
        var tracker = GroupSizeTracker()
        for step in 0...4 { tracker.record(count: 1, at: Double(step) * 0.33) }
        #expect(tracker.bucket(at: 1.32) == .single)
        tracker.record(count: 3, at: 1.6)
        #expect(tracker.bucket(at: 1.6) == .small)
        tracker.record(count: 6, at: 1.9)
        #expect(tracker.bucket(at: 1.9) == .large)
        var fresh = GroupSizeTracker()
        fresh.record(count: 2, at: 0)
        #expect(fresh.bucket(at: 0) == .small)
    }

    @Test func aSmallerCountNeedsASteadySecondAndAHalf() {
        // Readings 3, then 1s: stays group until 1.5 s of steady 1s (down slow).
        var tracker = GroupSizeTracker()
        tracker.record(count: 3, at: 0)
        var time = 0.3
        while time < 1.75 {
            tracker.record(count: 1, at: time)
            #expect(tracker.bucket(at: time) == .small, "at \(time)")
            time += 0.3
        }
        tracker.record(count: 1, at: 1.85)
        #expect(tracker.bucket(at: 1.85) == .single)
    }

    @Test func aGroupReadingRestartsTheWaitToStepDown() {
        var tracker = GroupSizeTracker()
        tracker.record(count: 3, at: 0)
        tracker.record(count: 1, at: 0.3)
        tracker.record(count: 1, at: 1.2)
        // The group is seen again: the 1s before it don't count.
        tracker.record(count: 3, at: 1.5)
        tracker.record(count: 1, at: 1.85)
        tracker.record(count: 1, at: 3.0)
        #expect(tracker.bucket(at: 3.0) == .small)
        tracker.record(count: 1, at: 3.4)
        #expect(tracker.bucket(at: 3.4) == .single)
    }

    @Test func anUnsureReadingRestartsTheWaitToStepDown() {
        // A 0 (nobody found) is no evidence the group left.
        var tracker = GroupSizeTracker()
        tracker.record(count: 4, at: 0)
        tracker.record(count: 1, at: 0.3)
        tracker.record(count: 0, at: 1.0)
        tracker.record(count: 1, at: 1.3)
        tracker.record(count: 1, at: 2.0)
        #expect(tracker.bucket(at: 2.0) == .small)
        tracker.record(count: 1, at: 2.9)
        #expect(tracker.bucket(at: 2.9) == .single)
    }

    @Test func aStepDownLandsOnTheBiggestCountItSaw() {
        var tracker = GroupSizeTracker()
        tracker.record(count: 6, at: 0)
        for (index, count) in [1, 3, 1, 2, 1, 1].enumerated() { tracker.record(count: count, at: 0.32 * Double(index + 1)) }
        #expect(tracker.bucket(at: 1.92) == .small)
    }

    @Test func aSecondGuestDuringTheInitialHoldIsAGroup() {
        // A 1 during the initial hold followed by a 2: group, never a locked-in single.
        var tracker = GroupSizeTracker()
        tracker.record(count: 1, at: 0)
        #expect(tracker.bucket(at: 0) == nil)
        tracker.record(count: 2, at: 0.3)
        #expect(tracker.bucket(at: 0.3) == .small)
        tracker.record(count: 1, at: 0.6)
        #expect(tracker.bucket(at: 0.6) == .small)
    }

    @Test func boundariesAreCrossedAsDefined() {
        func settled(from: Int, to: Int) -> GroupSizeBucket? {
            var tracker = GroupSizeTracker()
            for step in 0...4 { tracker.record(count: from, at: Double(step) * 0.33) }
            var time = 1.5
            // Long enough for a step down (1.5 s) too.
            for _ in 0..<7 { tracker.record(count: to, at: time); time += 0.33 }
            return tracker.bucket(at: time - 0.33)
        }
        #expect(settled(from: 4, to: 5) == .large)
        #expect(settled(from: 5, to: 4) == .small)
        #expect(settled(from: 2, to: 1) == .single)
        #expect(settled(from: 1, to: 2) == .small)
        // Changes inside a bucket change nothing.
        #expect(settled(from: 2, to: 4) == .small)
        #expect(settled(from: 5, to: 9) == .large)
    }

    @Test func emptyReadingsKeepTheBucketBrieflyThenDropIt() {
        var tracker = GroupSizeTracker()
        for step in 0...4 { tracker.record(count: 2, at: Double(step) * 0.33) }
        tracker.record(count: 0, at: 1.5)
        #expect(tracker.bucket(at: 1.5) == .small)
        tracker.record(count: 0, at: 3.5)
        #expect(tracker.bucket(at: 3.5) == nil)
        // Readings that stop altogether go stale the same way.
        var quiet = GroupSizeTracker()
        for step in 0...4 { quiet.record(count: 2, at: Double(step) * 0.33) }
        #expect(quiet.bucket(at: 10) == nil)
    }

    @Test func resetForgetsTheBucket() {
        var tracker = GroupSizeTracker()
        for step in 0...4 { tracker.record(count: 2, at: Double(step) * 0.33) }
        tracker.reset()
        #expect(tracker.bucket(at: 1.5) == nil)
    }

    // MARK: Picking by bucket

    @Test func pickerUsesTheAudienceOfTheBucket() throws {
        var picker = PoseHintPicker(seed: 9)
        for (bucket, audience) in [(GroupSizeBucket.single, PoseHint.Audience.single), (.small, .group), (.large, .group)] {
            picker.reset()
            let picked = picker.next(kind: .pose, audience: bucket.audience)
            let hint = try #require(picked)
            #expect(hint.audience == audience)
        }
    }

    @MainActor
    private func firstHint(_ bucket: GroupSizeBucket?) async -> (hint: PoseHint?, source: FakeGroupSizeSource) {
        let h = FlowHarness { $0.poseHints = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let source = FakeGroupSizeSource(bucket: bucket)
        h.flow.groupSizeSource = source
        h.flow.poseHintPicker = PoseHintPicker(seed: 11)
        h.flow.startPhoto()
        for _ in 0..<40 {
            await h.clock.advance(by: .milliseconds(250))
            if case .countdown = h.flow.screen { return (h.flow.currentPoseHint, source) }
        }
        return (nil, source)
    }

    @MainActor
    @Test func aSoloGuestGetsASingleHint() async {
        let result = await firstHint(.single)
        #expect(result.hint?.audience == .single)
    }

    @MainActor
    @Test func fiveGuestsGetAGroupHint() async {
        let result = await firstHint(.large)
        #expect(result.hint?.audience == .group)
        #expect(result.hint?.figureCount ?? 0 >= 2)
    }

    @MainActor
    @Test func anUnknownSizeGetsAnAnyoneHintAfterTheHold() async {
        let h = FlowHarness { $0.poseHints = true; $0.firstShotCountdown = 5 }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.groupSizeSource = FakeGroupSizeSource(bucket: nil)
        h.flow.startPhoto()
        var heldAtStart = false
        var shownAt: Int?
        for _ in 0..<40 {
            await h.clock.advance(by: .milliseconds(250))
            guard case .countdown(1, let remaining) = h.flow.screen else { continue }
            if remaining == 5 { heldAtStart = h.flow.currentPoseHint == nil }
            if shownAt == nil, let hint = h.flow.currentPoseHint {
                shownAt = remaining
                #expect(hint.audience == .anyone)
            }
        }
        #expect(heldAtStart)
        // Held for the first second, then shown for the rest of the visible countdown.
        #expect(shownAt == 4)
    }

    @MainActor
    @Test func theFirstHintWaitsForReadingsThatArriveInTheFirstSecond() async {
        let h = FlowHarness { $0.poseHints = true; $0.firstShotCountdown = 5 }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let source = FakeGroupSizeSource(bucket: nil)
        h.flow.groupSizeSource = source
        h.flow.startPhoto()
        for _ in 0..<40 {
            await h.clock.advance(by: .milliseconds(250))
            if case .countdown(1, 5) = h.flow.screen { break }
        }
        #expect(h.flow.currentPoseHint == nil)
        source.bucket = .large
        await h.clock.advance(by: .milliseconds(1250))
        #expect(h.flow.currentPoseHint?.audience == .group)
    }

    @MainActor
    @Test func aGroupSteppingInMidCountdownGetsAGroupHintThatStays() async {
        let h = FlowHarness { $0.poseHints = true; $0.firstShotCountdown = 6 }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let source = FakeGroupSizeSource(bucket: .single)
        h.flow.groupSizeSource = source
        h.flow.poseHintPicker = PoseHintPicker(seed: 3)
        h.flow.startPhoto()
        for _ in 0..<40 {
            await h.clock.advance(by: .milliseconds(250))
            if case .countdown(1, 6) = h.flow.screen { break }
        }
        #expect(h.flow.currentPoseHint?.audience == .single)
        // A friend steps in: the next digit swaps in a group hint.
        source.bucket = .small
        await h.clock.advance(by: .milliseconds(1000))
        let group = h.flow.currentPoseHint
        #expect(group?.audience == .group)
        // The friend is hidden for a moment: the countdown keeps its group hint to the end.
        source.bucket = .single
        for _ in 0..<12 {
            await h.clock.advance(by: .milliseconds(250))
            guard case .countdown(1, let remaining) = h.flow.screen, remaining >= 2 else { continue }
            #expect(h.flow.currentPoseHint == group, "at \(remaining)")
        }
    }

    @MainActor
    @Test func aShortFirstCountdownDoesNotWait() async {
        let h = FlowHarness { $0.poseHints = true; $0.firstShotCountdown = 3 }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.groupSizeSource = FakeGroupSizeSource(bucket: nil)
        h.flow.startPhoto()
        for _ in 0..<40 {
            await h.clock.advance(by: .milliseconds(250))
            if case .countdown(1, 3) = h.flow.screen { break }
        }
        #expect(h.flow.currentPoseHint != nil)
    }

    @MainActor
    @Test func countingStartsOnAChoiceScreenAndStopsWhenItTimesOut() async {
        let h = FlowHarness { $0.poseHints = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let source = FakeGroupSizeSource(bucket: .single)
        h.flow.groupSizeSource = source
        h.flow.offerPhotoChoice()
        #expect(source.isSensing)
        _ = await h.trace(for: .seconds(120))
        #expect(h.flow.screen == .attract)
        #expect(!source.isSensing)
        #expect(source.startCount == 1)
    }

    @MainActor
    @Test func sensingRunsOnlyForTheSession() async {
        let h = FlowHarness { $0.poseHints = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let source = FakeGroupSizeSource(bucket: .small)
        h.flow.groupSizeSource = source
        h.flow.startPhoto()
        #expect(source.startCount == 0)
        await h.clock.advance(by: .seconds(1))
        #expect(source.isSensing)
        _ = await h.trace(for: .seconds(60))
        #expect(source.startCount == 1)
        #expect(source.stopCount == 1)
        #expect(!source.isSensing)
    }

    @MainActor
    @Test func sensingNeverStartsWithHintsOff() async {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let source = FakeGroupSizeSource(bucket: .small)
        h.flow.groupSizeSource = source
        h.flow.startPhoto()
        _ = await h.trace(for: .seconds(60))
        #expect(source.startCount == 0)
    }
}
