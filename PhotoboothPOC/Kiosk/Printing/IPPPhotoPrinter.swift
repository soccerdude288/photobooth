import CoreGraphics
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// IPP adapter, built for a CUPS queue in front of the booth's DNP printer and
/// open to any IPP printer or print queue (`PrinterAddress`) that takes JPEG. The Print Queue owns serialization of Prints.
@Observable
@MainActor
final class IPPPhotoPrinter: PhotoPrinter {
    private(set) var status: PrinterStatus = .offline
    private(set) var paperRemaining: Int?
    /// Sheets on a full roll (400 for the DS40's 4×6 media), set in Printer settings.
    var paperCapacity: Int {
        // No clamping here: assigning it again in an @Observable didSet recurses. Printer settings keeps it at least 1.
        didSet {
            defaults.set(paperCapacity, forKey: Self.capacityKey)
            if let remaining = paperRemaining, remaining > paperCapacity { paperRemaining = paperCapacity; defaults.set(paperCapacity, forKey: paperKey) }
        }
    }
    static let capacityKey = "printerPaperCapacity"
    static let defaultCapacity = PrinterProfile.current.mediaCapacity
    /// The roll size saved in Printer settings (`PrinterProfile.savedCapacity`).
    static func savedCapacity(in defaults: UserDefaults) -> Int {
        PrinterProfile.savedCapacity(defaults.object(forKey: capacityKey) as? Int)
    }
    private(set) var inkRemaining: Double?
    /// The printer's driver reported `paperRemaining` (a CUPS queue with Gutenprint, `ReportedMediaCount`);
    /// false while the booth counts sheets itself.
    private(set) var paperCountFromPrinter = false
    /// The queue lists CUPS command files among its formats (install.sh sets the Pi's queue up for them),
    /// so the booth can ask its driver for the media count.
    private(set) var takesCommands = false
    private(set) var mediaReady: [String] = []
    private(set) var mediaColReady: [[IPPAttribute]] = []
    private(set) var address: PrinterAddress?
    var host: String? { address?.host }
    private(set) var stateReasons: [String] = []
    /// What the next Print-Job asks for, from the printer's last status reply.
    private(set) var ticket: IPPJobTicket = .fourBySix
    /// The same for a Photo strip pair sheet, which the DNP cuts in half when asked for its two-up media.
    private(set) var stripTicket: IPPJobTicket = .fourBySix
    /// Discrete paper sizes advertised by the printer (ready first, then supported).
    private(set) var availablePaperSizes: [PrintPaperSize] = [.fourBySix]
    /// The printer answers but can't take the booth's Prints, or its ipps certificate changed
    /// (shown in Printer settings and on Status).
    var printProblem: String? {
        certificateMismatch
            ? "This printer's certificate isn't the one the booth remembered. If you replaced or reset the printer, tap Forget certificate on the Printer page."
            : ticket.problem
    }
    /// The last ipps connection was refused for a changed certificate (`PrinterTrust`).
    private(set) var certificateMismatch = false
    /// The printer uses ipps and the booth has remembered its certificate.
    var hasPinnedCertificate: Bool { client?.trust?.pinnedDigest != nil }
    private(set) var isPrinting = false
    /// A status poll has answered or failed since launch (or since the host last changed).
    private(set) var hasReportedStatus = false
    var isConfigured: Bool { address != nil }

    @ObservationIgnored private var client: IPPClient?
    @ObservationIgnored private let session: URLSession?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var paperKey: String
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let statusInterval: Duration
    @ObservationIgnored private let jobInterval: Duration
    @ObservationIgnored private let jobTimeout: Duration
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private let levelsInterval: Duration
    /// Time since the booth last asked the driver for its media count; nil until it first asks.
    @ObservationIgnored private var sinceLevelsAsked: (() -> Duration)?
    /// The queue refused a `ReportLevels` command: stop asking until the printer changes.
    @ObservationIgnored private var levelsUnsupported = false
    @ObservationIgnored private var askingLevels = false

    init(address: PrinterAddress, session: URLSession? = nil, defaults: UserDefaults = KioskLaunch.storage.defaults,
         clock: any Clock<Duration> = ContinuousClock(), statusInterval: Duration = .seconds(7),
         jobInterval: Duration = .milliseconds(2500), jobTimeout: Duration = .seconds(120),
         levelsInterval: Duration = .seconds(300)) {
        self.address = address
        client = IPPClient(address: address, session: session, defaults: defaults)
        self.session = session
        self.defaults = defaults
        self.clock = clock
        self.statusInterval = statusInterval
        self.jobInterval = jobInterval
        self.jobTimeout = jobTimeout
        self.levelsInterval = levelsInterval
        paperKey = address.paperKey
        let capacity = Self.savedCapacity(in: defaults)
        paperCapacity = capacity
        paperRemaining = min(defaults.object(forKey: paperKey) as? Int ?? capacity, capacity)
        startPolling()
    }

    convenience init(host: String, session: URLSession? = nil, defaults: UserDefaults = KioskLaunch.storage.defaults,
                     clock: any Clock<Duration> = ContinuousClock(), statusInterval: Duration = .seconds(7),
                     jobInterval: Duration = .milliseconds(2500), jobTimeout: Duration = .seconds(120)) {
        self.init(address: PrinterAddress(host: host), session: session, defaults: defaults, clock: clock,
                  statusInterval: statusInterval, jobInterval: jobInterval, jobTimeout: jobTimeout)
    }

    /// Always offline until Operator Mode supplies a printer host.
    init(defaults: UserDefaults = KioskLaunch.storage.defaults) {
        client = nil
        session = nil
        self.defaults = defaults
        clock = ContinuousClock()
        statusInterval = .seconds(7)
        jobInterval = .milliseconds(2500)
        jobTimeout = .seconds(120)
        levelsInterval = .seconds(300)
        paperKey = "ipp.paperRemaining.unconfigured"
        paperCapacity = Self.savedCapacity(in: defaults)
        paperRemaining = nil
    }

    /// The saved printer (`printerURI`, or a host saved before it), or none.
    static func saved(in defaults: UserDefaults = KioskLaunch.storage.defaults) -> IPPPhotoPrinter {
        PrinterAddress.saved(in: defaults).map { IPPPhotoPrinter(address: $0, defaults: defaults) } ?? IPPPhotoPrinter(defaults: defaults)
    }

    deinit { monitor?.cancel() }

    /// Reconfigure the same printer object held by the Print Queue. Reject changes during a Print
    /// so its completion cannot be charged to the new printer's paper cassette. Takes a bare host,
    /// `host:port` or an `ipp://` / `ipps://` URL (`PrinterAddress`); empty or nil clears the printer.
    @discardableResult
    func setAddress(_ text: String?) -> Bool {
        guard !isPrinting else { return false }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let newAddress = PrinterAddress(parsing: trimmed)
        guard trimmed.isEmpty || newAddress != nil else { return false }
        monitor?.cancel()
        monitor = nil
        // A different printer starts with no remembered certificate, and so does this one if it comes back.
        if newAddress != address {
            for old in [address, newAddress].compactMap({ $0 }) {
                defaults.removeObject(forKey: PrinterTrust.pinKey(host: old.host, port: old.port))
            }
        }
        certificateMismatch = false
        address = newAddress
        client = address.map { IPPClient(address: $0, session: session, defaults: defaults) }
        PrinterAddress.save(address, in: defaults)
        paperKey = address?.paperKey ?? "ipp.paperRemaining.unconfigured"
        paperRemaining = address.map { _ in min(defaults.object(forKey: paperKey) as? Int ?? paperCapacity, paperCapacity) }
        status = .offline
        hasReportedStatus = false
        inkRemaining = nil
        paperCountFromPrinter = false
        sinceLevelsAsked = nil
        levelsUnsupported = false
        takesCommands = false
        stateReasons = []
        mediaReady = []
        mediaColReady = []
        ticket = .fourBySix
        stripTicket = .fourBySix
        availablePaperSizes = [.fourBySix]
        if address != nil { startPolling() }
        return true
    }

    /// Forget certificate in Printer settings: the next ipps connection remembers whatever the printer presents.
    func forgetCertificate() {
        client?.trust?.forget()
        certificateMismatch = false
        Swift.print("IPP printer: forgot the remembered certificate")
    }

    func paperReloaded() {
        paperRemaining = paperCapacity
        defaults.set(paperCapacity, forKey: paperKey)
        if status == .outOfPaper { status = .ready }
        // The driver's count is from before the reload until it reads the new roll: ask it now.
        paperCountFromPrinter = false
        sinceLevelsAsked = nil
        Swift.print("IPP printer: paper reloaded")
    }

    func refreshStatus() async {
        guard let client else { status = .offline; return }
        do {
            let reply = try await client.printerAttributes()
            if self.client === client { certificateMismatch = false; applyStatus(reply) }
            if self.client === client { await askForMediaCountIfDue(client) }
        } catch {
            if self.client === client {
                status = .offline
                hasReportedStatus = true
                certificateMismatch = client.trust?.certificateMismatch ?? false
            }
            Swift.print("IPP printer status failed: \(error)")
        }
    }

    /// One explicit Get-Printer-Attributes request for the Operator's connection check.
    func testConnection() async throws -> IPPMessage {
        guard let client else { throw KioskError.printerUnavailable(.offline) }
        let reply = try await client.printerAttributes()
        if self.client === client { applyStatus(reply) }
        return reply
    }

    /// Asks the CUPS driver for the printer's media count when the printer is idle: once after it first
    /// answers, after Paper reloaded, then every `levelsInterval`. The count comes back in a later status poll.
    private func askForMediaCountIfDue(_ client: IPPClient) async {
        guard takesCommands, !levelsUnsupported, !askingLevels, !isPrinting, status == .ready else { return }
        if let since = sinceLevelsAsked, since() < levelsInterval { return }
        sinceLevelsAsked = stopwatch(clock)
        askingLevels = true
        defer { askingLevels = false }
        do {
            try await client.reportLevels()
            Swift.print("IPP printer: asked the driver for its media count")
        } catch IPPError.unsuccessfulStatus(let code) where code == 0x040A || code == 0x0501 {
            // document-format-not-supported or operation-not-supported: not a CUPS queue that takes commands.
            if self.client === client { levelsUnsupported = true }
            Swift.print("IPP printer: the queue can't report its media count (0x\(String(code, radix: 16))); counting sheets")
        } catch {
            Swift.print("IPP printer: asking for the media count failed: \(error)")
        }
    }

    /// Takes the driver's count when CUPS has a report the booth hasn't taken yet, so a count from
    /// before the Operator reloaded media doesn't undo the reload.
    private func adopt(_ count: ReportedMediaCount) {
        let stampKey = paperKey + ".reported"
        guard defaults.string(forKey: stampKey) != count.stamp else { return }
        defaults.set(count.stamp, forKey: stampKey)
        paperRemaining = count.remaining
        defaults.set(count.remaining, forKey: paperKey)
        paperCountFromPrinter = true
        Swift.print("IPP printer: the driver reports \(count.remaining) prints left")
    }

    private func startPolling() {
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

    func applyStatus(_ reply: IPPMessage) {
        let reasons = reply.values("printer-state-reasons").compactMap(\.text)
        stateReasons = reasons
        let state = reply.values("printer-state").first?.int
        hasReportedStatus = true
        if paperRemaining != nil, let count = ReportedMediaCount.read(from: reply) { adopt(count) }
        let mapped = Self.mapStatus(state: state, reasons: reasons)
        status = paperRemaining == 0 && mapped == .ready ? .outOfPaper : mapped
        // A numeric marker-levels value is used only when the printer actually supplies one. Gutenprint
        // reports the DNP's media (ribbon and paper are one roll) as a percentage here.
        if let level = reply.values("marker-levels").first?.int, level >= 0 {
            inkRemaining = min(1, Double(level) / 100)
        } else { inkRemaining = nil }
        takesCommands = reply.values("document-format-supported").contains { $0.text == "application/vnd.cups-command" }
        mediaReady = reply.values("media-ready").compactMap(\.text)
        mediaColReady = reply.values("media-col-ready").compactMap {
            if case .collection(let members) = $0 { return members }
            return nil
        }
        ticket = IPPJobTicket.choose(from: reply)
        stripTicket = IPPJobTicket.choose(from: reply, kind: .strips)
        availablePaperSizes = PrintPaperSize.supported(from: reply)
        // A CUPS queue that is paused or rejecting jobs holds a Print for ever: treat it as offline.
        if status == .ready, Self.isFalse(reply.values("printer-is-accepting-jobs").first) { status = .offline }
        // A printer that can't take the booth's JPEGs is as good as offline: Sessions go digital.
        if ticket.problem != nil { status = .offline }
    }

    /// An IPP boolean that is false (the wire form is one byte, 0x22; a four-byte form is read too).
    static func isFalse(_ value: IPPValue?) -> Bool {
        switch value {
        case .raw(0x22, let bytes)?: return bytes.first == 0
        case .integer(let number, tag: 0x22)?: return number == 0
        default: return false
        }
    }

    static func mapStatus(state: Int?, reasons: [String]) -> PrinterStatus {
        let active = reasons.filter { $0 != "none" && !$0.hasSuffix("-report") && !$0.hasSuffix("-warning") }
        if active.contains(where: { $0.contains("media-empty") || $0.contains("media-needed") }) { return .outOfPaper }
        if active.contains(where: { $0.contains("marker-supply-empty") || $0.contains("marker-supply-needed") }) { return .outOfInk }
        if state == 5 || !active.isEmpty { return .offline }
        return state == 3 || state == 4 ? .ready : .offline
    }

    func print(_ composite: Composite, copies: Int) async throws {
        for _ in 0..<max(0, copies) {
            guard try await printSheet(composite, accepted: { _ in }) == .completed else {
                throw KioskError.printerUnavailable(status)
            }
        }
    }

    /// One IPP job per physical Print. CP1500 streams rather than spools copies=N.
    func printSheet(_ composite: Composite,
                    accepted: @MainActor (AcceptedPrintJob) -> Void) async throws -> AcceptedJobOutcome {
        guard let client else { throw KioskError.printerUnavailable(.offline) }
        guard !isPrinting else { throw KioskError.printerUnavailable(status) }
        isPrinting = true
        defer { isPrinting = false }
        let jpeg: Data
        let sheetTicket: IPPJobTicket
        if let paperSize = composite.paperSize {
            sheetTicket = IPPJobTicket.forPaperSize(paperSize, base: ticket)
        } else {
            sheetTicket = PrintSheetKind(composite) == .strips ? stripTicket : ticket
        }
        do { jpeg = try await PrintImage.sheetJPEG(for: composite) }
        catch { throw KioskError.notImplemented("Composite JPEG conversion: \(error)") }
        guard status == .ready else { throw KioskError.printerUnavailable(status) }
        guard (paperRemaining ?? 1) > 0 else { throw KioskError.printerUnavailable(.outOfPaper) }
        do {
            let name = "\(composite.id)-\(UUID().uuidString.prefix(8))"
            let id = try await client.printJob(jpeg: jpeg, name: name, ticket: sheetTicket)
            // UNVERIFIED (needs the DNP print server): whether a streaming printer replies to Print-Job before the
            // sheet is out. A failure before this reply leaves no job id to reconcile.
            let job = AcceptedPrintJob(id: id, printerURI: client.printerURI, name: name, acceptedAt: Date())
            accepted(job)
            Swift.print("IPP printer: accepted Print job \(id)")
            return try await finish(job, client: client)
        } catch {
            throw unavailable(after: error)
        }
    }

    /// Reconciles a job accepted before a lost poll or a relaunch. Never sends a new job.
    func resume(_ job: AcceptedPrintJob) async throws -> AcceptedJobOutcome {
        guard let client else { throw KioskError.printerUnavailable(.offline) }
        // A different printer can't say whether this one printed the sheet.
        guard job.printerURI == client.printerURI else { return .unknown }
        guard !isPrinting else { throw KioskError.printerUnavailable(status) }
        isPrinting = true
        defer { isPrinting = false }
        do { return try await finish(job, client: client) }
        catch { throw unavailable(after: error) }
    }

    private func finish(_ job: AcceptedPrintJob, client: IPPClient) async throws -> AcceptedJobOutcome {
        let outcome = try await waitForJob(job, client: client)
        switch outcome {
        case .completed:
            if let remaining = paperRemaining {
                paperRemaining = max(0, remaining - 1)
                defaults.set(paperRemaining, forKey: paperKey)
            }
            Swift.print("IPP printer: completed Print job \(job.id)")
        case .ended(let reason):
            // As for any failed job, wait for the next status poll before another attempt.
            status = .offline
            Swift.print("IPP printer: Print job \(job.id) ended without a sheet: \(reason)")
        case .unknown:
            Swift.print("IPP printer: no record of Print job \(job.id)")
        }
        return outcome
    }

    private func unavailable(after error: Error) -> Error {
        if let error = error as? KioskError { return error }
        if error is URLError || error is IPPError { status = .offline }
        Swift.print("IPP printer: Print failed: \(error)")
        return KioskError.printerUnavailable(status)
    }

    private func waitForJob(_ job: AcceptedPrintJob, client: IPPClient) async throws -> AcceptedJobOutcome {
        let elapsed = stopwatch(clock)
        while elapsed() < jobTimeout {
            try await clock.sleep(for: jobInterval)
            let reply: IPPMessage
            do { reply = try await client.jobAttributes(id: job.id) }
            catch IPPError.unsuccessfulStatus(0x0406) { return .unknown } // client-error-not-found
            // UNVERIFIED (needs the DNP print server): job-name in Get-Job-Attributes, and how long finished
            // jobs stay queryable. A different name means the id now belongs to another job.
            if let name = reply.values("job-name").first?.text, name != job.name { return .unknown }
            let reasons = reply.values("job-state-reasons").compactMap(\.text)
            switch reply.values("job-state").first?.int {
            case 9: return .completed
            case 7: return .ended(reason: reasons.isEmpty ? "canceled" : reasons.joined(separator: ", "))
            case 8: return .ended(reason: reasons.isEmpty ? "aborted" : reasons.joined(separator: ", "))
            case 6:
                await refreshStatus()
                throw KioskError.printerUnavailable(status)
            default: break
            }
            // A printer fault during a job should fail promptly even when the job state lags.
            if reasons.contains(where: { $0.contains("media-empty") || $0.contains("media-needed") }) {
                status = .outOfPaper
                throw KioskError.printerUnavailable(.outOfPaper)
            }
        }
        status = .offline
        throw IPPError.timedOut
    }
}
