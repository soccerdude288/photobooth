import Foundation
import Testing
@testable import PhotoboothPOC

/// An Event that prints only when a guest taps Print on Review (`Event.printsOnRequest`). Print ends
/// Review as Done does; Done, auto-advance and walk-off queue nothing.
@Suite(.serialized)
@MainActor
struct PrintOnRequestTests {
    private func harness() -> FlowHarness { FlowHarness { $0.printsOnRequest = true } }

    private func toReview(_ h: FlowHarness, isTest: Bool = false) async {
        if isTest { h.flow.startPhoto(isTest: true) } else { h.flow.start(.collage) }
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
    }

    // MARK: The setting

    @Test func oldEventsDecodeWithItOffAndItRoundTrips() throws {
        let old = try JSONDecoder().decode(Event.self, from: Data(#"{"name":"Party","printingEnabled":true}"#.utf8))
        #expect(old.printingEnabled && !old.printsOnRequest)
        var event = Event(name: "Party", printingEnabled: true)
        event.printsOnRequest = true
        let back = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(back.printsOnRequest)
    }

    // MARK: The flow

    @Test func doneQueuesNoPrint() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        #expect(h.flow.printsOnRequest && h.flow.canRequestPrint)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.isEmpty)
        #expect(h.store.composites().count == 1)
        #expect(!h.store.eventLog.entries().map(\.kind).contains(.printEnqueued))
    }

    @Test func autoAdvanceQueuesNoPrint() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(120)))
        #expect(h.queue.items.isEmpty)
        #expect(h.store.composites().count == 1)
    }

    @Test func printQueuesOnePrintAndEndsReview() async {
        let h = FlowHarness {
            $0.printsOnRequest = true
            $0.copiesPerSession = 2
        }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        h.flow.requestPrint()
        await h.clock.settle()
        #expect(h.flow.screen != .review)
        #expect(h.queue.items.count == 1)
        #expect(h.queue.items.first?.copies == 2)
        #expect(h.store.eventLog.entries().map(\.kind).filter { $0 == .printEnqueued }.count == 1)
        // A second tap, or Done after it, changes nothing.
        h.flow.requestPrint()
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.count == 1)
    }

    @Test func aRetakeThenPrintQueuesOnlyTheNewOne() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        h.flow.retake()
        #expect(!h.flow.canRequestPrint)
        #expect(await h.clock.advance(until: { h.flow.screen != .review }, limit: .seconds(60)))
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        let shown = h.flow.currentComposite?.id
        h.flow.requestPrint()
        await h.clock.settle()
        #expect(h.queue.items.map(\.composite.id) == [shown].compactMap { $0 })
    }

    @Test func aPrinterThatIsNotReadyOffersNoPrint() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.printer.simulateOffline()
        await toReview(h)
        #expect(h.flow.isDigitalOnly)
        #expect(!h.flow.canRequestPrint)
        h.flow.requestPrint()
        await h.clock.settle()
        #expect(h.flow.screen == .review)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.isEmpty)
    }

    @Test func printingOffOffersNoPrint() async {
        let h = FlowHarness {
            $0.printingEnabled = false
            $0.printsOnRequest = true
        }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        #expect(!h.flow.printsOnRequest && !h.flow.canRequestPrint)
        h.flow.requestPrint()
        await h.clock.settle()
        #expect(h.flow.screen == .review)
        #expect(h.queue.items.isEmpty)
    }

    @Test func aTestSessionAlsoPrintsOnlyOnRequest() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h, isTest: true)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.isEmpty)
        await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(60))
        await toReview(h, isTest: true)
        h.flow.requestPrint()
        await h.clock.settle()
        #expect(h.queue.items.count == 1)
    }

    @Test func walkingOffQueuesNoPrint() async {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        h.flow.cancelSession()
        await h.clock.settle()
        #expect(h.queue.items.isEmpty)
        #expect(h.store.composites().count == 1)
    }

    @Test func anEventThatPrintsEveryPhotoStillPrintsOnDone() async {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        #expect(!h.flow.printsOnRequest && !h.flow.canRequestPrint)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.count == 1)
    }

    // MARK: The Remote

    @Test func theRemotesFinishSaysNothingPrints() {
        var snapshot = BoothSnapshot.sample(boothName: "Booth A")
        snapshot.now = .init(screen: "review", session: .photo, preset: .collage, isTest: false, shot: 3)
        snapshot.finishAction = .done
        snapshot.printsOnRequest = true
        #expect(RemoteDashboard.finishConfirmation(snapshot)?.message
                == "The photo is saved, as if the guest tapped Done. The booth skips Thank you.")
        let decoded = try? JSONDecoder().decode(BoothSnapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(decoded?.printsOnRequest == true)
    }
}
