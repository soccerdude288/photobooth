import Foundation
import Observation
import Testing
@testable import PhotoboothPOC

/// A printer that names its jobs. Each sheet is accepted at once, then follows the script.
@Observable
@MainActor
private final class JobPrinter: PhotoPrinter {
    var status: PrinterStatus = .ready
    var paperRemaining: Int? = 18
    var paperCapacity = 18
    var inkRemaining: Double? = 1
    /// Every sheet sent to the printer.
    var submitted: [Composite.ID] = []
    /// Every job asked about after the fact.
    var resumed: [Int] = []
    /// What happens after acceptance, one per sheet; empty completes.
    var afterAccepting: [Result<AcceptedJobOutcome, Error>] = []
    /// What reconciliation finds, one per call; empty completes.
    var onResume: [Result<AcceptedJobOutcome, Error>] = []
    @ObservationIgnored private var nextJobID = 100
    @ObservationIgnored let clock: TestClock
    init(clock: TestClock) { self.clock = clock }

    func paperReloaded() {}

    func print(_ composite: Composite, copies: Int) async throws {
        Issue.record("The Print Queue sends one named sheet at a time")
    }

    func printSheet(_ composite: Composite,
                    accepted: @MainActor (AcceptedPrintJob) -> Void) async throws -> AcceptedJobOutcome {
        submitted.append(composite.id)
        nextJobID += 1
        accepted(AcceptedPrintJob(id: nextJobID, printerURI: "ipp://printer.test:631/ipp/print",
                                  name: "\(composite.id)-\(nextJobID)", acceptedAt: Date()))
        try await clock.sleep(for: .seconds(1))
        return try next(&afterAccepting)
    }

    func resume(_ job: AcceptedPrintJob) async throws -> AcceptedJobOutcome {
        resumed.append(job.id)
        try await clock.sleep(for: .seconds(1))
        return try next(&onResume)
    }

    /// A scripted failure also takes the printer offline, as a lost poll does.
    private func next(_ script: inout [Result<AcceptedJobOutcome, Error>]) throws -> AcceptedJobOutcome {
        guard !script.isEmpty else { return .completed }
        do { return try script.removeFirst().get() }
        catch { status = .offline; throw error }
    }
}

@Suite(.serialized)
@MainActor
struct AcceptedPrintJobTests {
    private let lostPoll = KioskError.printerUnavailable(.offline)

    private func root() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("AcceptedJobs-\(UUID())")
    }

    private func composite(_ root: URL) -> Composite {
        Composite(layoutPreset: .heroAndTwo,
                  fileURL: root.appendingPathComponent("Events/one/Composites/\(UUID()).jpg"))
    }

    @Test func aLostPollAfterAcceptanceAsksThePrinterInsteadOfResending() async {
        let clock = TestClock()
        let printer = JobPrinter(clock: clock)
        printer.afterAccepting = [.failure(lostPoll)]
        let queue = PrintQueue(printer: printer, clock: clock)
        let job = queue.enqueue(composite(root()), copies: 1)
        await clock.advance(by: .seconds(1))
        #expect(queue.items.first?.status == .waiting)
        #expect(queue.hasAcceptedJob(job.id))

        printer.status = .ready
        await clock.settle()
        await clock.advance(by: .seconds(1))
        #expect(printer.submitted == [job.composite.id])
        #expect(printer.resumed == [101])
        #expect(queue.items.first?.status == .done)
        #expect(!queue.hasAcceptedJob(job.id))
    }

    @Test func aRelaunchMidPrintReconcilesTheSavedJobAndWaitsOutAnUnreachablePrinter() async throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = root.appendingPathComponent("print-queue.json")
        // The first app run never gets an answer; its clock is never advanced.
        let firstPrinter = JobPrinter(clock: TestClock())
        let first = PrintQueue(printer: firstPrinter, storageURL: storage, clock: TestClock())
        let job = first.enqueue(composite(root), copies: 1)
        await TestClock().settle()
        #expect(firstPrinter.submitted.count == 1)
        #expect(first.items.first?.status == .printing)

        let clock = TestClock()
        let printer = JobPrinter(clock: clock)
        printer.status = .offline
        printer.onResume = [.failure(lostPoll)]
        let reopened = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        #expect(reopened.items.first?.status == .waiting)
        #expect(reopened.hasAcceptedJob(job.id))

        printer.status = .ready
        await clock.settle()
        await clock.advance(by: .seconds(1))
        #expect(printer.status == .offline)
        #expect(reopened.items.first?.status == .waiting)
        #expect(reopened.hasAcceptedJob(job.id))

        printer.status = .ready
        await clock.settle()
        await clock.advance(by: .seconds(1))
        #expect(printer.submitted.isEmpty)
        #expect(printer.resumed == [101, 101])
        #expect(reopened.items.first?.status == .done)
    }

    @Test func aJobThePrinterAbortedIsSentAgain() async {
        let clock = TestClock()
        let printer = JobPrinter(clock: clock)
        printer.afterAccepting = [.failure(lostPoll)]
        printer.onResume = [.success(.ended(reason: "aborted"))]
        let queue = PrintQueue(printer: printer, clock: clock)
        let job = queue.enqueue(composite(root()), copies: 1)
        await clock.advance(by: .seconds(1))
        printer.status = .ready
        await clock.settle()
        await clock.advance(by: .seconds(2))
        #expect(printer.resumed == [101])
        #expect(printer.submitted == [job.composite.id, job.composite.id])
        #expect(queue.items.first?.status == .done)
    }

    @Test func aJobThePrinterForgotNeedsTheOperatorAndIsNotResentOnItsOwn() async {
        let clock = TestClock()
        let printer = JobPrinter(clock: clock)
        printer.afterAccepting = [.failure(lostPoll)]
        printer.onResume = [.success(.unknown)]
        let queue = PrintQueue(printer: printer, clock: clock)
        let job = queue.enqueue(composite(root()), copies: 1)
        await clock.advance(by: .seconds(1))
        printer.status = .ready
        await clock.settle()
        await clock.advance(by: .seconds(30))
        #expect(printer.submitted == [job.composite.id])
        #expect(queue.items.first?.status == .failed(reason: PrintQueue.unknownJobReason))
        #expect(queue.isFailing)
        #expect(!queue.hasAcceptedJob(job.id))

        queue.retry(job.id)
        await clock.advance(by: .seconds(1))
        #expect(printer.submitted == [job.composite.id, job.composite.id])
        #expect(queue.items.first?.status == .done)
    }

    @Test func aQueueSavedBeforeJobTrackingStillLoadsAndPrints() async throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = root.appendingPathComponent("print-queue.json")
        let source = composite(root)
        let saved = Print(composite: source, copies: 1, status: .printing)
        // The record exactly as older builds wrote it: no acceptedJob key.
        let print = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved))
        let record: [String: Any] = ["print": print, "completedCopies": 0,
                                     "relativeCompositePath": "Events/one/Composites/\(source.fileURL.lastPathComponent)"]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: [record]).write(to: storage)

        let clock = TestClock()
        let printer = JobPrinter(clock: clock)
        printer.status = .offline
        let queue = PrintQueue(printer: printer, storageURL: storage, clock: clock)
        #expect(queue.persistenceError == nil)
        #expect(queue.items.map(\.id) == [saved.id])
        #expect(queue.items.first?.status == .waiting)
        #expect(!queue.hasAcceptedJob(saved.id))

        printer.status = .ready
        await clock.settle()
        await clock.advance(by: .seconds(1))
        #expect(printer.submitted == [source.id])
        #expect(printer.resumed.isEmpty)
        #expect(queue.items.first?.status == .done)
    }
}
