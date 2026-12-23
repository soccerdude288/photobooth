import AVFoundation
import Foundation
import Testing
@testable import PhotoboothPOC

/// The jump scare: the Event setting, the seeded decision and the
/// scare's moment in the last countdown.
@Suite(.serialized)
@MainActor
struct JumpScareTests {
    // MARK: The decision

    @Test func offNeverScaresEvenWhenArmed() {
        var generator = SeededGenerator(seed: 1)
        for _ in 0..<500 {
            #expect(!JumpScare.decide(.off, armed: false, using: &generator))
            #expect(!JumpScare.decide(.off, armed: true, using: &generator))
        }
    }

    @Test func remoteOnlyScaresOnlyWhenArmed() {
        var generator = SeededGenerator(seed: 2)
        for _ in 0..<500 {
            #expect(!JumpScare.decide(.remoteOnly, armed: false, using: &generator))
            #expect(JumpScare.decide(.remoteOnly, armed: true, using: &generator))
        }
    }

    @Test(arguments: [(JumpScare.oneIn12, 12), (.oneIn8, 8), (.oneIn4, 4)])
    func oddsScareAboutOneInN(setting: JumpScare, n: Int) {
        var generator = SeededGenerator(seed: 3)
        let sessions = 12_000
        let scared = (0..<sessions).filter { _ in JumpScare.decide(setting, armed: false, using: &generator) }.count
        let expected = Double(sessions) / Double(n)
        #expect(abs(Double(scared) - expected) < expected * 0.1, "\(scared) of \(sessions) for 1 in \(n)")
        // Armed always scares.
        for _ in 0..<100 { #expect(JumpScare.decide(setting, armed: true, using: &generator)) }
    }

    @Test func aSeedGivesTheSameRunOfSessions() {
        func run(seed: UInt64) -> [Bool] {
            var generator = SeededGenerator(seed: seed)
            return (0..<64).map { _ in JumpScare.decide(.oneIn4, armed: false, using: &generator) }
        }
        #expect(run(seed: 42) == run(seed: 42))
        #expect(run(seed: 42).contains(true))
        #expect(run(seed: 42) != run(seed: 43))
    }

    // MARK: The Event setting

    @Test func oldEventsDecodeWithTheScareOff() throws {
        var event = Event(name: "Jess's Party")
        event.jumpScare = .oneIn8
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(event)) as? [String: Any])
        #expect(json["jumpScare"] as? String == "oneIn8")
        json["jumpScare"] = nil
        let old = try JSONDecoder().decode(Event.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.jumpScare == .off)
        #expect(old.name == "Jess's Party")
        // A value from a later build reads as Off rather than failing the Event.
        json["jumpScare"] = "oneIn100"
        let later = try JSONDecoder().decode(Event.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(later.jumpScare == .off)
        #expect(Event(name: "New").jumpScare == .off)
    }

    @Test(arguments: JumpScare.allCases)
    func theSettingRoundTrips(setting: JumpScare) throws {
        var event = Event(name: "Halloween")
        event.jumpScare = setting
        let decoded = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(decoded.jumpScare == setting)
        #expect(decoded == event)
    }

    // MARK: The scare in the countdown

    /// What the booth had done when the scare started.
    private struct Moment {
        var shot: Int
        var at: Duration
        var focusCalls: Int
        var shotsStarted: Int
        var screen: GuestScreen
    }

    private func harness(_ setting: JumpScare, seed: UInt64 = 7) -> (FlowHarness, () -> [Moment]) {
        let h = FlowHarness { $0.jumpScare = setting }
        h.flow.scareGenerator = SeededGenerator(seed: seed)
        var moments: [Moment] = []
        h.flow.onScare = { [unowned h] in
            moments.append(Moment(shot: h.flow.currentShot, at: h.clock.elapsed,
                                  focusCalls: h.camera.focusCalls.filter { $0 }.count,
                                  shotsStarted: h.camera.shotStartTimes.count, screen: h.flow.screen))
            #expect(h.flow.scareShowing)
        }
        return (h, { moments })
    }

    @Test(arguments: [Duration.zero, .milliseconds(300)])
    func theScareStartsAfterFocusAndBeforeTheLastShotOnly(shutterLead: Duration) async throws {
        let (h, moments) = harness(.remoteOnly)
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.camera.shutterLead = shutterLead
        #expect(h.flow.armScare())
        h.flow.startPhoto(style: .collage)
        #expect(h.flow.shotCount == 3)
        var showing: [Bool] = []
        #expect(await h.clock.advance(until: {
            showing.append(h.flow.scareShowing)
            return h.flow.screen == .shotMoment(shot: 3)
        }, step: .milliseconds(50), limit: .seconds(30)))
        // Cleared with the flash: Shot moment never has the face.
        #expect(!h.flow.scareShowing)
        let moment = try #require(moments().first)
        #expect(moments().count == 1)
        #expect(moment.shot == 3)
        #expect(moment.screen == .countdown(shot: 3, remaining: 1))
        // The half-press for Shot 3 came first; its takeShot() hadn't.
        #expect(moment.focusCalls == 3)
        #expect(moment.shotsStarted == 2)
        // It leads the shutter by `scareLead`.
        let fired = try #require(h.camera.shotStartTimes.last)
        #expect(h.camera.shotStartTimes.count == 3)
        #expect(fired - moment.at == h.flow.timings.scareLead)
        #expect(showing.contains(true))
        // The arm is used up.
        #expect(!h.flow.isScareArmed)
    }

    @Test func aSingleSessionScaresItsOnlyShot() async throws {
        let (h, moments) = harness(.remoteOnly)
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.armScare()
        h.flow.startPhoto(style: .single)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        #expect(moments().map(\.shot) == [1])
        #expect(moments().first?.focusCalls == 1)
        #expect(moments().first?.shotsStarted == 0)
    }

    @Test func aGifSessionNeverScaresAndKeepsTheArm() async {
        let (h, moments) = harness(.oneIn4)
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.armScare()
        h.flow.offerGifChoice()
        h.flow.chooseGif(.boomerang)
        #expect(h.flow.activeSession == .gif)
        #expect(await h.clock.advance(until: { h.flow.screen == .gifReview }, limit: .seconds(30)))
        #expect(!h.flow.scareShowing)
        #expect(moments().isEmpty)
        #expect(h.flow.isScareArmed)
    }

    @Test func remoteOnlyUnarmedNeverScares() async {
        let (h, moments) = harness(.remoteOnly)
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.startPhoto(style: .collage)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        #expect(moments().isEmpty)
    }

    @Test func offRefusesToArmAndNeverScares() async {
        let (h, moments) = harness(.off)
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        #expect(!h.flow.armScare())
        #expect(!h.flow.isScareArmed)
        h.flow.startPhoto(style: .single)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        #expect(moments().isEmpty)
    }

    @Test func aRetakeIsNotScaredAgain() async {
        let (h, moments) = harness(.remoteOnly)
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.armScare()
        h.flow.startPhoto(style: .single)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        h.flow.retake()
        await h.clock.settle()
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        #expect(h.camera.shotStartTimes.count == 2)
        #expect(moments().count == 1)
    }

    @Test func aCancelledSessionLeavesTheArmForTheNext() async {
        let (h, moments) = harness(.remoteOnly)
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.armScare()
        h.flow.startPhoto(style: .collage)
        await h.clock.advance(by: .seconds(2))
        h.flow.cancelByGuest()
        #expect(h.flow.screen == .attract)
        #expect(h.flow.isScareArmed)
        h.flow.startPhoto(style: .single)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        #expect(moments().count == 1)
        #expect(!h.flow.isScareArmed)
    }

    @Test func anArmDuringASessionWaitsForTheNextOne() async {
        let (h, moments) = harness(.remoteOnly)
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.startPhoto(style: .single)
        await h.clock.advance(by: .seconds(1))
        #expect(h.flow.armScare())
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        #expect(moments().isEmpty)
        #expect(h.flow.isScareArmed)
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(30)))
        h.flow.startPhoto(style: .single)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        #expect(moments().count == 1)
    }

    @Test func aTestSessionMayScare() async {
        let (h, moments) = harness(.remoteOnly)
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.armScare()
        h.flow.startPhoto(style: .single, isTest: true)
        #expect(h.flow.isTestSession)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        #expect(moments().count == 1)
    }

    @Test func randomOddsScareSomeSessionsOnTheirOwn() async {
        let (h, moments) = harness(.oneIn4, seed: 11)
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        var expected = SeededGenerator(seed: 11)
        var planned = 0
        for _ in 0..<16 {
            if JumpScare.decide(.oneIn4, armed: false, using: &expected) { planned += 1 }
            h.flow.startPhoto(style: .single)
            #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
            h.flow.finishReview()
            #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(30)))
        }
        #expect(moments().count == planned)
        #expect(planned > 0 && planned < 16)
    }

    @Test func theStingIsALoudValidWav() {
        let wav = PhotoSounds.scareSting(duration: 1.5)
        #expect(wav.prefix(4) == Data("RIFF".utf8))
        let bytes = [UInt8](wav.dropFirst(44))
        let samples = stride(from: 0, to: bytes.count - 1, by: 2).map { Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8) }
        #expect(samples.count == 44_100 * 3 / 2)
        let peak = samples.map { abs(Int($0)) }.max() ?? 0
        #expect(peak > Int(Int16.max) * 8 / 10)
        // AVAudioPlayer takes it (a rejected WAV would leave the scare silent).
        let player = try? AVAudioPlayer(data: wav)
        #expect(player != nil)
        #expect(abs((player?.duration ?? 0) - 1.5) < 0.05)
    }

    @Test func thePreviewPinsTheLastCountdownWithTheFace() {
        let h = FlowHarness { $0.jumpScare = .oneIn8 }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.pinJumpScare()
        #expect(h.flow.scareShowing)
        #expect(h.flow.screen == .countdown(shot: h.flow.shotCount, remaining: 1))
    }
}
