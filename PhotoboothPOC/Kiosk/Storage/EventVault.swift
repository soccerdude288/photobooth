import CommonCrypto
import CryptoKit
import Foundation

/// A Protected Event's keys, stored as `vault.json` in the Event folder.
///
/// The booth seals guest content with `publicKey` (HPKE, see `SealedFile`) without any password.
/// The matching private key is stored only wrapped: once under a key derived from the Event password
/// and once under one derived from the recovery key, each with PBKDF2-HMAC-SHA256 and AES-GCM.
/// Unwrapped, it lives only in memory as an `UnlockedVault`.
struct EventVault: Codable, Hashable, Sendable {
    static let fileName = "vault.json"
    static let defaultIterations = 600_000

    struct Wrap: Codable, Hashable, Sendable {
        var salt: Data
        var iterations: Int
        /// The raw X25519 private key, AES-GCM sealed (combined: nonce, ciphertext, tag).
        var sealedKey: Data
    }

    enum VaultError: Error, LocalizedError, Equatable {
        case wrongPassword
        case unsupportedVersion(Int)
        case keyDerivationFailed
        case corruptFile

        var errorDescription: String? {
            switch self {
            case .wrongPassword: return "That password doesn't open this Event."
            case .unsupportedVersion(let v): return "This Event was protected by a newer version of the app (vault \(v))."
            case .keyDerivationFailed: return "Couldn't derive the Event key."
            case .corruptFile: return "This protected item is damaged or doesn't belong to this Event."
            }
        }
    }

    var version = 1
    /// Raw X25519 public key.
    var publicKey: Data
    var password: Wrap
    var recovery: Wrap

    /// Makes a fresh key pair wrapped by `password` and by a new recovery key, which is returned
    /// for the Operator to write down. It is never stored.
    static func create(password: String, iterations: Int = defaultIterations) throws -> (vault: EventVault, recoveryKey: String) {
        let privateKey = Curve25519.KeyAgreement.PrivateKey()
        let recoveryKey = RecoveryKey.generate()
        let vault = EventVault(publicKey: privateKey.publicKey.rawRepresentation,
                               password: try wrap(privateKey, secret: password, purpose: "password", iterations: iterations),
                               recovery: try wrap(privateKey, secret: RecoveryKey.normalized(recoveryKey), purpose: "recovery",
                                                  iterations: iterations))
        return (vault, recoveryKey)
    }

    var sealingKey: Curve25519.KeyAgreement.PublicKey {
        get throws { try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey) }
    }

    func unlock(password secret: String) throws -> UnlockedVault {
        try unwrap(password, secret: secret, purpose: "password")
    }

    func unlock(recoveryKey: String) throws -> UnlockedVault {
        try unwrap(recovery, secret: RecoveryKey.normalized(recoveryKey), purpose: "recovery")
    }

    // MARK: Files

    static func load(fromEventDirectory dir: URL) throws -> EventVault? {
        let url = dir.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let vault = try JSONDecoder().decode(EventVault.self, from: Data(contentsOf: url))
        guard vault.version == 1 else { throw VaultError.unsupportedVersion(vault.version) }
        return vault
    }

    func write(toEventDirectory dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: dir.appendingPathComponent(Self.fileName), options: [.atomic, .completeFileProtection])
    }

    // MARK: Wrapping

    private static func wrap(_ key: Curve25519.KeyAgreement.PrivateKey, secret: String, purpose: String,
                             iterations: Int) throws -> Wrap {
        var salt = Data(count: 16)
        salt.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        let kek = try deriveKey(secret: secret, salt: salt, iterations: iterations)
        let sealed = try AES.GCM.seal(key.rawRepresentation, using: kek, authenticating: Data("photobooth-vault-v1|\(purpose)".utf8))
        guard let combined = sealed.combined else { throw VaultError.keyDerivationFailed }
        return Wrap(salt: salt, iterations: iterations, sealedKey: combined)
    }

    private func unwrap(_ wrap: Wrap, secret: String, purpose: String) throws -> UnlockedVault {
        let kek = try Self.deriveKey(secret: secret, salt: wrap.salt, iterations: wrap.iterations)
        let raw: Data
        do {
            raw = try AES.GCM.open(AES.GCM.SealedBox(combined: wrap.sealedKey), using: kek,
                                   authenticating: Data("photobooth-vault-v1|\(purpose)".utf8))
        } catch {
            throw VaultError.wrongPassword
        }
        let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw)
        guard privateKey.publicKey.rawRepresentation == publicKey else { throw VaultError.wrongPassword }
        return UnlockedVault(privateKey: privateKey)
    }

    /// PBKDF2-HMAC-SHA256 → a 256-bit AES key. The password's bytes and the raw derived bytes are
    /// zeroed before returning (a Swift `String` itself can't be wiped; callers drop theirs).
    static func deriveKey(secret: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        var password = Array(secret.precomposedStringWithCanonicalMapping.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        defer {
            password.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
            derived.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        }
        let status = salt.withUnsafeBytes { saltBytes in
            password.withUnsafeBufferPointer { passwordBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     passwordBytes.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) },
                                     passwordBytes.count,
                                     saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                                     &derived, derived.count)
            }
        }
        guard status == kCCSuccess else { throw VaultError.keyDerivationFailed }
        return SymmetricKey(data: derived)
    }
}

/// An Event's private key, in memory only while the Operator has the Event unlocked.
struct UnlockedVault: @unchecked Sendable {
    let privateKey: Curve25519.KeyAgreement.PrivateKey

    func open(_ url: URL) throws -> SealedFile.Opened { try SealedFile.open(url, privateKey: privateKey) }

    /// Writes the body to `destination` (streamed) and returns the header.
    @discardableResult
    func open(_ url: URL, writingBodyTo destination: URL) throws -> Data {
        try SealedFile.open(url, privateKey: privateKey, writingBodyTo: destination)
    }
}

/// The one-time recovery key: 6 groups of 4 characters from an alphabet without look-alikes
/// (no I, L, O, 0 or 1), about 119 bits.
enum RecoveryKey {
    static let alphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")

    static func generate() -> String {
        var chars: [Character] = []
        while chars.count < 24 {
            var byte: UInt8 = 0
            _ = SecRandomCopyBytes(kSecRandomDefault, 1, &byte)
            // Rejection sampling keeps every character equally likely.
            if Int(byte) < 256 - 256 % alphabet.count { chars.append(alphabet[Int(byte) % alphabet.count]) }
        }
        return stride(from: 0, to: 24, by: 4).map { String(chars[$0..<$0 + 4]) }.joined(separator: "-")
    }

    /// Uppercased, separators and spaces dropped, so "abcd efgh-…" and "ABCD-EFGH-…" match.
    static func normalized(_ text: String) -> String {
        String(text.uppercased().filter { $0.isLetter || $0.isNumber })
    }
}

/// A sealed item on disk: HPKE (X25519, HKDF-SHA256, AES-256-GCM) to the Event's public key,
/// streamed in chunks so a long Guestbook Message is never held whole in memory.
///
///     "PBSEALD1"                               8-byte magic
///     UInt16 BE  length of the encapsulated key, then the key
///     chunks:    UInt32 BE length, then HPKE ciphertext (+ tag)
///
/// Chunk 0 is the header (the item's metadata JSON, possibly empty); the body follows in
/// `chunkSize` chunks. Each chunk authenticates one flag byte, 1 on the last chunk, so a file cut
/// short at a chunk boundary is rejected; HPKE's sequence numbers reject dropped or reordered chunks.
enum SealedFile {
    static let fileExtension = "sealed"
    static let chunkSize = 1 << 20
    static let magic = Data("PBSEALD1".utf8)
    static let suite = HPKE.Ciphersuite(kem: .Curve25519_HKDF_SHA256, kdf: .HKDF_SHA256, aead: .AES_GCM_256)
    static let info = Data("photobooth sealed item v1".utf8)

    struct Opened: Sendable {
        var header: Data
        var body: Data
    }

    /// Seals `header` and `body` to `url`, written atomically.
    static func seal(header: Data, body: Data, to url: URL, publicKey: Curve25519.KeyAgreement.PublicKey) throws {
        try write(to: url, header: header, publicKey: publicKey) { emit in
            var offset = 0
            repeat {
                let end = min(offset + chunkSize, body.count)
                try emit(body.subdata(in: offset..<end), end == body.count)
                offset = end
            } while offset < body.count
        }
    }

    /// Seals `header` and the file at `source` (read in chunks) to `url`, written atomically.
    static func seal(header: Data, bodyFileAt source: URL, to url: URL, publicKey: Curve25519.KeyAgreement.PublicKey) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try write(to: url, header: header, publicKey: publicKey) { emit in
            var chunk = try input.read(upToCount: chunkSize) ?? Data()
            while true {
                let next = chunk.count == chunkSize ? (try input.read(upToCount: chunkSize) ?? Data()) : Data()
                try emit(chunk, next.isEmpty)
                if next.isEmpty { return }
                chunk = next
            }
        }
    }

    private static func write(to url: URL, header: Data, publicKey: Curve25519.KeyAgreement.PublicKey,
                              body: ((Data, Bool) throws -> Void) throws -> Void) throws {
        var sender = try HPKE.Sender(recipientKey: publicKey, ciphersuite: suite, info: info)
        let partial = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).partial")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: partial.path, contents: nil,
                                             attributes: [.protectionKey: FileProtectionType.complete]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            let output = try FileHandle(forWritingTo: partial)
            defer { try? output.close() }
            let key = sender.encapsulatedKey
            try output.write(contentsOf: magic + bigEndian(UInt16(key.count)) + key)
            func emit(_ plaintext: Data, isLast: Bool) throws {
                let sealed = try sender.seal(plaintext, authenticating: Data([isLast ? 1 : 0]))
                try output.write(contentsOf: bigEndian(UInt32(sealed.count)) + sealed)
            }
            try emit(header, isLast: false)
            try body { try emit($0, isLast: $1) }
            try output.synchronize()
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: partial)
            } else {
                try FileManager.default.moveItem(at: partial, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }

    // MARK: Opening

    static func open(_ url: URL, privateKey: Curve25519.KeyAgreement.PrivateKey) throws -> Opened {
        var body = Data()
        let header = try read(url, privateKey: privateKey) { body.append($0) }
        return Opened(header: header, body: body)
    }

    /// Streams the body into `destination` (replaced; removed again on failure) and returns the header.
    static func open(_ url: URL, privateKey: Curve25519.KeyAgreement.PrivateKey, writingBodyTo destination: URL) throws -> Data {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: destination)
        guard fm.createFile(atPath: destination.path, contents: nil, attributes: [.protectionKey: FileProtectionType.complete]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            return try read(url, privateKey: privateKey) { try output.write(contentsOf: $0) }
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
    }

    /// Just the header, without decrypting the body.
    static func openHeader(_ url: URL, privateKey: Curve25519.KeyAgreement.PrivateKey) throws -> Data {
        try read(url, privateKey: privateKey, headerOnly: true) { _ in }
    }

    /// True when the file starts with the sealed-item magic (no key needed).
    static func isSealed(_ url: URL) -> Bool {
        guard let input = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? input.close() }
        return (try? input.read(upToCount: magic.count)) == magic
    }

    private static func read(_ url: URL, privateKey: Curve25519.KeyAgreement.PrivateKey, headerOnly: Bool = false,
                             body: (Data) throws -> Void) throws -> Data {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        func exactly(_ count: Int) throws -> Data {
            let data = try input.read(upToCount: count) ?? Data()
            guard data.count == count else { throw EventVault.VaultError.corruptFile }
            return data
        }
        guard try exactly(magic.count) == magic else { throw EventVault.VaultError.corruptFile }
        let keyLength = Int(try exactly(2).reduce(0) { $0 << 8 | UInt16($1) })
        var recipient: HPKE.Recipient
        do {
            recipient = try HPKE.Recipient(privateKey: privateKey, ciphersuite: suite, info: info,
                                           encapsulatedKey: try exactly(keyLength))
        } catch let error as EventVault.VaultError { throw error } catch { throw EventVault.VaultError.corruptFile }
        func nextChunk() throws -> (Data, Bool)? {
            guard let lengthBytes = try input.read(upToCount: 4), !lengthBytes.isEmpty else { return nil }
            guard lengthBytes.count == 4 else { throw EventVault.VaultError.corruptFile }
            let length = Int(lengthBytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            guard length <= chunkSize + 64 else { throw EventVault.VaultError.corruptFile }
            let sealed = try exactly(length)
            // Try "not last" first: almost every chunk is.
            if let plain = try? recipient.open(sealed, authenticating: Data([0])) { return (plain, false) }
            if let plain = try? recipient.open(sealed, authenticating: Data([1])) { return (plain, true) }
            throw EventVault.VaultError.corruptFile
        }
        guard let (header, headerIsLast) = try nextChunk(), !headerIsLast else { throw EventVault.VaultError.corruptFile }
        if headerOnly { return header }
        while true {
            guard let (chunk, isLast) = try nextChunk() else { throw EventVault.VaultError.corruptFile }
            try body(chunk)
            if isLast { break }
        }
        guard (try input.read(upToCount: 1) ?? Data()).isEmpty else { throw EventVault.VaultError.corruptFile }
        return header
    }

    private static func bigEndian<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
}
