import Foundation
import Network
import Security

/// TLS with the pairing's pre-shared key (Apple's Network.framework TicTacToe sample). Without
/// the key a peer can't finish the handshake, so nothing it sends is ever parsed.
enum RemoteTLS {
    /// The PSK identity. Per-device keys would put the device ID here instead.
    static let identity = "pb-remote"
    static let serviceType = "_pb-remote._tcp"

    static func parameters(secret: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let key = secret.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data(identity.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions, key as __DispatchData, identity as __DispatchData)
        if let suite = tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256)) {
            sec_protocol_options_append_tls_ciphersuite(tls.securityProtocolOptions, suite)
        }
        // PSK cipher suites are TLS 1.2.
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 2
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        // Infrastructure Wi-Fi only: peer-to-peer Wi-Fi competes with the printer's.
        parameters.includePeerToPeer = false
        return parameters
    }
}

/// One TLS connection carrying length-prefixed messages: a 4-byte big-endian length, then that
/// many bytes of JSON (`RemoteWire`). Shared by the booth (`RemoteServer`) and the Remote
/// (`RemoteClient`). Callbacks arrive on the main actor.
@MainActor
final class RemoteChannel {
    /// Larger frames end the connection; a snapshot is a few kilobytes.
    static let maxFrameLength = 4 << 20

    let connection: NWConnection
    var onReady: () -> Void = {}
    var onFrame: (Data) -> Void = { _ in }
    /// The connection ended (cancelled, failed or the peer closed it). Called once.
    var onClose: (NWError?) -> Void = { _ in }
    /// The connection is waiting to retry, usually because the handshake was rejected.
    var onWaiting: (NWError) -> Void = { _ in }

    private var closed = false

    init(connection: NWConnection) {
        self.connection = connection
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.handle(state) }
        }
        connection.start(queue: .main)
    }

    func send(_ frame: Data) {
        guard !closed else { return }
        var length = UInt32(frame.count).bigEndian
        var data = Data(bytes: &length, count: 4)
        data.append(frame)
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard error != nil else { return }
            MainActor.assumeIsolated { self?.close(error) }
        })
    }

    func cancel() { close(nil) }

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            onReady()
            receiveLength()
        case .waiting(let error):
            onWaiting(error)
        case .failed(let error):
            close(error)
        case .cancelled:
            close(nil)
        default:
            break
        }
    }

    private func close(_ error: NWError?) {
        guard !closed else { return }
        closed = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        onClose(error)
    }

    private func receiveLength() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, _, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                guard let data, data.count == 4, error == nil else { self.close(error); return }
                let length = Int(data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.bigEndian)
                guard length > 0, length <= Self.maxFrameLength else { self.close(nil); return }
                self.receiveBody(length)
            }
        }
    }

    private func receiveBody(_ length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                guard let data, data.count == length, error == nil else { self.close(error); return }
                self.onFrame(data)
                if !self.closed { self.receiveLength() }
            }
        }
    }
}
