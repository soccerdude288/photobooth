import Foundation
import Network
import Observation

/// The Remote's link to one paired booth: finds it through `BoothDiscovery`, connects with a fresh
/// `RemoteClient` each attempt (the booth's port changes when its app relaunches), drops a link
/// that goes quiet, and tries again with a growing pause. A rejected pairing or another protocol
/// version stops it: retrying can't fix those.
@Observable
@MainActor
final class BoothLink {
    /// Why the link isn't up, in the words the Remote shows.
    enum Problem: Equatable, Sendable {
        /// No booth at all on this network.
        case notOnBoothWiFi
        /// Other booths are here, this one isn't.
        case boothNotFound
        /// The booth refused the key: its pairing was reset.
        case pairingRejected
        /// The booth runs another protocol version.
        case updateApp
        /// iOS refused Bonjour.
        case localNetworkDenied
        /// The booth was found but didn't connect or went quiet.
        case noAnswer

        var title: String {
            switch self {
            case .notOnBoothWiFi: return "Not on the booth's Wi-Fi"
            case .boothNotFound: return "Booth not found"
            case .pairingRejected: return "Pairing rejected"
            case .updateApp: return "Update the app on both devices"
            case .localNetworkDenied: return "Local Network access is off"
            case .noAnswer: return "The booth isn't answering"
            }
        }

        var detail: String {
            switch self {
            case .notOnBoothWiFi: return "Join the booth's Wi-Fi and check the booth app is open."
            case .boothNotFound: return "Other booths are on this Wi-Fi, but not this one. Check its app is open."
            case .pairingRejected: return "The booth's pairing was reset. Scan its new code in Operator Mode → Remote."
            case .updateApp: return "The booth and this phone run different versions of SnapSpot Booth."
            case .localNetworkDenied: return "Turn on Local Network for SnapSpot Booth in Settings → Privacy & Security."
            case .noAnswer: return "Trying again."
            }
        }

        /// Retrying can't help; the link waits for a new pairing or a new app.
        var isFinal: Bool { self == .pairingRejected || self == .updateApp }
    }

    enum Phase: Equatable, Sendable {
        case idle
        case connecting
        case connected
        case waiting(Problem)
    }

    struct Timing: Sendable {
        /// Pauses between attempts, the last one repeating.
        var backoff: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8)]
        /// A connected booth that sends nothing this long is dropped (it sends every second).
        var silence: Duration = .seconds(10)
        /// An attempt that hasn't connected after this long is dropped.
        var connecting: Duration = .seconds(10)
        /// How often the link checks on discovery and the connection.
        var poll: Duration = .milliseconds(250)
        var sendTimeout: Duration = .seconds(5)
        var mediaTimeout: Duration = .seconds(10)
    }

    let pairing: BoothPairing
    private(set) var phase: Phase = .idle
    /// The connection now, if any.
    private(set) var client: RemoteClient?
    /// Connections made since `start()` (tests check a reconnect).
    private(set) var connections = 0

    /// The latest snapshot, kept across reconnects so the dashboard can show it as stale.
    var snapshot: BoothSnapshot? { client?.snapshot ?? lastSnapshot }
    /// When the booth was last heard from.
    var lastMessageAt: Date? { client?.lastMessageAt ?? lastMessage }

    @ObservationIgnored private let discovery: BoothDiscovery
    @ObservationIgnored private let deviceName: () -> String
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var lastSnapshot: BoothSnapshot?
    @ObservationIgnored private var lastMessage: Date?
    @ObservationIgnored private var connectedThisAttempt = false
    /// `-screen` previews: a fixed state that `start()` leaves alone.
    @ObservationIgnored private var preview: Task<Void, Never>?

    init(pairing: BoothPairing, discovery: BoothDiscovery, deviceName: @escaping () -> String, timing: Timing = Timing()) {
        self.pairing = pairing
        self.discovery = discovery
        self.deviceName = deviceName
        self.timing = timing
    }

    /// Starts finding and connecting. Idempotent; after a final problem it tries once more.
    func start() {
        guard loop == nil, preview == nil else { return }
        connections = 0
        loop = Task { [weak self] in await self?.run() }
    }

    func stop() {
        preview?.cancel()
        loop?.cancel()
        loop = nil
        endClient()
        phase = .idle
    }

    /// Sends a command over the current connection; nil if there is none or no reply came.
    func send(_ command: RemoteCommand) async -> RemoteResult? {
        await client?.send(command)
    }

    /// A Gallery request over the current connection; nil if there is none or no answer came.
    func request(_ query: RemoteMediaQuery) async -> RemoteMediaResult? {
        await client?.request(query)
    }

    /// A full-size Composite or GIF over the current connection (`RemoteClient.download`). A link
    /// that drops mid-download fails it; reconnecting doesn't resume it.
    func download(id: UUID, progress: @MainActor (_ received: Int, _ total: Int) -> Void = { _, _ in }) async throws -> RemoteDownload {
        guard let client else { throw RemoteDownloadError.disconnected }
        return try await client.download(id: id, progress: progress)
    }

    /// `-screen remoteDashboard` / `remoteLost`: shows this state and never connects. A connected
    /// preview keeps hearing from the booth, so it never turns stale while it's screenshotted.
    func showPreview(_ snapshot: BoothSnapshot, phase: Phase, lastMessageAt: Date) {
        stop()
        lastSnapshot = snapshot
        lastMessage = lastMessageAt
        self.phase = phase
        preview = Task { [weak self] in
            while phase == .connected, !Task.isCancelled {
                self?.lastMessage = Date()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    // MARK: - Loop

    private func run() async {
        var failures = 0
        while !Task.isCancelled {
            guard let endpoint = discovery.found[pairing.boothID] else {
                phase = .waiting(missingProblem)
                guard await pause(timing.poll) else { return }
                continue
            }
            let problem = await attempt(endpoint)
            if Task.isCancelled { return }
            phase = .waiting(problem)
            if problem.isFinal {
                loop = nil
                return
            }
            // A link that came up starts the pauses over.
            if connectedThisAttempt { failures = 0 }
            let delay = timing.backoff[min(failures, timing.backoff.count - 1)]
            failures += 1
            guard await pause(delay) else { return }
        }
    }

    /// One connection, from connecting until it ends. Returns why it ended.
    private func attempt(_ endpoint: NWEndpoint) async -> Problem {
        let client = RemoteClient(pairing: pairing, endpoint: endpoint, deviceName: deviceName(), sendTimeout: timing.sendTimeout,
                                  mediaTimeout: timing.mediaTimeout)
        self.client = client
        connectedThisAttempt = false
        phase = .connecting
        client.connect()
        let clock = ContinuousClock()
        let began = clock.now
        var heardAt = clock.now
        var lastSeen = client.lastMessageAt
        defer { endClient() }
        while true {
            guard await pause(timing.poll) else { return .noAnswer }
            switch client.state {
            case .connected:
                if !connectedThisAttempt {
                    connectedThisAttempt = true
                    connections += 1
                    heardAt = clock.now
                }
                phase = .connected
                if client.lastMessageAt != lastSeen {
                    lastSeen = client.lastMessageAt
                    heardAt = clock.now
                }
                if clock.now - heardAt > timing.silence { return .noAnswer }
            case .connecting, .idle:
                if clock.now - began > timing.connecting { return .noAnswer }
            case .pairingRejected:
                return .pairingRejected
            case .versionMismatch:
                return .updateApp
            case .disconnected:
                return discovery.found[pairing.boothID] == nil ? missingProblem : .noAnswer
            }
        }
    }

    private var missingProblem: Problem {
        if discovery.state == .localNetworkDenied { return .localNetworkDenied }
        return discovery.found.isEmpty ? .notOnBoothWiFi : .boothNotFound
    }

    private func endClient() {
        guard let client else { return }
        if let snapshot = client.snapshot { lastSnapshot = snapshot }
        if let at = client.lastMessageAt { lastMessage = at }
        client.disconnect()
        self.client = nil
    }

    /// False once the loop is cancelled.
    private func pause(_ duration: Duration) async -> Bool {
        do { try await Task.sleep(for: duration) } catch { return false }
        return !Task.isCancelled
    }
}
