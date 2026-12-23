import Foundation
import Network
import Observation

/// Whether the device has a network path, for Design with AI's "no internet" reason. It only
/// watches the path (`NWPathMonitor`) and never probes the provider, so it makes no request.
/// The booth's travel router has Wi-Fi but no internet, so it reads as online there; a request
/// then fails with `AssistantError.offline`, which the chat shows.
@Observable
@MainActor
final class AssistantConnectivity {
    private(set) var isOnline: Bool
    @ObservationIgnored private var monitor: NWPathMonitor?

    /// A fixed answer, for tests and previews.
    init(fixedOnline: Bool) {
        isOnline = fixedOnline
    }

    /// Follows the device's network path. Online until the first update says otherwise.
    static func live() -> AssistantConnectivity {
        let connectivity = AssistantConnectivity(fixedOnline: true)
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak connectivity] path in
            let online = path.status == .satisfied
            Task { @MainActor in connectivity?.isOnline = online }
        }
        monitor.start(queue: DispatchQueue(label: "com.example.photobooth.assistant.connectivity"))
        connectivity.monitor = monitor
        return connectivity
    }
}
