import Foundation
import Network
import Observation

/// The Remote's end of one connection to a paired booth: TLS with the pairing's key, a hello,
/// then snapshots in and commands out. Finding the booth (Bonjour) and reconnecting belong to
/// whoever owns the client; `connect()` may be called again after it closes.
@Observable
@MainActor
final class RemoteClient {
    enum State: Equatable, Sendable {
        case idle
        case connecting
        case connected
        /// The booth refused the key: it was reset, or this is another booth.
        case pairingRejected
        /// The booth runs another protocol version: "Update the app on both devices".
        case versionMismatch(booth: Int)
        /// The link ended or never came up; the description is for logs.
        case disconnected(String?)
    }

    let pairing: BoothPairing
    let endpoint: NWEndpoint
    private(set) var state: State = .idle
    /// The latest snapshot; kept after a disconnect so the dashboard can show it as stale.
    private(set) var snapshot: BoothSnapshot?
    /// When the last message from the booth arrived ("Updated n s ago").
    private(set) var lastMessageAt: Date?

    @ObservationIgnored private let hello: RemoteHello
    @ObservationIgnored private let sendTimeout: Duration
    @ObservationIgnored private var channel: RemoteChannel?
    @ObservationIgnored private var pending: [UUID: CheckedContinuation<RemoteResult?, Never>] = [:]
    @ObservationIgnored private let mediaTimeout: Duration
    @ObservationIgnored private var pendingMedia: [UUID: CheckedContinuation<RemoteMediaResult?, Never>] = [:]
    /// Where `download` writes full-size files while the Remote uses them (tests use their own).
    @ObservationIgnored var downloadFolder = RemoteDownload.defaultFolder

    /// - Parameters:
    ///   - sendTimeout: how long `send` waits for the booth's reply before giving up.
    ///   - mediaTimeout: how long a Gallery request waits; the booth answers one at a time, so longer.
    init(pairing: BoothPairing, endpoint: NWEndpoint, deviceName: String, appVersion: String = RemoteHost.bundleVersion,
         sendTimeout: Duration = .seconds(5), mediaTimeout: Duration = .seconds(10)) {
        self.pairing = pairing
        self.endpoint = endpoint
        self.hello = RemoteHello(deviceName: deviceName, appVersion: appVersion)
        self.sendTimeout = sendTimeout
        self.mediaTimeout = mediaTimeout
    }

    func connect() {
        guard channel == nil else { return }
        state = .connecting
        let channel = RemoteChannel(connection: NWConnection(to: endpoint, using: RemoteTLS.parameters(secret: pairing.secret)))
        self.channel = channel
        channel.onReady = { [weak self, weak channel] in
            guard let self, let channel else { return }
            self.state = .connected
            if let frame = try? RemoteWire.encode(RemoteToBooth.hello(self.hello)) { channel.send(frame) }
        }
        channel.onFrame = { [weak self] frame in self?.received(frame) }
        channel.onWaiting = { [weak self] error in
            // A rejected handshake retries forever; stop and say why instead.
            self?.end(Self.isHandshakeFailure(error) ? .pairingRejected : .disconnected("\(error)"))
        }
        channel.onClose = { [weak self] error in
            guard let self else { return }
            let state: State = error.map { Self.isHandshakeFailure($0) ? .pairingRejected : .disconnected("\($0)") }
                ?? .disconnected(nil)
            self.end(state)
        }
        channel.start()
    }

    func disconnect() { end(.idle) }

    /// How long Delete everywhere may take at the booth: it plans first (reading the item, waiting for
    /// an Original Shots save) and then runs every local step.
    static let deleteTimeout: Duration = .seconds(30)
    /// How long Get QR code may take at the booth: the upload's own limit is 30 s.
    static let uploadTimeout: Duration = .seconds(40)
    /// How long an unlock may take at the booth: deriving the key, then decrypting every item.
    static let unlockTimeout: Duration = .seconds(90)

    /// Sends a command and waits for the booth's reply; nil if the link ends or no reply comes in
    /// `sendTimeout` (`deleteTimeout` for Delete everywhere, `unlockTimeout` for Unlock).
    func send(_ command: RemoteCommand) async -> RemoteResult? {
        guard state == .connected, let channel else { return nil }
        let request = RemoteRequest(command: command)
        guard let frame = try? RemoteWire.encode(RemoteToBooth.command(request)) else { return nil }
        var sendTimeout = sendTimeout
        if case .deleteEverywhere = command { sendTimeout = max(sendTimeout, Self.deleteTimeout) }
        if case .unlockEvent = command { sendTimeout = max(sendTimeout, Self.unlockTimeout) }
        if case .uploadForQRCode = command { sendTimeout = max(sendTimeout, Self.uploadTimeout) }
        let timeout = Task { [weak self, sendTimeout] in
            try? await Task.sleep(for: sendTimeout)
            guard !Task.isCancelled else { return }
            self?.pending.removeValue(forKey: request.id)?.resume(returning: nil)
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { continuation in
            pending[request.id] = continuation
            channel.send(frame)
        }
    }

    /// One page of the booth's Gallery, newest first; nil if the link ends or no answer comes in time.
    func listMedia(page: Int, pageSize: Int) async -> RemoteMediaResult? {
        await request(.listMedia(page: page, pageSize: pageSize))
    }

    /// An item's thumbnail JPEG; nil if the link ends or no answer comes in time.
    func thumbnail(id: UUID) async -> RemoteMediaResult? {
        await request(.thumbnail(id: id))
    }

    /// Sends a Gallery request and waits up to `mediaTimeout` for the booth's answer. Cancelling
    /// the calling task stops the wait at once (nil); a late answer is dropped.
    func request(_ query: RemoteMediaQuery) async -> RemoteMediaResult? {
        guard state == .connected, let channel, !Task.isCancelled else { return nil }
        let request = RemoteMediaRequest(query: query)
        guard let frame = try? RemoteWire.encode(RemoteToBooth.media(request)) else { return nil }
        let timeout = Task { [weak self, mediaTimeout] in
            try? await Task.sleep(for: mediaTimeout)
            guard !Task.isCancelled else { return }
            self?.pendingMedia.removeValue(forKey: request.id)?.resume(returning: nil)
        }
        defer { timeout.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pendingMedia[request.id] = continuation
                channel.send(frame)
            }
        } onCancel: {
            // Runs after the continuation is stored: this hop waits for the main actor.
            Task { @MainActor [weak self] in self?.pendingMedia.removeValue(forKey: request.id)?.resume(returning: nil) }
        }
    }

    /// Fetches a Composite's or GIF's full-size file one chunk at a time (never more than one
    /// request in flight, so the booth's snapshots keep their cadence) into a temp file, and
    /// reports bytes received of the total after each chunk. Cancelling the calling task stops
    /// further requests and deletes the partial file; so does any failure, including a dropped
    /// connection, and nothing is retried. The returned `RemoteDownload` deletes its file when
    /// discarded.
    func download(id: UUID, chunkLength: Int = RemoteMediaChunk.maxLength,
                  progress: @MainActor (_ received: Int, _ total: Int) -> Void = { _, _ in }) async throws -> RemoteDownload {
        var file: RemoteDownload.Writer?
        do {
            var offset = 0
            var total: Int?
            var contentType: String?
            repeat {
                try Task.checkCancellation()
                guard let result = await request(.fetchMedia(id: id, offset: offset, length: chunkLength)) else {
                    try Task.checkCancellation()
                    throw state == .connected ? RemoteDownloadError.noAnswer : RemoteDownloadError.disconnected
                }
                try Task.checkCancellation()
                let chunk: RemoteMediaChunk
                switch result {
                case .chunk(let received): chunk = received
                case .locked: throw RemoteDownloadError.locked
                case .notFound: throw RemoteDownloadError.notFound
                case .refused(let refusal): throw RemoteDownloadError.refused(refusal)
                case .page, .thumbnail, .eventSetup, .liveFrame: throw RemoteDownloadError.unexpectedReply
                }
                // The booth answers exactly what was asked, and the file doesn't change underneath.
                guard chunk.offset == offset, chunk.total >= 0, chunk.data.count <= chunkLength,
                      offset + chunk.data.count <= chunk.total, !chunk.data.isEmpty || chunk.total == 0,
                      total == nil || total == chunk.total, contentType == nil || contentType == chunk.contentType
                else { throw RemoteDownloadError.unexpectedReply }
                total = chunk.total
                contentType = chunk.contentType
                if file == nil { file = try RemoteDownload.Writer(in: downloadFolder, contentType: chunk.contentType) }
                try file?.append(chunk.data)
                offset += chunk.data.count
                progress(offset, chunk.total)
            } while offset < total ?? 0
            guard let file, let total, let contentType else { throw RemoteDownloadError.unexpectedReply }
            return try file.finish(contentType: contentType, size: total)
        } catch {
            file?.discard()
            throw error
        }
    }

    private func received(_ frame: Data) {
        switch RemoteWire.decode(BoothToRemote.self, from: frame) {
        case .message(.snapshot(let snapshot)):
            self.snapshot = snapshot
            lastMessageAt = Date()
        case .message(.reply(let reply)):
            lastMessageAt = Date()
            pending.removeValue(forKey: reply.requestID)?.resume(returning: reply.result)
        case .message(.media(let reply)):
            lastMessageAt = Date()
            pendingMedia.removeValue(forKey: reply.requestID)?.resume(returning: reply.result)
        case .unsupportedVersion(let version):
            end(.versionMismatch(booth: version))
        case .malformed:
            break
        }
    }

    private func end(_ state: State) {
        // Only the first reason a connection ends is kept.
        guard let channel else {
            if state == .idle { self.state = .idle }
            return
        }
        self.channel = nil
        channel.onClose = { _ in }
        channel.onWaiting = { _ in }
        channel.cancel()
        self.state = state
        for continuation in pending.values { continuation.resume(returning: nil) }
        pending = [:]
        for continuation in pendingMedia.values { continuation.resume(returning: nil) }
        pendingMedia = [:]
    }

    private static func isHandshakeFailure(_ error: NWError) -> Bool {
        if case .tls = error { return true }
        return false
    }
}
