import Foundation
import Network
import Observation

/// The Remote's view of which booths are on this network: a Bonjour browser for `_pb-remote._tcp`
/// that picks booths out by the booth ID in their TXT record (the service name is only the
/// booth's name when its listener started). Infrastructure Wi-Fi only, like the connection.
@Observable
@MainActor
final class BoothDiscovery {
    enum State: Equatable, Sendable {
        case idle
        case browsing
        /// iOS refused Bonjour: Local Network access is off for this app.
        case localNetworkDenied
        /// The browser failed; the description is for logs. Restarted on the next `start()`.
        case failed(String)
    }

    private(set) var state: State = .idle
    /// Booths seen right now, by booth ID.
    private(set) var found: [UUID: NWEndpoint] = [:]

    @ObservationIgnored private let browses: Bool
    @ObservationIgnored private var browser: NWBrowser?

    /// - Parameter browses: run a Bonjour browser; tests `publish` booths by hand instead.
    init(browses: Bool = true) {
        self.browses = browses
    }

    func start() {
        guard browses, browser == nil else { return }
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: RemoteTLS.serviceType, domain: nil), using: parameters)
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.browserChanged(state) }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.update(results) }
        }
        self.browser = browser
        state = .browsing
        browser.start(queue: .main)
    }

    /// Stops browsing (the Remote went to the background). What was found is forgotten.
    func stop() {
        browser?.stateUpdateHandler = nil
        browser?.browseResultsChangedHandler = nil
        browser?.cancel()
        browser = nil
        found = [:]
        state = .idle
    }

    /// Tests: a booth appears at this endpoint, or disappears with nil.
    func publish(_ boothID: UUID, at endpoint: NWEndpoint?) {
        found[boothID] = endpoint
    }

    private func browserChanged(_ state: NWBrowser.State) {
        switch state {
        case .ready:
            self.state = .browsing
        case .waiting(let error):
            self.state = Self.isPolicyDenied(error) ? .localNetworkDenied : .browsing
        case .failed(let error):
            self.state = Self.isPolicyDenied(error) ? .localNetworkDenied : .failed("\(error)")
            browser?.cancel()
            browser = nil
            found = [:]
        default:
            break
        }
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var found: [UUID: NWEndpoint] = [:]
        for result in results {
            guard case .bonjour(let txt) = result.metadata, let id = txt["id"].flatMap(UUID.init(uuidString:)) else { continue }
            found[id] = result.endpoint
        }
        self.found = found
    }

    /// `kDNSServiceErr_PolicyDenied`: the Local Network permission is off.
    private static func isPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error { return code == -65570 }
        return false
    }
}
