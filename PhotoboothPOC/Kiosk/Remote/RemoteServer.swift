import Foundation
import Network
import Observation

/// The booth's end of the Operator Remote: a TLS-PSK listener advertised over Bonjour as
/// `_pb-remote._tcp` (the TXT record carries the booth ID), up to `maxRemotes` connections, each
/// decoded into the `RemoteHost`. A thin adapter: every rule lives in the Host.
///
/// It sends every connected Remote a snapshot when it connects, after each command, whenever the
/// snapshot changes (at most `tick` apart) and at least once a `heartbeat`. Nothing here can stop
/// the booth: a listener failure is logged and retried.
@Observable
@MainActor
final class RemoteServer {
    struct ConnectedRemote: Identifiable, Hashable, Sendable {
        let id: UUID
        /// From the Remote's hello; "Remote" until it arrives.
        var name: String
        let since: Date
    }

    static let maxRemotes = 4

    /// Remotes that finished the handshake, oldest first.
    private(set) var connected: [ConnectedRemote] = []
    /// The listening port once ready (tests connect to it on loopback).
    private(set) var port: UInt16?
    private(set) var isListening = false

    @ObservationIgnored private let host: RemoteHost
    @ObservationIgnored private let advertises: Bool
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let tick: Duration
    @ObservationIgnored private let heartbeat: Duration
    @ObservationIgnored var log: (String) -> Void
    @ObservationIgnored private var pairing: BoothPairing?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var peers: [UUID: Peer] = [:]
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var restartTask: Task<Void, Never>?
    @ObservationIgnored private var lastSent: BoothSnapshot?
    /// Pump ticks since the last snapshot went out.
    @ObservationIgnored private var ticksSinceSend = 0
    @ObservationIgnored private var generation = 0

    private final class Peer {
        let channel: RemoteChannel
        var isReady = false
        var name = "Remote"
        var loggedVersionMismatch = false
        /// The Gallery request being answered; the next waits for it, so one Remote's requests are
        /// answered one at a time, in order.
        var mediaLane: Task<Void, Never>?
        init(channel: RemoteChannel) { self.channel = channel }
    }

    /// - Parameter advertises: publish the Bonjour service (tests connect on loopback instead).
    init(host: RemoteHost, advertises: Bool = true, clock: any Clock<Duration> = ContinuousClock(),
         tick: Duration = .milliseconds(250), heartbeat: Duration = .seconds(1), log: @escaping (String) -> Void = { _ in }) {
        self.host = host
        self.advertises = advertises
        self.clock = clock
        self.tick = tick
        self.heartbeat = heartbeat
        self.log = log
    }

    /// Starts listening with this pairing's key, or restarts with a new one: every live Remote is
    /// disconnected, since its key may no longer be valid.
    func start(pairing: BoothPairing) {
        stop()
        self.pairing = pairing
        generation += 1
        let generation = generation
        let listener: NWListener
        do {
            listener = try NWListener(using: RemoteTLS.parameters(secret: pairing.secret))
        } catch {
            log("Remote: couldn't listen (\(error)); retrying")
            scheduleRestart()
            return
        }
        if advertises {
            var txt = NWTXTRecord()
            txt["id"] = pairing.boothID.uuidString
            txt["v"] = String(RemoteProtocol.version)
            listener.service = NWListener.Service(name: pairing.name, type: RemoteTLS.serviceType, txtRecord: txt)
        }
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.listenerChanged(state, generation: generation) }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection, generation: generation) }
        }
        self.listener = listener
        listener.start(queue: .main)
        startPump()
    }

    /// Stops listening and disconnects every Remote.
    func stop() {
        restartTask?.cancel()
        restartTask = nil
        pump?.cancel()
        pump = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        port = nil
        isListening = false
        for (id, peer) in peers {
            peer.mediaLane?.cancel()
            peer.channel.onClose = { _ in }
            peer.channel.cancel()
            // A pairing reset (or restart) ends every Remote's unlock with its connection.
            host.connectionEnded(id)
        }
        peers = [:]
        connected = []
        lastSent = nil
    }

    /// `-screen operatorRemote`: shows sample Remotes without listening.
    func showPreviewRemotes(_ remotes: [ConnectedRemote]) {
        guard listener == nil else { return }
        connected = remotes
    }

    // MARK: - Listener

    private func listenerChanged(_ state: NWListener.State, generation: Int) {
        guard generation == self.generation else { return }
        switch state {
        case .ready:
            port = listener?.port?.rawValue
            isListening = true
            log("Remote: listening on port \(port.map(String.init) ?? "?")")
        case .failed(let error):
            log("Remote: listener failed (\(error)); retrying")
            isListening = false
            scheduleRestart()
        default:
            break
        }
    }

    private func scheduleRestart() {
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, let pairing = self.pairing else { return }
            self.start(pairing: pairing)
        }
    }

    private func accept(_ connection: NWConnection, generation: Int) {
        guard generation == self.generation else { connection.cancel(); return }
        guard peers.count < Self.maxRemotes else {
            log("Remote: refused a connection, \(Self.maxRemotes) Remotes already connected")
            connection.cancel()
            return
        }
        let id = UUID()
        let channel = RemoteChannel(connection: connection)
        let peer = Peer(channel: channel)
        peers[id] = peer
        channel.onReady = { [weak self, weak peer] in
            guard let self, let peer else { return }
            peer.isReady = true
            self.connected.append(ConnectedRemote(id: id, name: peer.name, since: Date()))
            self.send(.snapshot(self.host.snapshot()), to: peer)
        }
        channel.onFrame = { [weak self, weak peer] frame in
            guard let self, let peer else { return }
            self.received(frame, from: peer, id: id)
        }
        channel.onWaiting = { [weak channel] _ in channel?.cancel() }
        channel.onClose = { [weak self, weak peer] _ in
            guard let self else { return }
            if let peer, peer.isReady { self.log("Remote \(peer.name): disconnected") }
            peer?.mediaLane?.cancel()
            self.peers[id] = nil
            // A Remote's unlock lasts only as long as the connection that unlocked.
            self.host.connectionEnded(id)
            self.connected.removeAll { $0.id == id }
        }
        channel.start()
    }

    // MARK: - Messages

    private func received(_ frame: Data, from peer: Peer, id: UUID) {
        switch RemoteWire.decode(RemoteToBooth.self, from: frame) {
        case .message(.hello(let hello)):
            peer.name = String(hello.deviceName.prefix(60))
            if let i = connected.firstIndex(where: { $0.id == id }) { connected[i].name = peer.name }
            log("Remote \(peer.name): connected (app \(hello.appVersion))")
        case .message(.command(let request)):
            if RemoteHost.waits(request.command) {
                // Delete everywhere plans first (reading the item and waiting for an Original Shots
                // save) and Unlock derives the key and decrypts, so each answers when done; the Host
                // refuses a second deletion of the same item, or a second unlock, meanwhile.
                let name = peer.name
                Task { [weak self, weak peer] in
                    guard let self else { return }
                    let reply = await self.host.perform(request, from: name, connection: id)
                    if let peer, self.peers[id] === peer {
                        self.send(.reply(reply), to: peer)
                    } else {
                        // It closed while unlocking: an unlock it won must not outlive it.
                        self.host.connectionEnded(id)
                    }
                    self.broadcast(self.host.snapshot())
                }
                return
            }
            let reply = host.handle(request, from: peer.name, connection: id)
            send(.reply(reply), to: peer)
            broadcast(host.snapshot())
        case .message(.media(let request)):
            // Answered beside the snapshots, never ahead of them: the Host builds thumbnails and
            // reads full-size slices off the main actor, and nothing changed, so no snapshot follows.
            let previous = peer.mediaLane
            peer.mediaLane = Task { [weak self, weak peer] in
                await previous?.value
                guard let self, let peer, !Task.isCancelled else { return }
                let reply = await self.host.media(request, from: peer.name, connection: id)
                guard !Task.isCancelled else { return }
                // A chunk is about 1.4 MB on the wire, so it's encoded off the main actor, and a
                // snapshot that's due goes out first rather than queueing behind it. The Remote
                // asks for the next chunk only after this one arrives, so at most one chunk is
                // ever ahead of a snapshot on the connection.
                let frame = await Task.detached(priority: .utility) { try? RemoteWire.encode(BoothToRemote.media(reply)) }.value
                guard !Task.isCancelled, let frame else { return }
                if case .chunk = reply.result { self.sendSnapshotIfDue() }
                peer.channel.send(frame)
            }
        case .unsupportedVersion(let version):
            // The Remote sees our version in the snapshot and tells the Operator to update.
            if !peer.loggedVersionMismatch { log("Remote \(peer.name): protocol v\(version), booth is v\(RemoteProtocol.version)") }
            peer.loggedVersionMismatch = true
        case .malformed:
            // A newer Remote's Preset: refused with a reason rather than left unanswered.
            if let start = RemoteWire.unknownPresetStart(in: frame) {
                send(.reply(host.refuseUnknownPreset(start, from: peer.name)), to: peer)
                return
            }
            log("Remote \(peer.name): unreadable message")
        }
    }

    private func send(_ message: BoothToRemote, to peer: Peer) {
        guard let frame = try? RemoteWire.encode(message) else { return }
        peer.channel.send(frame)
    }

    private func broadcast(_ snapshot: BoothSnapshot) {
        let ready = peers.values.filter(\.isReady)
        guard !ready.isEmpty, let frame = try? RemoteWire.encode(BoothToRemote.snapshot(snapshot)) else { return }
        for peer in ready { peer.channel.send(frame) }
        lastSent = snapshot
        ticksSinceSend = 0
    }

    /// Sends on change (at most every `tick`) and at least every `heartbeat`.
    private func startPump() {
        pump?.cancel()
        pump = Task { [weak self, clock, tick] in
            while !Task.isCancelled {
                do { try await clock.sleep(for: tick) } catch { return }
                guard let self else { return }
                guard self.peers.values.contains(where: \.isReady) else { continue }
                self.ticksSinceSend += 1
                self.sendSnapshotIfDue()
            }
        }
    }

    /// Broadcasts the snapshot if it changed since the last one sent or the heartbeat is due.
    private func sendSnapshotIfDue() {
        let snapshot = host.snapshot()
        let due = tick * ticksSinceSend >= heartbeat
        if snapshot != lastSent || due { broadcast(snapshot) }
    }
}
