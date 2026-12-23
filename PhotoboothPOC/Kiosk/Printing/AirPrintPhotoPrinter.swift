import Foundation
import Observation
import UIKit

/// Any AirPrint printer or shared queue through iOS printing (`UIPrinter`): the fallback for printers
/// the IPP adapter can't use. The Operator picks the printer once; each Print goes to it with no dialog. iOS tells the booth only whether the printer answers: there's
/// no paper, ink or jam state, and a finished job means "handed to iOS", not "printed". So the
/// status is ready or offline, and paper is the booth's own count.
@Observable
@MainActor
final class AirPrintPhotoPrinter: PhotoPrinter {
    static let urlKey = "airPrintPrinterURL"
    static let nameKey = "airPrintPrinterName"

    private(set) var status: PrinterStatus = .offline
    private(set) var paperRemaining: Int?
    var paperCapacity: Int {
        didSet {
            defaults.set(paperCapacity, forKey: IPPPhotoPrinter.capacityKey)
            if let remaining = paperRemaining, remaining > paperCapacity { paperRemaining = paperCapacity; savePaper() }
        }
    }
    /// AirPrint never reports ink.
    var inkRemaining: Double? { nil }
    private(set) var printerURL: URL?
    private(set) var printerName: String?
    private(set) var hasReportedStatus = false
    private(set) var isPrinting = false
    /// Paper sizes learned from the AirPrint printer's `UIPrintPaper` list, or standard sizes until one prints.
    private(set) var availablePaperSizes: [PrintPaperSize] = PrintPaperSize.airPrintFallback
    var isConfigured: Bool { printerURL != nil }

    /// Answers whether the printer is reachable (`UIPrinter.contactPrinter`, up to 30 s).
    typealias Contact = @MainActor (URL) async -> Bool
    /// Hands one portrait JPEG to iOS for the printer; throws if iOS couldn't take it.
    typealias Send = @MainActor (URL, Data, String) async throws -> Void
    /// Same as `Send`, also carrying an optional requested paper size in points.
    typealias SendSized = @MainActor (URL, Data, String, CGSize?) async throws -> Void

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let statusInterval: Duration
    @ObservationIgnored private let contact: Contact
    @ObservationIgnored private var sendSized: SendSized
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var paperKey: String?
    /// The booth prints through AirPrint, so a newly picked printer is polled too.
    @ObservationIgnored private var monitoring = false

    init(defaults: UserDefaults = KioskLaunch.storage.defaults, clock: any Clock<Duration> = ContinuousClock(),
         statusInterval: Duration = .seconds(30), contact: Contact? = nil, send: Send? = nil) {
        self.defaults = defaults
        self.clock = clock
        self.statusInterval = statusInterval
        self.contact = contact ?? { url in await AirPrintJob.contact(url) }
        paperCapacity = IPPPhotoPrinter.savedCapacity(in: defaults)
        if let send {
            self.sendSized = { url, jpeg, name, _ in try await send(url, jpeg, name) }
        } else {
            self.sendSized = { _, _, _, _ in }
            self.sendSized = { [weak self] url, jpeg, name, paperSize in
                try await AirPrintJob.send(jpeg, named: name, to: url, paperSize: paperSize) { papers in
                    let discovered = PrintPaperSize.fromAirPrintPapers(papers)
                    if !discovered.isEmpty { self?.availablePaperSizes = discovered }
                }
            }
        }
        if let saved = defaults.string(forKey: Self.urlKey).flatMap(URL.init(string:)) {
            use(saved, name: defaults.string(forKey: Self.nameKey))
        }
    }

    deinit { monitor?.cancel() }

    /// The printer the Operator picked (`UIPrinterPickerController`), or nil to forget it. Refused during a Print.
    @discardableResult
    func setPrinter(url: URL?, name: String?) -> Bool {
        guard !isPrinting else { return false }
        monitor?.cancel()
        monitor = nil
        if let url {
            defaults.set(url.absoluteString, forKey: Self.urlKey)
            defaults.set(name, forKey: Self.nameKey)
            use(url, name: name)
            if monitoring { startPolling() }
        } else {
            defaults.removeObject(forKey: Self.urlKey)
            defaults.removeObject(forKey: Self.nameKey)
            printerURL = nil
            printerName = nil
            paperKey = nil
            paperRemaining = nil
            status = .offline
            hasReportedStatus = false
            availablePaperSizes = PrintPaperSize.airPrintFallback
        }
        return true
    }

    private func use(_ url: URL, name: String?) {
        printerURL = url
        printerName = name
        let key = "airprint.paperRemaining.\(url.absoluteString)"
        paperKey = key
        paperRemaining = min(defaults.object(forKey: key) as? Int ?? paperCapacity, paperCapacity)
        status = .offline
        hasReportedStatus = false
        availablePaperSizes = PrintPaperSize.airPrintFallback
    }

    /// Polls reachability while this is the booth's printer (`BoothPrinter`).
    func startMonitoring() {
        monitoring = true
        startPolling()
    }

    func stopMonitoring() {
        monitoring = false
        monitor?.cancel()
        monitor = nil
    }

    private func startPolling() {
        guard monitor == nil, printerURL != nil else { return }
        let clock = self.clock
        let interval = statusInterval
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                await self?.refreshStatus()
                do { try await clock.sleep(for: interval) }
                catch { break }
            }
        }
    }

    func refreshStatus() async {
        guard let url = printerURL else { status = .offline; return }
        let reachable = await contact(url)
        guard url == printerURL else { return }
        hasReportedStatus = true
        status = !reachable ? .offline : paperRemaining == 0 ? .outOfPaper : .ready
    }

    func paperReloaded() {
        guard paperKey != nil else { return }
        paperRemaining = paperCapacity
        savePaper()
        if status == .outOfPaper { status = .ready }
        Swift.print("AirPrint printer: paper reloaded")
    }

    func print(_ composite: Composite, copies: Int) async throws {
        for _ in 0..<max(0, copies) { try await printOne(composite) }
    }

    private func printOne(_ composite: Composite) async throws {
        guard let url = printerURL else { throw KioskError.printerUnavailable(.offline) }
        guard !isPrinting else { throw KioskError.printerUnavailable(status) }
        isPrinting = true
        defer { isPrinting = false }
        let jpeg: Data
        do { jpeg = try await PrintImage.sheetJPEG(for: composite) }
        catch { throw KioskError.notImplemented("Composite JPEG conversion: \(error)") }
        guard status == .ready else { throw KioskError.printerUnavailable(status) }
        guard (paperRemaining ?? 1) > 0 else { throw KioskError.printerUnavailable(.outOfPaper) }
        do {
            try await sendSized(url, jpeg, "\(composite.id)-\(UUID().uuidString.prefix(8))", composite.paperSize?.pointsSize)
        } catch {
            // Wait for the next reachability check before another attempt.
            status = .offline
            Swift.print("AirPrint printer: Print failed: \(error)")
            throw KioskError.printerUnavailable(.offline)
        }
        if let remaining = paperRemaining {
            paperRemaining = max(0, remaining - 1)
            savePaper()
            if paperRemaining == 0 { status = .outOfPaper }
        }
        Swift.print("AirPrint printer: handed a Print to iOS")
    }

    private func savePaper() {
        if let paperKey { defaults.set(paperRemaining, forKey: paperKey) }
    }
}

/// The UIKit side of an AirPrint Print.
@MainActor
enum AirPrintJob {
    enum Failure: Error { case couldNotStart, notCompleted, timedOut }

    static func contact(_ url: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            UIPrinter(url: url).contactPrinter { continuation.resume(returning: $0) }
        }
    }

    /// One print-ready photo to the printer, no dialog. A new controller per job: on iPadOS 27 a
    /// reused one drops every job after the first. Returns when iOS has the job.
    static func send(_ jpeg: Data, named name: String, to url: URL,
                     paperSize: CGSize? = nil,
                     timeout: Duration = .seconds(120),
                     onPapersSeen: (@MainActor ([(size: CGSize, printable: CGRect)]) -> Void)? = nil) async throws {
        let controller = UIPrintInteractionController()
        let info = UIPrintInfo.printInfo()
        info.outputType = .photo
        info.jobName = name
        controller.printInfo = info
        controller.printingItem = jpeg
        let paper = PaperChooser(targetSize: paperSize, onPapersSeen: onPapersSeen)
        controller.delegate = paper
        let once = Once()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            once.start(continuation)
            let started = controller.print(to: UIPrinter(url: url)) { _, completed, error in
                withExtendedLifetime((paper, controller)) {}
                if let error { once.finish(.failure(error)) }
                else { once.finish(completed ? .success(()) : .failure(Failure.notCompleted)) }
            }
            if !started { return once.finish(.failure(Failure.couldNotStart)) }
            // The iPadOS 27 bug: the completion may never come.
            Task {
                try? await Task.sleep(for: timeout)
                once.finish(.failure(Failure.timedOut))
            }
        }
    }

    /// Resumes the job's continuation once, from UIKit's completion or the timeout, whichever is first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Error>?
        func start(_ continuation: CheckedContinuation<Void, Error>) { lock.withLock { self.continuation = continuation } }
        func finish(_ result: Result<Void, Error>) {
            let pending = lock.withLock { () -> CheckedContinuation<Void, Error>? in
                defer { continuation = nil }
                return continuation
            }
            pending?.resume(with: result)
        }
    }

    /// Picks the requested borderless paper (or 4×6 by default) from what the printer offers (`AirPrintPaper.choose`).
    private final class PaperChooser: NSObject, UIPrintInteractionControllerDelegate {
        let targetSize: CGSize?
        let onPapersSeen: (@MainActor ([(size: CGSize, printable: CGRect)]) -> Void)?

        init(targetSize: CGSize? = nil, onPapersSeen: (@MainActor ([(size: CGSize, printable: CGRect)]) -> Void)? = nil) {
            self.targetSize = targetSize
            self.onPapersSeen = onPapersSeen
        }

        func printInteractionController(_ controller: UIPrintInteractionController,
                                        choosePaper paperList: [UIPrintPaper]) -> UIPrintPaper {
            let mapped = paperList.map { (size: $0.paperSize, printable: $0.printableRect) }
            onPapersSeen?(mapped)
            if let targetSize {
                if let index = AirPrintPaper.choose(mapped, target: targetSize) {
                    return paperList[index]
                }
                return UIPrintPaper.bestPaper(forPageSize: targetSize, withPapersFrom: paperList)
            }
            if let index = AirPrintPaper.choose(mapped) {
                return paperList[index]
            }
            return UIPrintPaper.bestPaper(forPageSize: AirPrintPaper.fourBySix, withPapersFrom: paperList)
        }
    }
}

/// The paper an AirPrint Print asks for, in points.
enum AirPrintPaper {
    static let postcard = CGSize(width: 283.46, height: 419.53)   // 100×148 mm, the Selphy's
    static let fourBySix = CGSize(width: 288, height: 432)
    static let metric4x6 = CGSize(width: 283.46, height: 425.2)   // 100×150 mm
    static let preferred = [postcard, fourBySix, metric4x6]

    /// The index of the best paper matching `targets` (default: 4×6 family), printable to the edge
    /// first, then with borders. Nil when none is close, so iOS picks (`bestPaper`).
    static func choose(_ papers: [(size: CGSize, printable: CGRect)], target: CGSize? = nil) -> Int? {
        let wants = target.map { [$0] } ?? preferred
        func matches(_ size: CGSize, _ want: CGSize) -> Bool {
            let (short, long) = (min(size.width, size.height), max(size.width, size.height))
            let (wantShort, wantLong) = (min(want.width, want.height), max(want.width, want.height))
            return abs(short - wantShort) <= 4 && abs(long - wantLong) <= 4
        }
        func borderless(_ paper: (size: CGSize, printable: CGRect)) -> Bool {
            paper.printable.insetBy(dx: -0.5, dy: -0.5).contains(CGRect(origin: .zero, size: paper.size))
        }
        for want in wants {
            if let index = papers.firstIndex(where: { matches($0.size, want) && borderless($0) }) { return index }
        }
        for want in wants {
            if let index = papers.firstIndex(where: { matches($0.size, want) }) { return index }
        }
        return nil
    }
}
