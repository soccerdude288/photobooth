import Foundation
import Testing
@testable import PhotoboothPOC

/// When the printer isn't ready the Photo Session queues
/// no Print and the guest copy goes digital.
@Suite(.serialized)
@MainActor
struct PrintDecisionTests {
    private func decide(printing: Bool = true, configured: Bool = true, status: PrinterStatus = .ready,
                        reported: Bool = true, paused: Bool = false) -> PrintDecision {
        PrintDecision.decide(printingEnabled: printing, printerConfigured: configured, status: status,
                             hasReported: reported, queuePaused: paused)
    }

    // MARK: The pure rule

    @Test func aReadyPrinterPrints() {
        #expect(decide() == .print)
    }

    @Test(arguments: [PrinterStatus.offline, .outOfPaper, .outOfInk])
    func aPrinterThatIsNotReadyIsDigital(status: PrinterStatus) {
        #expect(decide(status: status) == .digital)
    }

    @Test func lowPaperIsStillReady() {
        // Low paper is a Status Light warning, not a printer status: the printer says ready.
        let health = DeviceHealth(printerStatus: .ready, paperRemaining: 2)
        #expect(decide(status: health.printerStatus) == .print)
        #expect(PrintDecision.remoteReasons(StatusRules.reasons(for: health), health: health, printingEnabled: true)
            .map(\.message) == ["Paper is low: 2 of 18 left"])
    }

    @Test(arguments: [PrinterStatus.offline, .outOfPaper, .outOfInk])
    func aPrinterThatHasNotReportedYetCountsAsReady(status: PrinterStatus) {
        #expect(decide(status: status, reported: false) == .print)
    }

    @Test(arguments: [PrinterStatus.offline, .outOfPaper, .outOfInk, .ready])
    func anOperatorPausedQueueStillQueues(status: PrinterStatus) {
        #expect(decide(status: status, paused: true) == .print)
    }

    @Test func noPrinterConfiguredIsDigital() {
        #expect(decide(configured: false, status: .offline) == .digital)
        // Nothing to print on, whatever else is true.
        #expect(decide(configured: false, status: .ready, reported: false, paused: true) == .digital)
    }

    @Test(arguments: [PrinterStatus.offline, .outOfPaper, .outOfInk, .ready])
    func printingOffIsNeverAPrint(status: PrinterStatus) {
        #expect(decide(printing: false, status: status) == .digital)
        #expect(decide(printing: false, status: status, reported: false, paused: true) == .digital)
    }

    // MARK: The printer reports

    @Test func theFakePrinterReportsAndIsConfiguredByDefault() {
        let printer = FakePhotoPrinter(clock: TestClock())
        #expect(printer.isConfigured && printer.hasReportedStatus)
    }

    // MARK: The flow

    private func toMakingPrint(_ h: FlowHarness) async {
        h.flow.start(.collage)
        #expect(await h.clock.advance(until: { h.flow.screen == .makingPrint }, limit: .seconds(60)))
    }

    private func toReview(_ h: FlowHarness) async {
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
    }

    @Test func offlineThroughTheSessionQueuesNoPrint() async {
        let h = FlowHarness { $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.printer.simulateOffline()
        await toMakingPrint(h)
        #expect(h.flow.isDigitalOnly)
        await toReview(h)
        #expect(h.flow.isDigitalOnly)
        #expect(h.flow.printLine == nil)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.isEmpty)
        // The Session is still saved, shared and journalled as before.
        #expect(h.saved.all == ["photo"])
        #expect(h.store.composites().count == 1)
        #expect(h.store.eventLog.entries().map(\.kind).contains(.sessionStart))
        #expect(!h.store.eventLog.entries().map(\.kind).contains(.printEnqueued))
    }

    @Test(arguments: [PrinterStatus.outOfPaper, .outOfInk])
    func outOfPaperOrInkAlsoGoesDigital(status: PrinterStatus) async {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.printer.status = status
        await toMakingPrint(h)
        await toReview(h)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.isEmpty)
    }

    @Test func offlineAtMakingYourPrintThenReadyBeforeReviewEndsQueuesOne() async {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.printer.simulateOffline()
        await toMakingPrint(h)
        #expect(h.flow.isDigitalOnly)
        h.printer.refill()
        await toReview(h)
        // Review reads the printer live: it is ready now, so the print copy is back.
        #expect(!h.flow.isDigitalOnly)
        #expect(h.flow.printLine != nil)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.count == 1)
    }

    @Test func readyAtMakingYourPrintThenOfflineBeforeReviewEndsQueuesNone() async {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toMakingPrint(h)
        #expect(!h.flow.isDigitalOnly)
        await toReview(h)
        h.printer.simulateOffline()
        #expect(h.flow.isDigitalOnly)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.isEmpty)
    }

    @Test func printsAlreadyInTheQueueResumeWhenThePrinterRecovers() async {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.printer.simulateOffline()
        let queued = h.queue.enqueue(Composite(layoutPreset: .heroAndTwo,
                                               fileURL: URL(fileURLWithPath: "/tmp/\(UUID()).jpg")), copies: 1)
        await h.clock.advance(by: .seconds(30))
        #expect(h.queue.items.first?.status == .waiting)
        // A Session in between is digital and leaves the queue as it was.
        await toMakingPrint(h)
        await toReview(h)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.map(\.id) == [queued.id])
        h.printer.refill()
        await h.clock.settle()
        #expect(await h.clock.advance(until: { h.printer.printedCount == 1 }, limit: .seconds(120)))
    }

    @Test func aPausedQueueStillQueuesWhileTheCopyStaysThePrintCopy() async {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.printer.simulateOffline()
        h.queue.pause()
        await toMakingPrint(h)
        #expect(!h.flow.isDigitalOnly)
        await toReview(h)
        #expect(h.flow.printLine != nil)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.count == 1)
    }

    @Test func aPrinterThatHasNotReportedYetQueuesAsBefore() async {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.printer.simulateOffline()
        h.printer.hasReportedStatus = false
        await toMakingPrint(h)
        #expect(!h.flow.isDigitalOnly)
        await toReview(h)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.count == 1)
    }

    @Test func printingOnWithNoPrinterConfiguredIsDigital() async {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.printer.isConfigured = false
        await toMakingPrint(h)
        #expect(h.flow.isDigitalOnly)
        await toReview(h)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.isEmpty)
    }

    @Test func printingOffIsNotDigitalOnlyCopy() async {
        // Printing off keeps its own copy ("Developing your photo…"); the printer isn't asked.
        let h = FlowHarness { $0.printingEnabled = false }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.printer.simulateOffline()
        await toMakingPrint(h)
        #expect(!h.flow.isDigitalOnly)
        await toReview(h)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.isEmpty)
    }

    @Test func aTestSessionStillQueuesItsPrintForTheOperatorsCheck() async {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.printer.simulateOffline()
        h.flow.startPhoto(isTest: true)
        await toReview(h)
        #expect(!h.flow.isDigitalOnly)
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.count == 1)
    }

    // MARK: The Remote's line

    @Test func theRemoteLineReplacesAPrinterNotReadyReasonAndKeepsTheLevel() {
        for status in [PrinterStatus.offline, .outOfPaper, .outOfInk] {
            let health = DeviceHealth(printerStatus: status)
            let reasons = PrintDecision.remoteReasons(StatusRules.reasons(for: health), health: health, printingEnabled: true)
            #expect(reasons.first == StatusReason(level: .red, message: "Printer not ready — Sessions are digital-only"))
        }
    }

    @Test func theRemoteLineLeavesOtherReasonsAndAPausedOrOffQueueAlone() {
        var health = DeviceHealth(camera: .gone, printerStatus: .offline)
        let reasons = PrintDecision.remoteReasons(StatusRules.reasons(for: health), health: health, printingEnabled: true)
        #expect(reasons.map(\.message) == [PrintDecision.remoteStatusLine, "No camera is available"])
        // Paused on purpose: Sessions still queue, so the plain reason stays.
        health.printQueuePaused = true
        let paused = PrintDecision.remoteReasons(StatusRules.reasons(for: health), health: health, printingEnabled: true)
        #expect(paused.first?.message == "Printer is offline")
        // Printing off raises no printer reason at all.
        let off = PrintDecision.remoteReasons(StatusRules.reasons(for: health, printingEnabled: false),
                                              health: health, printingEnabled: false)
        #expect(off.map(\.message) == ["No camera is available"])
    }

    @Test func theSnapshotCarriesTheRemoteLineWithoutANewProtocolVersion() {
        let flow = FlowHarness()
        defer { try? FileManager.default.removeItem(at: flow.store.rootURL) }
        let router = KioskRouter(flow: flow.flow, store: flow.store, clock: flow.clock)
        let health = DeviceHealth(printerStatus: .outOfPaper)
        let host = RemoteHost(router: router, flow: flow.flow, queue: flow.queue, store: flow.store, health: { health })
        let snapshot = host.snapshot()
        #expect(snapshot.level == .red)
        #expect(snapshot.reason == "Printer not ready — Sessions are digital-only")
    }
}
