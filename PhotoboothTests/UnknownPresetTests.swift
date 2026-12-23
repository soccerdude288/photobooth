import Foundation
import Testing
@testable import PhotoboothPOC

/// A Preset this build doesn't know (a newer build's) never fails a whole Event or Remote message.
@Suite(.serialized)
@MainActor
struct UnknownPresetTests {
    @Test func anEventDropsExtrasItDoesNotKnow() throws {
        let data = Data(#"{"name":"X","primarySession":"single","extraSessions":["single","futureThing","message"]}"#.utf8)
        let event = try JSONDecoder().decode(Event.self, from: data)
        #expect(event.primarySession == .single)
        #expect(event.extraSessions == [.message])
        let onlyUnknown = Data(#"{"name":"X","primarySession":"collage","extraSessions":["single","futureThing"]}"#.utf8)
        #expect(try JSONDecoder().decode(Event.self, from: onlyUnknown).extraSessions == [.single])
    }

    @Test func anUnknownPrimaryFallsBackToCollageAndKeepsTheExtras() throws {
        let data = Data(#"{"name":"X","primarySession":"futureThing","extraSessions":["boomerang"]}"#.utf8)
        let event = try JSONDecoder().decode(Event.self, from: data)
        #expect(event.primarySession == .collage)
        #expect(event.extraSessions == [.boomerang])
    }

    @Test func knownPresetsEncodeAsAPlainList() throws {
        struct Holder: Codable, Equatable { @KnownPresets var presets: [SessionPreset] }
        let data = try JSONEncoder().encode(Holder(presets: [.single, .message]))
        #expect(String(decoding: data, as: UTF8.self) == #"{"presets":["single","message"]}"#)
        #expect(try JSONDecoder().decode(Holder.self, from: Data(#"{"presets":["single","futureThing"]}"#.utf8)).presets == [.single])
    }

    @Test func aBoothStatusWithAnUnknownPresetDecodesOnTheRemote() throws {
        let snapshot = Self.snapshot()
        var json = try JSONSerialization.jsonObject(with: RemoteWire.encode(BoothToRemote.snapshot(snapshot))) as! [String: Any]
        // {"v":…,"body":{"snapshot":{"_0":{…}}}}
        var body = try #require(json["body"] as? [String: Any])
        var wrapped = try #require(body["snapshot"] as? [String: Any])
        var inner = try #require(wrapped["_0"] as? [String: Any])
        inner["offeredPresets"] = ["collage", "futureThing", "message"]
        var now = try #require(inner["now"] as? [String: Any])
        now["preset"] = "futureThing"
        now["session"] = "hologram"
        inner["now"] = now
        wrapped["_0"] = inner
        body["snapshot"] = wrapped
        json["body"] = body
        let data = try JSONSerialization.data(withJSONObject: json)
        guard case .message(.snapshot(let decoded)) = RemoteWire.decode(BoothToRemote.self, from: data) else {
            Issue.record("The snapshot didn't decode")
            return
        }
        #expect(decoded.offeredPresets == [.collage, .message])
        #expect(decoded.now.preset == nil)
        #expect(decoded.now.session == nil)
        #expect(decoded.now.screen == "countdown")
        #expect(decoded.now.shot == 1)
        #expect(decoded.eventName == "Jess's 30th")
    }

    @Test func theSnapshotStillRoundTripsWithEveryPreset() throws {
        var snapshot = Self.snapshot()
        snapshot.offeredPresets = SessionPreset.allCases
        let message = BoothToRemote.snapshot(snapshot)
        guard case .message(let decoded) = RemoteWire.decode(BoothToRemote.self, from: try RemoteWire.encode(message)) else {
            Issue.record("Didn't decode")
            return
        }
        #expect(decoded == message)
    }

    @Test func anUnknownStartSessionIsRefusedWithAReason() throws {
        let request = RemoteRequest(command: .startSession(.single))
        let known = try RemoteWire.encode(RemoteToBooth.command(request))
        // A known Preset decodes as a command and is never taken for an unknown one.
        #expect(RemoteWire.unknownPresetStart(in: known) == nil)
        let future = Data(String(decoding: known, as: UTF8.self).replacingOccurrences(of: #""single""#, with: #""futureThing""#).utf8)
        guard case .malformed = RemoteWire.decode(RemoteToBooth.self, from: future) else {
            Issue.record("Expected the command not to decode")
            return
        }
        let start = try #require(RemoteWire.unknownPresetStart(in: future))
        #expect(start.requestID == request.id)
        #expect(start.preset == "futureThing")

        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        var logged: [String] = []
        let host = RemoteHost(router: router, flow: h.flow, queue: h.queue, store: h.store, health: { DeviceHealth() },
                              photosIndex: h.photosIndex, clock: h.clock, log: { logged.append($0) })
        let reply = host.refuseUnknownPreset(start, from: "Sam's iPhone")
        #expect(reply.requestID == request.id)
        #expect(reply.result == .refused(.unknownPreset))
        #expect(h.flow.activeSession == nil)
        #expect(logged.contains { $0.contains("startSession(futureThing) → refused") })
    }

    @Test func otherUnreadableMessagesAreNotTakenForAStart() {
        let id = UUID().uuidString
        for json in [#"{"v":\#(RemoteProtocol.version),"body":{"command":{"_0":{"id":"\#(id)","command":{"somethingNew":{}}}}}}"#,
                     #"{"v":\#(RemoteProtocol.version - 1),"body":{"command":{"_0":{"id":"\#(id)","command":{"startSession":{"_0":"futureThing"}}}}}}"#,
                     "not json"] {
            #expect(RemoteWire.unknownPresetStart(in: Data(json.utf8)) == nil, "\(json)")
        }
    }

    static func snapshot() -> BoothSnapshot {
        BoothSnapshot(boothName: "Booth A", appVersion: "1.0 (1)", eventName: "Jess's 30th",
                      offeredPresets: [.collage, .message], sessionCount: 3, printingEnabled: false,
                      health: DeviceHealth(takenAt: Date(timeIntervalSince1970: 1_700_000_000)), level: .green, reason: nil,
                      mode: .guest,
                      now: .init(screen: "countdown", session: .photo, preset: .single, isTest: false, shot: 1),
                      queue: .init(isPaused: false, prints: []), sessionBlocker: .sessionInProgress)
    }
}
