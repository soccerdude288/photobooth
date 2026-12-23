import Foundation
import Testing
@testable import PhotoboothPOC

struct PoseHintTests {
    private enum PickerError: Error { case nothingPicked }

    /// `#require` can't wrap a mutating call, so the picker is read here.
    private func pick(_ picker: inout PoseHintPicker, kind: PoseHint.Kind, audience: PoseHint.Audience = .anyone) throws -> PoseHint {
        guard let hint = picker.next(kind: kind, audience: audience) else {
            throw PickerError.nothingPicked
        }
        return hint
    }

    private func pick(_ picker: inout PoseHintPicker, kind: PoseHint.Kind, bucket: GroupSizeBucket?) throws -> PoseHint {
        guard let hint = picker.next(kind: kind, bucket: bucket) else { throw PickerError.nothingPicked }
        return hint
    }

    /// `#expect` can't wrap a mutating call either.
    private func upgraded(_ picker: inout PoseHintPicker, _ shown: PoseHint, bucket: GroupSizeBucket?) -> PoseHint? {
        picker.upgrade(shown, bucket: bucket)
    }

    @Test func visibleUntilTheLastSecond() {
        #expect(PoseHintRules.isVisible(enabled: true, remaining: 5))
        #expect(PoseHintRules.isVisible(enabled: true, remaining: 2))
        #expect(!PoseHintRules.isVisible(enabled: true, remaining: 1))
        #expect(!PoseHintRules.isVisible(enabled: true, remaining: 0))
    }

    @Test func offMeansNeverVisible() {
        for remaining in 0...6 { #expect(!PoseHintRules.isVisible(enabled: false, remaining: remaining)) }
    }

    @Test func eventsDefaultToOffAndRoundTrip() throws {
        #expect(Event(name: "x").poseHints == false)
        // An Event saved before Pose hints existed has no key.
        let old = try JSONEncoder().encode(Event(name: "Old"))
        var object = try #require(JSONSerialization.jsonObject(with: old) as? [String: Any])
        object.removeValue(forKey: "poseHints")
        let legacy = try JSONDecoder().decode(Event.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(legacy.poseHints == false)

        var on = Event(name: "On")
        on.poseHints = true
        let back = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(on))
        #expect(back.poseHints)
    }

    @Test func samplerHitsKeyframesAndWraps() throws {
        let hint = PoseHintCatalog.handsUp
        let first = try #require(hint.keyframes.first), second = try #require(hint.keyframes.last)
        #expect(hint.poses(at: 0) == first)
        // Half a loop is the second of two keyframes.
        #expect(hint.poses(at: hint.loop / 2) == second)
        // A quarter of the way between them is partway, not either end.
        let mid = try #require(hint.poses(at: hint.loop / 4).first)
        #expect(mid != first[0] && mid != second[0])
        // Wraps from the last keyframe back to the first, and repeats each loop.
        #expect(hint.poses(at: hint.loop) == first)
        #expect(hint.poses(at: hint.loop * 3 + 0.1) == hint.poses(at: 0.1))
        #expect(hint.poses(at: -hint.loop / 2) == hint.poses(at: hint.loop / 2))
    }

    @Test func everyHintStaysInItsFrame() {
        for hint in PoseHintCatalog.all {
            #expect(hint.keyframes.allSatisfy { $0.count == hint.figureCount }, "\(hint.id) figure count")
            for step in 0...20 {
                for (index, pose) in hint.poses(at: hint.loop * Double(step) / 20).enumerated() {
                    for joint in pose.joints {
                        // Figures may reach a little into a neighbour's square when they hug.
                        #expect(joint.x > -0.15 && joint.x < 1.15 && joint.y >= 0 && joint.y <= 1,
                                "\(hint.id) figure \(index) at \(step)/20")
                    }
                }
            }
        }
    }

    @Test func loopsReadInAboutTwoSeconds() {
        for hint in PoseHintCatalog.all { #expect(hint.loop <= 2.0, "\(hint.id)") }
    }

    @Test func catalogHasEveryCellOfTheMatrix() {
        #expect(PoseHintCatalog.all.count >= 24)
        let ids = PoseHintCatalog.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        for kind in [PoseHint.Kind.pose, .dance] {
            for audience in [PoseHint.Audience.anyone, .single, .group] {
                #expect(PoseHintCatalog.hints(kind: kind, audience: audience).count >= 4, "\(kind) \(audience)")
            }
        }
        // Group hints show a group; the others one guest, and anyone hints add their chorus.
        #expect(PoseHintCatalog.all.filter { $0.audience == .group }.allSatisfy { $0.figureCount >= 2 })
        #expect(PoseHintCatalog.all.filter { $0.audience != .group }.allSatisfy { $0.figureCount == 1 })
        #expect(PoseHintCatalog.all.allSatisfy { $0.hasChorus == ($0.audience == .anyone) })
    }

    @Test func soloOnlyPosesAreNotInTheAnyoneSet() {
        // Flex is a solo show-off pose; a peace sign works for everyone.
        #expect(PoseHintCatalog.flex.audience == .single)
        #expect(PoseHintCatalog.peaceSign.audience == .anyone)
        // Every anyone pool can fill a 3-Shot Session without a repeat.
        for kind in [PoseHint.Kind.pose, .dance] {
            #expect(PoseHintCatalog.hints(kind: kind, audience: .anyone).count >= (kind == .pose ? 3 : 2), "\(kind)")
        }
    }

    @Test func aChorusKeepsTheLeadFigureBig() {
        // The lead is drawn at full height; the chorus only widens the drawing by 72 %.
        #expect(PoseHintCatalog.handsUp.span == 1.72)
        #expect(PoseHintCatalog.superhero.span == 1)
    }

    // MARK: Neutral fallback

    @Test func anUnknownGroupSizeOnlyEverPicksAnyoneHints() throws {
        for seed in 0..<20 as Range<UInt64> {
            var picker = PoseHintPicker(seed: seed)
            for _ in 0..<8 {
                picker.startCountdown()
                for kind in [PoseHint.Kind.pose, .dance] {
                    let hint = try pick(&picker, kind: kind, bucket: nil)
                    #expect(hint.audience == .anyone, "seed \(seed) \(hint.id)")
                }
            }
        }
    }

    @Test func aCountdownThatSawAGroupNeverPicksASingleHint() throws {
        var picker = PoseHintPicker(seed: 4)
        picker.startCountdown()
        let first = try pick(&picker, kind: .pose, bucket: .small)
        #expect(first.audience == .group)
        // The tracker steps down to a single guest (or loses the group) later in the same countdown.
        for bucket in [GroupSizeBucket.single, nil, .single] {
            let again = try pick(&picker, kind: .pose, bucket: bucket)
            #expect(again.audience == .group)
            let swapped = upgraded(&picker, again, bucket: bucket)
            #expect(swapped == nil)
        }
        // The next countdown starts over.
        picker.startCountdown()
        let solo = try pick(&picker, kind: .pose, bucket: .single)
        #expect(solo.audience == .single)
    }

    @Test func aGroupArrivingMidCountdownUpgradesTheHintOnce() throws {
        var picker = PoseHintPicker(seed: 2)
        picker.startCountdown()
        let unsure = try pick(&picker, kind: .pose, bucket: nil)
        #expect(unsure.audience == .anyone)
        let stillUnsure = upgraded(&picker, unsure, bucket: nil)
        let solo = upgraded(&picker, unsure, bucket: .single)
        #expect(stillUnsure == nil)
        #expect(solo == nil)
        let swapped = upgraded(&picker, unsure, bucket: .small)
        let group = try #require(swapped)
        #expect(group.audience == .group)
        #expect(group.kind == .pose)
        // Once it is a group hint it stays put, whatever the tracker says next.
        let after = upgraded(&picker, group, bucket: .single)
        #expect(after == nil)
        #expect(picker.used.contains(unsure.id))
    }

    @Test func aSingleHintGivesWayToAGroup() throws {
        var picker = PoseHintPicker(seed: 8)
        picker.startCountdown()
        let solo = try pick(&picker, kind: .dance, bucket: .single)
        #expect(solo.audience == .single)
        let swapped = upgraded(&picker, solo, bucket: .large)
        let group = try #require(swapped)
        #expect(group.audience == .group)
        #expect(group.kind == .dance)
    }

    // MARK: The 26

    @Test func aSeededThreeShotSessionNeverRepeatsForAnyBucket() throws {
        for bucket in [GroupSizeBucket?.none, .single, .small, .large] {
            for kind in [PoseHint.Kind.pose, .dance] {
                for seed in 0..<50 as Range<UInt64> {
                    var picker = PoseHintPicker(seed: seed)
                    var shown: [String] = []
                    for _ in 1...3 {
                        picker.startCountdown()
                        shown.append(try pick(&picker, kind: kind, bucket: bucket).id)
                    }
                    #expect(Set(shown).count == 3, "\(String(describing: bucket)) \(kind) seed \(seed): \(shown)")
                }
            }
        }
    }

    @Test func titlesFitBesideTheRing() {
        // The caption is about 206 pt wide on the booth and 126 pt on a phone (scaling down to 70 %).
        for hint in PoseHintCatalog.all { #expect(hint.title.count <= 16, "\(hint.id)") }
    }

    @Test func everyKeyIndexNamesAKeyframe() {
        for hint in PoseHintCatalog.all {
            #expect(hint.keyframes.indices.contains(hint.keyIndex), "\(hint.id)")
            #expect(hint.keyframes.count >= 2, "\(hint.id) moves")
        }
    }

    @Test func handShapesTakeTheNearerKeyframe() {
        var a = StickPose.standing, b = StickPose.standing
        b.rightHandShape = .peace
        b.mouthOpen = true
        #expect(a.blended(to: b, 0.4).rightHandShape == .plain)
        #expect(a.blended(to: b, 0.6).rightHandShape == .peace)
        #expect(a.blended(to: b, 0.6).mouthOpen)
        a.leftHandShape = .open
        #expect(a.blended(to: b, 0.2).leftHandShape == .open)
        #expect(a.blended(to: b, 0.8).leftHandShape == .plain)
    }

    @Test func previewHintWrapsOverTheAnyoneOnes() throws {
        let poses = PoseHintCatalog.hints(kind: .pose, audience: .anyone)
        #expect(PoseHintCatalog.hint(kind: .pose, index: 0) == poses[0])
        #expect(PoseHintCatalog.hint(kind: .pose, index: poses.count) == poses[0])
        #expect(PoseHintCatalog.hint(kind: .pose, index: -1) == poses.last)
    }

    // MARK: Picker

    @Test func pickerNeverRepeatsWhileAnUnusedHintRemains() throws {
        for seed in 0..<20 as Range<UInt64> {
            var picker = PoseHintPicker(seed: seed)
            let pool = PoseHintCatalog.hints(kind: .pose, audience: .anyone)
            var picked: [String] = []
            for _ in 0..<pool.count {
                let hint = try pick(&picker, kind: .pose)
                picked.append(hint.id)
            }
            #expect(Set(picked).count == pool.count, "seed \(seed)")
        }
    }

    @Test func pickerStartsAPoolOverWithoutRepeatingTheLastHint() throws {
        var picker = PoseHintPicker(seed: 7)
        let pool = PoseHintCatalog.hints(kind: .dance, audience: .anyone)
        var previous: String?
        for _ in 0..<(pool.count * 5) {
            let hint = try pick(&picker, kind: .dance)
            #expect(hint.id != previous)
            previous = hint.id
        }
    }

    @Test func sameSeedSameOrderAndKindsNeverMix() throws {
        var a = PoseHintPicker(seed: 42), b = PoseHintPicker(seed: 42)
        for _ in 0..<12 {
            let x = try pick(&a, kind: .pose), y = try pick(&b, kind: .pose)
            #expect(x.id == y.id)
            #expect(x.kind == .pose)
            let dance = try pick(&a, kind: .dance)
            #expect(dance.kind == .dance)
            _ = b.next(kind: .dance)
        }
    }

    @Test func audienceSetsAreRespectedWithAnyoneAsFallback() throws {
        var picker = PoseHintPicker(seed: 1)
        let single = try pick(&picker, kind: .pose, audience: .single)
        let group = try pick(&picker, kind: .dance, audience: .group)
        #expect(single.audience == .single)
        #expect(group.audience == .group)
        // A catalog with no group hints falls back to the anyone ones.
        var sparse = PoseHintPicker(seed: 1, catalog: PoseHintCatalog.anyone)
        let fallback = try pick(&sparse, kind: .pose, audience: .group)
        #expect(fallback.audience == .anyone)
        // Nothing of that kind at all.
        var empty = PoseHintPicker(seed: 1, catalog: [])
        let none = empty.next(kind: .pose)
        #expect(none == nil)
    }

    @Test func resetForgetsTheSession() throws {
        var picker = PoseHintPicker(seed: 3)
        _ = picker.next(kind: .pose)
        #expect(!picker.used.isEmpty)
        picker.reset()
        #expect(picker.used.isEmpty)
    }

    // MARK: Session

    /// The hint on each countdown screen as a Session runs.
    @MainActor
    private func hintsSeen(_ h: FlowHarness, for duration: Duration) async -> [Int: String] {
        var seen: [Int: String] = [:]
        let start = h.clock.elapsed
        while h.clock.elapsed - start < duration {
            await h.clock.advance(by: .milliseconds(250))
            if case .countdown(let shot, _) = h.flow.screen, let hint = h.flow.currentPoseHint {
                if let before = seen[shot] { #expect(before == hint.id, "Shot \(shot) changed its hint") }
                seen[shot] = hint.id
            }
        }
        return seen
    }

    @MainActor
    @Test func aThreeShotSessionShowsThreeDifferentHints() async {
        let h = FlowHarness { $0.poseHints = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.poseHintPicker = PoseHintPicker(seed: 5)
        h.flow.startPhoto()
        let seen = await hintsSeen(h, for: .seconds(40))
        #expect(seen.keys.sorted() == [1, 2, 3])
        #expect(Set(seen.values).count == 3)
    }

    @MainActor
    @Test func hintsAreOffUnlessTheEventTurnsThemOn() async {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.startPhoto()
        let seen = await hintsSeen(h, for: .seconds(40))
        #expect(seen.isEmpty)
        #expect(h.flow.currentPoseHint == nil)
    }

    @MainActor
    @Test func aGifCountdownGetsOneDanceHint() async {
        let h = FlowHarness { $0.poseHints = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.chooseGif(.stopMotion, isTest: true)
        await h.clock.advance(by: .milliseconds(250))
        #expect(h.flow.currentPoseHint?.kind == .dance)
    }
}
