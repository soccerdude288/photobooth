import Foundation
import Network
import Observation

/// Bonjour browser for IPP printers and queues (`_ipp._tcp` and `_ipps._tcp`). NetService resolves
/// the selected service to a host, port and `rp` resource path (`PrinterAddress.discovered`).
@Observable
@MainActor
final class PrinterDiscovery: NSObject, NetServiceDelegate {
    struct FoundPrinter: Identifiable, Hashable {
        let name: String
        let type: String
        let domain: String
        var id: String { "\(name).\(type).\(domain)" }
        var isPreferred: Bool {
            ["DNP", "DS40", "DS-RX1"].contains { name.localizedCaseInsensitiveContains($0) }
        }
    }

    private(set) var printers: [FoundPrinter] = []
    private(set) var resolvedAddress: PrinterAddress?
    private(set) var error: String?
    @ObservationIgnored private var browsers: [NWBrowser] = []
    @ObservationIgnored private var found: [String: [FoundPrinter]] = [:]
    @ObservationIgnored private var resolver: NetService?

    func start() {
        guard browsers.isEmpty else { return }
        browsers = ["_ipp._tcp", "_ipps._tcp"].map { type in
            let browser = NWBrowser(for: .bonjour(type: type, domain: nil), using: .tcp)
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                let printers = results.compactMap { result -> FoundPrinter? in
                    guard case let .service(name, type, domain, _) = result.endpoint else { return nil }
                    return FoundPrinter(name: name, type: type, domain: domain)
                }
                Task { @MainActor [weak self] in self?.update(type, printers) }
            }
            browser.stateUpdateHandler = { [weak self] state in
                if case .failed(let failure) = state {
                    Task { @MainActor [weak self] in self?.error = failure.localizedDescription }
                }
            }
            browser.start(queue: .main)
            return browser
        }
    }

    func stop() {
        browsers.forEach { $0.cancel() }
        browsers = []
        found = [:]
        resolver?.stop()
        resolver = nil
    }

    private func update(_ type: String, _ printers: [FoundPrinter]) {
        found[type] = printers
        self.printers = Self.merge(Array(found.values.joined()))
    }

    /// One row per printer, Canon first: a printer that offers both keeps plain IPP, the path the
    /// Selphy is known to take; one that offers only ipps gets ipps.
    static func merge(_ printers: [FoundPrinter]) -> [FoundPrinter] {
        var byName: [String: FoundPrinter] = [:]
        for printer in printers {
            if let kept = byName[printer.name], !kept.type.hasPrefix("_ipps") { continue }
            byName[printer.name] = printer
        }
        return byName.values.sorted {
            if $0.isPreferred != $1.isPreferred { return $0.isPreferred }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func resolve(_ printer: FoundPrinter) {
        resolver?.stop()
        resolvedAddress = nil
        error = nil
        let service = NetService(domain: printer.domain, type: printer.type, name: printer.name)
        resolver = service
        service.delegate = self
        service.resolve(withTimeout: 10)
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        guard let host = sender.hostName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")), !host.isEmpty else { return }
        let txt = sender.txtRecordData().map(NetService.dictionary(fromTXTRecord:)) ?? [:]
        let address = PrinterAddress.discovered(host: host, port: sender.port, serviceType: sender.type, txt: txt)
        Task { @MainActor [weak self] in self?.resolvedAddress = address }
    }

    nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        Task { @MainActor [weak self] in self?.error = "Could not resolve this printer." }
    }
}
