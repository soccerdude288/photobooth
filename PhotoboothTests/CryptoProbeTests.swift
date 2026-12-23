import AppleArchive
import CommonCrypto
import CryptoKit
import Foundation
import Network
import Security
import System
import Testing
@testable import PhotoboothPOC

// What Apple's own crypto frameworks actually do on iOS 26, checked before choosing between them. Each test
// prints a "CRYPTO-PROBE" line and asserts what the design relies on.

private func probe(_ line: String) { print("CRYPTO-PROBE \(line)") }

@MainActor
private func eventually(within timeout: Duration = .seconds(5), _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

// MARK: - TLS

/// One side's TLS settings: the PSK, a version range and the suites it offers (none: the system's).
private struct TLSConfig: CustomStringConvertible {
    var name: String
    var min: tls_protocol_version_t
    var max: tls_protocol_version_t
    var suites: [UInt16] = []
    /// A certificate instead of the PSK: the server presents `probeIdentity`, the client accepts it.
    var certificate = false

    var description: String { name }

    func parameters(secret: Data, server: Bool = true) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        if certificate {
            if server, let identity = probeIdentity() {
                sec_protocol_options_set_local_identity(options, sec_identity_create(identity)!)
            } else {
                sec_protocol_options_set_verify_block(options, { _, _, complete in complete(true) }, .main)
            }
        } else {
            let key = secret.withUnsafeBytes { DispatchData(bytes: $0) }
            let identity = Data(RemoteTLS.identity.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
            sec_protocol_options_add_pre_shared_key(options, key as __DispatchData, identity as __DispatchData)
        }
        for raw in suites {
            if let suite = tls_ciphersuite_t(rawValue: raw) { sec_protocol_options_append_tls_ciphersuite(options, suite) }
        }
        sec_protocol_options_set_min_tls_protocol_version(options, min)
        sec_protocol_options_set_max_tls_protocol_version(options, max)
        return NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    }

    static let today = TLSConfig(name: "today (1.2, PSK_AES_128_GCM)", min: .TLSv12, max: .TLSv12,
                                 suites: [UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256)])
    static let tls13 = TLSConfig(name: "1.3 only, system suites", min: .TLSv13, max: .TLSv13)
    static let tls13AES256 = TLSConfig(name: "1.3 only, AES_256_GCM_SHA384", min: .TLSv13, max: .TLSv13,
                                       suites: [tls_ciphersuite_t.AES_256_GCM_SHA384.rawValue])
    static let tls13ChaCha = TLSConfig(name: "1.3 only, CHACHA20_POLY1305", min: .TLSv13, max: .TLSv13,
                                       suites: [tls_ciphersuite_t.CHACHA20_POLY1305_SHA256.rawValue])
    static let tls12ECDHEChaCha = TLSConfig(name: "1.2, ECDHE_PSK_CHACHA20", min: .TLSv12, max: .TLSv12,
                                            suites: [UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256)])
    static let tls12PSK256 = TLSConfig(name: "1.2, PSK_AES_256_GCM_SHA384", min: .TLSv12, max: .TLSv12,
                                       suites: [UInt16(TLS_PSK_WITH_AES_256_GCM_SHA384)])
    /// TLS 1.3 with a (throwaway, self-signed P-256) certificate: what the pinned-identity fallback would get.
    static let tls13Certificate = TLSConfig(name: "1.3, certificate", min: .TLSv13, max: .TLSv13, certificate: true)
    /// The booth offers forward secrecy; Apple adds the plain PSK suites behind it.
    static let ecdhePSKFirst = TLSConfig(name: "1.2, ECDHE_PSK_CHACHA20 + PSK_AES_256", min: .TLSv12, max: .TLSv12,
                                         suites: [UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256),
                                                  UInt16(TLS_PSK_WITH_AES_256_GCM_SHA384)])
    /// A transition booth: TLS 1.3 for new Remotes, today's suite for old ones.
    static let transition = TLSConfig(name: "transition (1.2-1.3)", min: .TLSv12, max: .TLSv13,
                                      suites: [tls_ciphersuite_t.AES_256_GCM_SHA384.rawValue,
                                               UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256)])
}

/// A throwaway self-signed P-256 identity (CN=probe-booth, made with openssl for this probe only;
/// it protects nothing). iOS has no API to build a certificate, which is the pinned fallback's cost.
private func probeIdentity() -> SecIdentity? {
    let p12 = Data(base64Encoded: "MIIEJAIBAzCCA9IGCSqGSIb3DQEHAaCCA8MEggO/MIIDuzCCAmoGCSqGSIb3DQEHBqCCAlswggJXAgEAMIICUAYJKoZIhvcNAQcBMF8GCSqGSIb3DQEFDTBSMDEGCSqGSIb3DQEFDDAkBBAEFRY2P56gCCsjgCA5VcrDAgIIADAMBggqhkiG9w0CCQUAMB0GCWCGSAFlAwQBKgQQXmp5VxrxkLF6odhrGJOw1ICCAeApkGfbu5N1OpG+FSM7UZKb1TzKggYxRQvRIhBO/iiWvt0li7Bm6jdzIL/nOaEavzbWsqHR2FvA7W2Jz5YhoO2RqsNF0pVehfw2sexHunOK7LsyI90cv44X0vpyjGxCRx4vP1F2eHM68rpX16BVCYUkenuwj9w4mzqW4UzgHQ+v6UfGB200d7ygnzr2oHve7UnivVMHmtBFvyZAy4/lDR/VQ/ek4drES30x2swYH9pqlHfN5umcS5m+ImwALOKQCf2aFQdC4eT9XA2PcRXwv6r/VJGP4i+HaBsxy2uMy/hMS3LyPHMwomCNz4wxYGhZF0ZIHYM0gpkpvHxEmvi6CtiB3ZFrH93UfT3ZIpogSR7MNGrlPcO73btsO0IlD7U0S1aAc9whx1z4UmoYPxoXfGHWeDmODgXBobC371yK2negDtnsnBqfx/0/bn5oLcITVfGDG6/jfBrwOLvLn7dbCcgyHrjf/XZEDO+7Et3PXshcLV7g7Jx5L74JFDUZjiPDiFW/CeBgdoRseSzBO8vO45Wus7Rqpnw5q8BbEIzieyD8BDSP1MBdFbqbzAs0N0cTksgMYZJ/vwej7a7ldJEPG1rrqAJwLBkRqN5qfMTZHQnVZM3b7l0//vjI0BLqTRv9HS4wggFJBgkqhkiG9w0BBwGgggE6BIIBNjCCATIwggEuBgsqhkiG9w0BDAoBAqCB9zCB9DBfBgkqhkiG9w0BBQ0wUjAxBgkqhkiG9w0BBQwwJAQQddadQiMwKJJRndlfPUsTaAICCAAwDAYIKoZIhvcNAgkFADAdBglghkgBZQMEASoEEFSEQEh7y+uX/4kUAt/0xu8EgZAusw878sPXLP1jbTMChk0H15H1Rtdh2bLHtqQPG9UJLdV5b84BZvvAj6hGtj+uH4uyyI8Dikjb/TAkXc9brC+ZIlFDJ8nKEJARaKGrze3iLwmw9tEWkE4eFdKIYHFOMsMuxmw0+lVvjrRGxLIFFJVpPrMt0xc5ZB/sI+CALuaHSQNPyASjMMVqmPR/d1O3ggwxJTAjBgkqhkiG9w0BCRUxFgQUq/ylHutb+RCh71QElIbOyKXsYu8wSTAxMA0GCWCGSAFlAwQCAQUABCDk/p4s6c3gOTDaGrOY5m7XDfsGGy6f2CDxCNSk8bY+YwQQP+U7h2m+4hpep8Bfx7LtLQICCAA=")!
    var items: CFArray?
    guard SecPKCS12Import(p12 as CFData, [kSecImportExportPassphrase as String: "probe"] as CFDictionary, &items) == errSecSuccess,
          let first = (items as? [[String: Any]])?.first, let identity = first[kSecImportItemIdentity as String] else {
        probe("probeIdentity: import failed")
        return nil
    }
    return (identity as! SecIdentity)
}

/// The named curve in a TLS 1.2 ECDHE_PSK ServerKeyExchange (RFC 5489 §2), read from the server's
/// plaintext handshake records.
private func serverKeyExchangeCurve(_ bytes: Data) -> UInt16? {
    let b = [UInt8](bytes)
    var handshake: [UInt8] = []
    var i = 0
    while i + 5 <= b.count, b[i] == 0x16 {
        let length = Int(b[i + 3]) << 8 | Int(b[i + 4])
        guard i + 5 + length <= b.count else { break }
        handshake += b[(i + 5)..<(i + 5 + length)]
        i += 5 + length
    }
    var j = 0
    while j + 4 <= handshake.count {
        let type = handshake[j]
        let length = Int(handshake[j + 1]) << 16 | Int(handshake[j + 2]) << 8 | Int(handshake[j + 3])
        if type == 12, j + 4 + length <= handshake.count {
            var k = j + 4
            let hint = Int(handshake[k]) << 8 | Int(handshake[k + 1])
            k += 2 + hint
            guard handshake[k] == 3 else { return nil }
            return UInt16(handshake[k + 1]) << 8 | UInt16(handshake[k + 2])
        }
        j += 4 + length
    }
    return nil
}

private struct Negotiated: Equatable, CustomStringConvertible {
    var version: UInt16
    var suite: UInt16
    var description: String { String(format: "v0x%04X suite 0x%04X", version, suite) }

    init?(_ connection: NWConnection) {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return nil }
        let sec = metadata.securityProtocolMetadata
        version = sec_protocol_metadata_get_negotiated_tls_protocol_version(sec).rawValue
        suite = sec_protocol_metadata_get_negotiated_tls_ciphersuite(sec).rawValue
    }
}

/// The bytes a plaintext TCP relay saw each way, so the handshake can be read off the wire.
@MainActor
private final class Relay {
    let listener: NWListener
    var ready = false
    var toServer = Data()
    var toClient = Data()
    private var connections: [NWConnection] = []

    init(forwardingTo port: NWEndpoint.Port) throws {
        listener = try NWListener(using: .tcp)
        listener.newConnectionHandler = { [weak self] inbound in
            MainActor.assumeIsolated {
                guard let self else { return }
                let outbound = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
                self.connections += [inbound, outbound]
                inbound.start(queue: .main)
                outbound.start(queue: .main)
                self.pump(from: inbound, to: outbound, toServer: true)
                self.pump(from: outbound, to: inbound, toServer: false)
            }
        }
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { if case .ready = state { self?.ready = true } }
        }
        listener.start(queue: .main)
    }

    private func pump(from source: NWConnection, to sink: NWConnection, toServer: Bool) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let data, !data.isEmpty {
                    if toServer { self.toServer.append(data) } else { self.toClient.append(data) }
                    sink.send(content: data, completion: .contentProcessed { _ in })
                }
                if done || error != nil { sink.cancel(); return }
                self.pump(from: source, to: sink, toServer: toServer)
            }
        }
    }

    func cancel() { listener.cancel(); connections.forEach { $0.cancel() } }
}

/// What a TLS ClientHello or ServerHello says about the key exchange (RFC 8446 §4.1-4.2).
private struct Hello: CustomStringConvertible {
    var cipherSuites: [UInt16] = []
    var supportedGroups: [UInt16] = []
    var keyShareGroups: [UInt16] = []
    var pskModes: [UInt8] = []
    var extensions: [UInt16] = []
    var selectedVersion: UInt16?

    var description: String {
        func hex(_ values: [UInt16]) -> String { values.map { String(format: "%04X", $0) }.joined(separator: ",") }
        return "suites[\(hex(cipherSuites))] groups[\(hex(supportedGroups))] keyShare[\(hex(keyShareGroups))] "
            + "pskModes\(pskModes) ext[\(hex(extensions))] version \(selectedVersion.map { String(format: "%04X", $0) } ?? "-")"
    }

    /// Parses the first handshake message in `bytes` (one record), or nil if it isn't there yet.
    init?(_ bytes: Data) {
        let b = [UInt8](bytes)
        guard b.count >= 9, b[0] == 0x16 else { return nil }
        let recordLength = Int(b[3]) << 8 | Int(b[4])
        guard b.count >= 5 + recordLength else { return nil }
        var i = 5
        func u8() -> Int { defer { i += 1 }; return Int(b[i]) }
        func u16() -> Int { defer { i += 2 }; return Int(b[i]) << 8 | Int(b[i + 1]) }
        let type = u8()
        i += 3 // handshake length
        let isClient = type == 1
        guard type == 1 || type == 2 else { return nil }
        i += 2 + 32 // legacy_version, random
        i += u8() // session id
        if isClient {
            let n = u16()
            for _ in 0..<n / 2 { cipherSuites.append(UInt16(u16())) }
            i += u8() // compression methods
        } else {
            cipherSuites.append(UInt16(u16()))
            i += 1
        }
        guard i + 2 <= 5 + recordLength else { return }
        let end = i + 2 + u16()
        while i + 4 <= end {
            let ext = UInt16(u16())
            let length = u16()
            let next = i + length
            extensions.append(ext)
            switch ext {
            case 0x000A where isClient:
                let n = u16()
                for _ in 0..<n / 2 { supportedGroups.append(UInt16(u16())) }
            case 0x0033 where isClient:
                let listEnd = i + 2 + u16()
                while i + 4 <= listEnd { keyShareGroups.append(UInt16(u16())); i += u16() }
            case 0x0033:
                keyShareGroups.append(UInt16(u16()))
            case 0x002D:
                let n = u8()
                for _ in 0..<n { pskModes.append(UInt8(u8())) }
            case 0x002B where !isClient:
                selectedVersion = UInt16(u16())
            default:
                break
            }
            i = next
        }
    }
}

/// One loopback handshake: what each end negotiated, or how it failed, and the hellos on the wire.
@MainActor
private final class Handshake {
    var server: Result<Negotiated, NWError>?
    var client: Result<Negotiated, NWError>?
    var clientHello: Hello?
    var serverHello: Hello?
    var serverKeyExchangeCurve: UInt16?

    var bothReady: Bool {
        if case .success = server, case .success = client { return true }
        return false
    }

    /// The suite both ends agreed on, or nil if either isn't ready or they disagree.
    var suite: UInt16? {
        guard case .success(let s) = server, case .success(let c) = client, s.suite == c.suite else { return nil }
        return s.suite
    }

    var summary: String {
        func text(_ r: Result<Negotiated, NWError>?) -> String {
            switch r {
            case .success(let n): return "ready \(n)"
            case .failure(let e): return "failed \(e)"
            case nil: return "no result"
            }
        }
        return "server \(text(server)) | client \(text(client))"
    }

    static func run(server serverConfig: TLSConfig, client clientConfig: TLSConfig, serverSecret: Data,
                    clientSecret: Data) async throws -> Handshake {
        let result = Handshake()
        let listener = try NWListener(using: serverConfig.parameters(secret: serverSecret))
        var accepted: [NWConnection] = []
        listener.newConnectionHandler = { connection in
            MainActor.assumeIsolated {
                accepted.append(connection)
                connection.stateUpdateHandler = { state in
                    MainActor.assumeIsolated {
                        switch state {
                        case .ready: result.server = Negotiated(connection).map { .success($0) }
                        case .failed(let e), .waiting(let e): if result.server == nil { result.server = .failure(e) }
                        default: break
                        }
                    }
                }
                connection.start(queue: .main)
            }
        }
        var listening = false
        listener.stateUpdateHandler = { state in MainActor.assumeIsolated { if case .ready = state { listening = true } } }
        listener.start(queue: .main)
        defer { listener.cancel(); accepted.forEach { $0.cancel() } }
        guard await eventually({ listening }), let port = listener.port else { return result }

        let relay = try Relay(forwardingTo: port)
        defer { relay.cancel() }
        guard await eventually({ relay.ready }), let relayPort = relay.listener.port else { return result }

        let connection = NWConnection(host: "127.0.0.1", port: relayPort, using: clientConfig.parameters(secret: clientSecret, server: false))
        connection.stateUpdateHandler = { state in
            MainActor.assumeIsolated {
                switch state {
                case .ready: result.client = Negotiated(connection).map { .success($0) }
                case .failed(let e), .waiting(let e): if result.client == nil { result.client = .failure(e) }
                default: break
                }
            }
        }
        connection.start(queue: .main)
        defer { connection.cancel() }
        // Both ends ready, or either end failed (the other may never report).
        _ = await eventually {
            if case .failure = result.client { return true }
            if case .failure = result.server { return true }
            return result.client != nil && result.server != nil
        }
        result.clientHello = Hello(relay.toServer)
        result.serverHello = Hello(relay.toClient)
        result.serverKeyExchangeCurve = PhotoboothTests.serverKeyExchangeCurve(relay.toClient)
        return result
    }
}

private func secret() -> Data { BoothPairing.randomSecret() }

/// 0x11EC: X25519MLKEM768 (draft-ietf-tls-ecdhe-mlkem); 0x001D: X25519.
private let x25519MLKEM768: UInt16 = 0x11EC

@MainActor
@Suite(.serialized)
struct CryptoProbeTests {
    // MARK: Remote channel

    @Test func tlsMatrix() async throws {
        let configs: [TLSConfig] = [.today, .tls13, .tls13AES256, .tls13ChaCha, .tls12ECDHEChaCha, .tls12PSK256, .ecdhePSKFirst,
                                    .transition, .tls13Certificate]
        for config in configs {
            let key = secret()
            let right = try await Handshake.run(server: config, client: config, serverSecret: key, clientSecret: key)
            probe("tls \(config): right key → \(right.summary)")
            probe("tls \(config): ClientHello \(right.clientHello?.description ?? "none")")
            probe("tls \(config): ServerHello \(right.serverHello?.description ?? "none")")
            if let curve = right.serverKeyExchangeCurve { probe(String(format: "tls \(config): ServerKeyExchange curve %04X", curve)) }
            // Today's channel must come up, or the harness itself is broken.
            if config.name == TLSConfig.today.name { #expect(right.bothReady) }
            // What the chosen TLS setup relies on: forward secrecy over X25519 with the same PSK.
            if config.name == TLSConfig.ecdhePSKFirst.name {
                #expect(right.suite == UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256))
                #expect(right.serverKeyExchangeCurve == 0x001D)
            }
            guard !config.certificate else { continue } // no pairing key to get wrong
            let wrong = try await Handshake.run(server: config, client: config, serverSecret: key, clientSecret: secret())
            probe("tls \(config): wrong key → \(wrong.summary)")
            #expect(!wrong.bothReady, "\(config) must refuse a wrong key")
        }
    }

    /// Today's Remote (TLS 1.2 PSK) against candidate booths, and a new Remote against today's booth.
    @Test func mixedBuilds() async throws {
        let pairs: [(TLSConfig, TLSConfig)] = [(.tls13AES256, .today), (.today, .tls13AES256), (.transition, .today),
                                              (.transition, .tls13AES256), (.tls12ECDHEChaCha, .today),
                                              (.today, .tls12ECDHEChaCha), (.ecdhePSKFirst, .today), (.today, .ecdhePSKFirst)]
        for (server, client) in pairs {
            let key = secret()
            let run = try await Handshake.run(server: server, client: client, serverSecret: key, clientSecret: key)
            probe("mixed booth \(server) ← remote \(client): \(run.summary)")
            // Option A needs no re-pair: each new/old pairing still connects.
            if server.name == TLSConfig.ecdhePSKFirst.name, client.name == TLSConfig.today.name {
                #expect(run.suite == UInt16(TLS_PSK_WITH_AES_256_GCM_SHA384))
            }
            if server.name == TLSConfig.today.name, client.name == TLSConfig.ecdhePSKFirst.name {
                #expect(run.suite == UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))
            }
        }
    }

    /// What today's `RemoteClient` shows against an option-B booth (TLS 1.3, certificate, no PSK).
    @Test func olderRemoteAgainstCertificateBooth() async throws {
        let pairing = BoothPairing.generate()
        let listener = try NWListener(using: TLSConfig.tls13Certificate.parameters(secret: pairing.secret))
        var accepted: [NWConnection] = []
        listener.newConnectionHandler = { c in MainActor.assumeIsolated { accepted.append(c); c.start(queue: .main) } }
        var listening = false
        listener.stateUpdateHandler = { state in MainActor.assumeIsolated { if case .ready = state { listening = true } } }
        listener.start(queue: .main)
        defer { listener.cancel(); accepted.forEach { $0.cancel() } }
        #expect(await eventually { listening })
        let client = RemoteClient(pairing: pairing, endpoint: .hostPort(host: "127.0.0.1", port: listener.port!),
                                  deviceName: "Old iPhone", appVersion: "old")
        defer { client.disconnect() }
        client.connect()
        var seen: [RemoteClient.State] = []
        _ = await eventually(within: .seconds(10)) {
            if seen.last != client.state { seen.append(client.state) }
            if case .connecting = client.state { return false }
            return true
        }
        probe("older RemoteClient vs certificate booth: states \(seen)")
        #expect(client.state != .connected)
    }

    // MARK: Sealed items

    @Test func xWingHPKE() throws {
        let key = try XWingMLKEM768X25519.PrivateKey.generate()
        probe("xwing publicKey \(key.publicKey.rawRepresentation.count) B, seed \(key.seedRepresentation.count) B, "
              + "integrityChecked \(key.integrityCheckedRepresentation.count) B")
        let info = Data("probe".utf8)
        let suites: [(String, HPKE.Ciphersuite)] = [
            ("XWing_SHA256_AES_GCM_256", .XWingMLKEM768X25519_SHA256_AES_GCM_256),
            ("XWing_SHA256_ChaChaPoly", HPKE.Ciphersuite(kem: .XWingMLKEM768X25519, kdf: .HKDF_SHA256, aead: .chaChaPoly)),
            ("XWing_SHA512_AES_GCM_256", HPKE.Ciphersuite(kem: .XWingMLKEM768X25519, kdf: .HKDF_SHA512, aead: .AES_GCM_256)),
        ]
        for (name, suite) in suites {
            do {
                var sender = try HPKE.Sender(recipientKey: key.publicKey, ciphersuite: suite, info: info)
                let chunks = [Data(repeating: 1, count: 100), Data(repeating: 2, count: 1 << 20)]
                let sealed = try chunks.map { try sender.seal($0, authenticating: Data([0])) }
                // The vault would store the seed, wrapped; the recipient rebuilds the key from it.
                let restored = try XWingMLKEM768X25519.PrivateKey(seedRepresentation: key.seedRepresentation, publicKey: key.publicKey)
                var recipient = try HPKE.Recipient(privateKey: restored, ciphersuite: suite, info: info,
                                                   encapsulatedKey: sender.encapsulatedKey)
                let opened = try sealed.map { try recipient.open($0, authenticating: Data([0])) }
                probe("hpke \(name): ok, encapsulated key \(sender.encapsulatedKey.count) B, "
                      + "overhead \(sealed[0].count - chunks[0].count) B/chunk")
                #expect(opened == chunks)
            } catch {
                probe("hpke \(name): \(error)")
            }
        }
        // The chosen suite must work and its encapsulated key must fit today's UInt16 length.
        let sender = try HPKE.Sender(recipientKey: key.publicKey, ciphersuite: .XWingMLKEM768X25519_SHA256_AES_GCM_256, info: info)
        #expect(sender.encapsulatedKey.count < Int(UInt16.max))

        let clock = ContinuousClock()
        let t = clock.measure { for _ in 0..<50 { _ = try? HPKE.Sender(recipientKey: key.publicKey, ciphersuite: .XWingMLKEM768X25519_SHA256_AES_GCM_256, info: info) } }
        let x = Curve25519.KeyAgreement.PrivateKey()
        let t2 = clock.measure { for _ in 0..<50 { _ = try? HPKE.Sender(recipientKey: x.publicKey, ciphersuite: SealedFile.suite, info: info) } }
        probe("hpke setup per item: xwing \(t / 50), x25519 \(t2 / 50)")
    }

    // MARK: Vault wrap

    @Test func pbkdf2() throws {
        let password = Array("correct horse battery staple".utf8)
        let salt = [UInt8](repeating: 7, count: 16)
        func derive(_ prf: Int, _ rounds: UInt32) -> Duration {
            var out = [UInt8](repeating: 0, count: 32)
            return ContinuousClock().measure {
                _ = password.withUnsafeBufferPointer { p in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), UnsafeRawPointer(p.baseAddress!).assumingMemoryBound(to: CChar.self),
                                         p.count, salt, salt.count, CCPseudoRandomAlgorithm(prf), rounds, &out, out.count)
                }
            }
        }
        probe("pbkdf2 sha256 100k: \(derive(kCCPRFHmacAlgSHA256, 100_000)); sha512 100k: \(derive(kCCPRFHmacAlgSHA512, 100_000))")
        let rounds256 = CCCalibratePBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password.count, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 32, 1000)
        let rounds512 = CCCalibratePBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password.count, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512), 32, 1000)
        probe("pbkdf2 calibrated for 1 s here (Mac CPU): sha256 \(rounds256), sha512 \(rounds512)")
        #expect(rounds512 > 0)
    }

    /// Apple Encrypted Archive's password profile is the one memory-hard KDF Apple ships (scrypt).
    @Test func appleEncryptedArchiveScrypt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aea-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = FilePath(dir.appendingPathComponent("wrap.aea").path)
        let secretKey = Data((0..<64).map { UInt8($0) })

        func seal(_ password: String) throws {
            let context = ArchiveEncryptionContext(profile: .hkdf_sha256_aesctr_hmac__scrypt__none, compressionAlgorithm: .none)
            try context.setPassword(password)
            let file = try #require(ArchiveByteStream.fileStream(path: path, mode: .writeOnly, options: [.create, .truncate],
                                                                  permissions: FilePermissions(rawValue: 0o600)))
            let stream = try #require(ArchiveByteStream.encryptionStream(writingTo: file, encryptionContext: context))
            _ = try secretKey.withUnsafeBytes { try stream.write(from: $0) }
            try stream.close()
            try file.close()
        }
        func open(_ password: String) -> Data? {
            guard let file = ArchiveByteStream.fileStream(path: path, mode: .readOnly, options: [], permissions: FilePermissions(rawValue: 0o600)),
                  let context = ArchiveEncryptionContext(from: file), (try? context.setPassword(password)) != nil,
                  let stream = ArchiveByteStream.decryptionStream(readingFrom: file, encryptionContext: context) else { return nil }
            defer { try? stream.close(); try? file.close() }
            var out = [UInt8](repeating: 0, count: 128)
            guard let n = try? out.withUnsafeMutableBytes({ try stream.read(into: $0) }) else { return nil }
            return Data(out.prefix(n))
        }
        // An Event password is short; AEA refuses short passwords (13 chars refused, 32 accepted on iOS 26.5).
        // Its `password` setter traps on a refused one, so only `setPassword` is used.
        var accepted: String?
        for length in [7, 13, 32, 64, 128] where accepted == nil {
            let candidate = String(String(repeating: "a1", count: length).prefix(length))
            let context = ArchiveEncryptionContext(profile: .hkdf_sha256_aesctr_hmac__scrypt__none, compressionAlgorithm: .none)
            do {
                try context.setPassword(candidate)
                probe("aea setPassword \(length) chars: ok")
                if accepted == nil { accepted = candidate }
            } catch {
                probe("aea setPassword \(length) chars: \(error)")
            }
        }
        // An observation, not a requirement: nothing in the app uses AEA.
        guard let good = accepted else { probe("aea: no password length accepted"); return }
        let clock = ContinuousClock()
        let sealTime = try clock.measure { try seal(good) }
        var opened: Data?
        let openTime = clock.measure { opened = open(good) }
        var wrong: Data?
        let wrongTime = clock.measure { wrong = open(String(good.dropLast()) + "z") }
        let size = (try? FileManager.default.attributesOfItem(atPath: path.string)[.size] as? Int) ?? -1
        probe("aea scrypt: seal \(sealTime), open \(openTime), wrong password \(wrongTime) → "
              + "\(wrong == nil ? "refused" : "returned \(wrong!.count) B"), file \(size) B")
        #expect(opened == secretKey)
        #expect(wrong != secretKey)
    }
}
