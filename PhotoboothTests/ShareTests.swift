import Foundation
import Testing
@testable import PhotoboothPOC

@Suite(.serialized)
@MainActor
struct ShareTests {
    // MARK: Email validation

    @Test func acceptsOrdinaryAddresses() {
        for address in ["a@b.co", "jess.smith+party@example.com", "o'brien@mail.example.org", "x_y-z@sub.domain.io", "1@2.nl"] {
            #expect(EmailAddress.isValid(address), "\(address)")
        }
    }

    @Test func rejectsBadShapes() {
        let bad = ["", "plain", "a@b", "a@b.", "@b.com", "a@@b.com", "a b@c.com", "a@b c.com", "a@.com", "a@b..com",
                   "a..b@c.com", "a.@c.com", ".a@c.com", "a@-b.com", "a@b-.com", "a@b.c", "a@b.c1", "a@b,com",
                   "=cmd@x.com", "+1@x.com", "-a@x.com", "a@b.com.", String(repeating: "a", count: 65) + "@x.com"]
        for address in bad {
            #expect(!EmailAddress.isValid(address), "\(address)")
        }
    }

    @Test func normalizingTrimsAndLowercases() {
        #expect(EmailAddress.normalized("  Jess@Example.COM \n") == "jess@example.com")
        #expect(EmailAddress.normalized("nope") == nil)
    }

    // MARK: ShareRecords

    private func makeStore() -> EventStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShareTests-\(UUID().uuidString)")
        return EventStore(rootURL: root, defaults: UserDefaults(suiteName: "ShareTests-\(UUID().uuidString)")!)
    }

    @Test func recordsPersistAcrossStoreInstances() throws {
        let store = makeStore()
        let id = store.event.id
        let first = ShareRecord(email: "a@b.co", fileName: "one.jpg", kind: .photo, eventID: id,
                                createdAt: Date(timeIntervalSince1970: 1_000))
        let second = ShareRecord(email: "c@d.org", fileName: "two.gif", kind: .gif, eventID: id,
                                 createdAt: Date(timeIntervalSince1970: 500))
        try store.addShareRecord(first)
        try store.addShareRecord(second)
        #expect(store.shareRecordCount(forEvent: id) == 2)

        let reopened = EventStore(rootURL: store.rootURL, defaults: UserDefaults(suiteName: "ShareTests-\(UUID().uuidString)")!)
        #expect(reopened.shareRecords(forEvent: id) == [second, first])
        #expect(reopened.shareRecordCount(forEvent: UUID()) == 0)
    }

    @Test func recordsBelongToTheirEvent() throws {
        let store = makeStore()
        let old = store.event.id
        try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: "x.jpg", kind: .photo, eventID: old))
        let fresh = store.startNewEvent(named: "Next")
        #expect(store.shareRecordCount(forEvent: fresh.id) == 0)
        #expect(store.shareRecordCount(forEvent: old) == 1)
    }

    @Test func csvHasHeaderRowsAndEscaping() {
        let records = [
            ShareRecord(email: "b@x.com", fileName: "two.jpg", kind: .photo, eventID: UUID(), createdAt: Date(timeIntervalSince1970: 86_400)),
            ShareRecord(email: "a@x.com", fileName: "we\"ird,name.jpg", kind: .photo, eventID: UUID(), createdAt: Date(timeIntervalSince1970: 0)),
        ]
        let lines = ShareRecordCSV.make(from: records).components(separatedBy: "\r\n")
        #expect(lines == ["email,file name,time",
                          "a@x.com,\"we\"\"ird,name.jpg\",1970-01-01T00:00:00Z",
                          "b@x.com,two.jpg,1970-01-02T00:00:00Z", ""])
    }

    @Test func exportIncludesEmailsCSVWithoutTestSessions() throws {
        let store = makeStore()
        _ = try store.saveComposite(jpegData: Data(repeating: 1, count: 2000), preset: .heroAndTwo)
        try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: "x.jpg", kind: .photo, eventID: store.event.id))
        let zip = try store.exportArchive(forEvent: store.event.id)
        let bytes = try Data(contentsOf: zip)
        #expect(bytes.range(of: Data("emails.csv".utf8)) != nil)
        #expect(bytes.range(of: Data("ShareRecords.json".utf8)) != nil)
    }

    @Test func csvFileIsWrittenIntoFolder() throws {
        let store = makeStore()
        try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: "x.jpg", kind: .photo, eventID: store.event.id))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("csv-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try store.writeEmailsCSV(forEvent: store.event.id, into: folder)
        let text = try String(contentsOf: folder.appendingPathComponent("emails.csv"), encoding: .utf8)
        #expect(text.hasPrefix("email,file name,time\r\na@b.co,x.jpg,"))
    }

    // MARK: Guest hold

    /// Runs a Session to Review and returns the harness, with Review's timer already running.
    private func harnessAtReview() async -> FlowHarness {
        let h = FlowHarness()
        h.flow.startPhoto()
        _ = await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60))
        return h
    }

    @Test func holdPausesReviewAndResumesWithFreshTime() async {
        let h = await harnessAtReview()
        #expect(h.flow.screen == .review)
        await h.clock.advance(by: .seconds(4))
        h.flow.beginGuestHold()
        #expect(h.flow.isGuestHolding)
        // Well past the 10 s Review would have taken: still here.
        await h.clock.advance(by: .seconds(40))
        #expect(h.flow.screen == .review)

        h.flow.endGuestHold()
        #expect(!h.flow.isGuestHolding)
        await h.clock.advance(by: .seconds(7))
        #expect(h.flow.screen == .review)
        await h.clock.advance(by: .seconds(2))
        #expect(h.flow.screen == .thankYou)
    }

    @Test func touchesKeepTheHoldAlive() async {
        let h = await harnessAtReview()
        h.flow.beginGuestHold()
        for _ in 0..<5 {
            await h.clock.advance(by: .seconds(40))
            h.flow.noteGuestTouch()
        }
        #expect(h.flow.isGuestHolding)
        #expect(h.flow.screen == .review)
    }

    @Test func abandonedHoldExpiresAfterTheCapThenReviewContinues() async {
        let h = await harnessAtReview()
        h.flow.beginGuestHold()
        await h.clock.advance(by: .seconds(44))
        #expect(h.flow.isGuestHolding)
        await h.clock.advance(by: .seconds(2))
        #expect(!h.flow.isGuestHolding)
        #expect(h.flow.screen == .review)
        await h.clock.advance(by: .seconds(9))
        #expect(h.flow.screen == .thankYou)
    }

    @Test func holdIsIgnoredOutsideReview() {
        let h = FlowHarness()
        h.flow.beginGuestHold()
        #expect(!h.flow.isGuestHolding)
    }

    @Test func holdDoesNotChangeNormalReviewLength() async {
        let h = await harnessAtReview()
        await h.clock.advance(by: h.flow.reviewDuration - .seconds(1))
        #expect(h.flow.screen == .review)
        await h.clock.advance(by: .seconds(2))
        #expect(h.flow.screen == .thankYou)
    }
}
