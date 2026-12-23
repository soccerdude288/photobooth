import Foundation
import Observation

/// The booth's printer: the IPP adapter (a print server's queue, or any IPP printer that takes JPEG) or
/// AirPrint (any printer iOS can print to, with ready/offline as its only status). The Print Queue
/// holds this one object; the Operator switches between the two in Printer settings.
@Observable
@MainActor
final class BoothPrinter: PhotoPrinter {
    enum Backend: String, CaseIterable, Identifiable {
        case ipp, airPrint
        var id: Self { self }
        var displayName: String {
            switch self {
            case .ipp: return "IPP"
            case .airPrint: return "AirPrint"
            }
        }
    }

    static let backendKey = "printerBackend"

    let ipp: IPPPhotoPrinter
    let airPrint: AirPrintPhotoPrinter
    private(set) var backend: Backend
    @ObservationIgnored private let defaults: UserDefaults

    init(ipp: IPPPhotoPrinter, airPrint: AirPrintPhotoPrinter, defaults: UserDefaults = KioskLaunch.storage.defaults) {
        self.ipp = ipp
        self.airPrint = airPrint
        self.defaults = defaults
        backend = defaults.string(forKey: Self.backendKey).flatMap(Backend.init(rawValue:)) ?? .ipp
        if backend == .airPrint { airPrint.startMonitoring() }
    }

    /// The saved backend and printers.
    static func saved(in defaults: UserDefaults = KioskLaunch.storage.defaults) -> BoothPrinter {
        BoothPrinter(ipp: .saved(in: defaults), airPrint: AirPrintPhotoPrinter(defaults: defaults), defaults: defaults)
    }

    private var active: any PhotoPrinter { backend == .ipp ? ipp : airPrint }

    /// Refused during a Print, so its sheet is charged to the printer that took it.
    @discardableResult
    func setBackend(_ newBackend: Backend) -> Bool {
        guard newBackend != backend else { return true }
        guard !ipp.isPrinting, !airPrint.isPrinting else { return false }
        backend = newBackend
        defaults.set(newBackend.rawValue, forKey: Self.backendKey)
        if newBackend == .airPrint { airPrint.startMonitoring() } else { airPrint.stopMonitoring() }
        return true
    }

    /// AirPrint can't report paper, ink or jams: the Status Light shows only reachable or not.
    var statusIsLimited: Bool { backend == .airPrint }

    var status: PrinterStatus { active.status }
    var paperRemaining: Int? { active.paperRemaining }
    var paperCapacity: Int {
        get { active.paperCapacity }
        set {
            ipp.paperCapacity = max(1, newValue)
            airPrint.paperCapacity = max(1, newValue)
        }
    }
    var inkRemaining: Double? { active.inkRemaining }
    var isConfigured: Bool { active.isConfigured }
    var hasReportedStatus: Bool { active.hasReportedStatus }
    var availablePaperSizes: [PrintPaperSize] { active.availablePaperSizes }

    func print(_ composite: Composite, copies: Int) async throws {
        try await active.print(composite, copies: copies)
    }

    func printSheet(_ composite: Composite,
                    accepted: @MainActor (AcceptedPrintJob) -> Void) async throws -> AcceptedJobOutcome {
        try await active.printSheet(composite, accepted: accepted)
    }

    /// Only IPP names its jobs; an AirPrint printer can't say whether an IPP job printed.
    func resume(_ job: AcceptedPrintJob) async throws -> AcceptedJobOutcome {
        backend == .ipp ? try await ipp.resume(job) : .unknown
    }

    func paperReloaded() { active.paperReloaded() }
}
