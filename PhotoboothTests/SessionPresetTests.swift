import Foundation
import Testing
@testable import PhotoboothPOC

@Suite(.serialized)
@MainActor
struct SessionPresetTests {
    @Test func defaultsAreCollagePlusBoomerangAndMessage() {
        let event = Event(name: "Party")
        #expect(event.primarySession == .collage)
        #expect(event.extraSessions == [.boomerang, .message])
    }

    @Test(arguments: [
        ("photo", SessionPreset.collage, [SessionPreset]()),
        ("gif", .boomerang, []),
        ("guestbook", .message, []),
        ("photoAndGif", .collage, [.boomerang]),
        ("photoAndGuestbook", .collage, [.message]),
        ("gifAndGuestbook", .boomerang, [.message]),
        ("all", .collage, [.boomerang, .message]),
        ("both", .collage, [.boomerang, .message]),
    ])
    func legacySessionKindsMapToPresets(raw: String, primary: SessionPreset, extras: [SessionPreset]) throws {
        let data = Data("{\"name\":\"Old\",\"sessionKinds\":\"\(raw)\"}".utf8)
        let event = try JSONDecoder().decode(Event.self, from: data)
        #expect(event.primarySession == primary)
        #expect(event.extraSessions == extras)
    }

    @Test func presetsRoundTripAndWinOverLegacyKinds() throws {
        var event = Event(name: "Round")
        event.primarySession = .single
        event.extraSessions = [.stopMotion]
        let decoded = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(decoded.primarySession == .single)
        #expect(decoded.extraSessions == [.stopMotion])
        #expect(decoded.sessionKinds == .photoAndGif)
    }

    @Test func decodingDropsDuplicatesAndTolerantOfUnknownValues() throws {
        let data = Data("{\"name\":\"X\",\"primarySession\":\"single\",\"extraSessions\":[\"single\",\"message\",\"message\"]}".utf8)
        let event = try JSONDecoder().decode(Event.self, from: data)
        #expect(event.extraSessions == [.message])
        let bad = Data("{\"name\":\"X\",\"primarySession\":\"hologram\"}".utf8)
        #expect(try JSONDecoder().decode(Event.self, from: bad).primarySession == .collage)
    }

    @Test func startGoesStraightToTheCountdown() async {
        let h = FlowHarness()
        h.flow.start(.collage)
        #expect(await h.clock.advance(until: { if case .countdown(1, _) = h.flow.screen { true } else { false } }, limit: .seconds(2)))
        #expect(h.flow.photoStyle == .collage)
    }

    @Test func startSingleBoomerangAndMessage() async {
        let h = FlowHarness { $0.extraSessions = [.single, .boomerang, .message] }
        h.flow.start(.single)
        #expect(h.flow.photoStyle == .single)
        #expect(h.flow.activeSession == .photo)
        h.flow.cancelSession()
        h.flow.start(.boomerang)
        #expect(h.flow.activeSession == .gif)
        #expect(h.flow.gifStyle == .boomerang)
        #expect(h.flow.screen != .gifChoice)
        h.flow.cancelSession()
        h.flow.start(.message)
        #expect(h.flow.activeSession == .guestbook)
    }

    @Test func startIgnoresPresetsTheEventDoesNotOffer() {
        let h = FlowHarness { $0.primarySession = .collage; $0.extraSessions = [] }
        h.flow.start(.message)
        #expect(h.flow.activeSession == nil)
        #expect(h.flow.screen == .attract)
    }

    @Test func messageIsHiddenWithoutACaptureCard() {
        let h = FlowHarness()
        h.recorder.isEnabled = false
        #expect(h.flow.primaryPreset == .collage)
        #expect(h.flow.extraPresets == [.boomerang])
        h.flow.start(.message)
        #expect(h.flow.activeSession == nil)
    }

    @Test func unavailablePrimaryFallsBackToFirstAvailableExtra() {
        let h = FlowHarness { $0.primarySession = .message; $0.extraSessions = [.boomerang] }
        h.recorder.isEnabled = false
        #expect(h.flow.primaryPreset == .boomerang)
        #expect(h.flow.extraPresets.isEmpty)
    }

    @Test func messageOnlyEventWithoutRecorderHasNoStartPreset() {
        let h = FlowHarness { $0.primarySession = .message; $0.extraSessions = [] }
        h.recorder.isEnabled = false
        #expect(h.flow.primaryPreset == nil)
        #expect(h.flow.extraPresets.isEmpty)
        h.flow.start(.collage)
        #expect(h.flow.activeSession == nil)
        h.recorder.isEnabled = true
        #expect(h.flow.primaryPreset == .message)
    }
}
