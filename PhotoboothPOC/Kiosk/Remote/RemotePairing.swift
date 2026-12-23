import Foundation
import Observation
import Security

/// The shared secret that lets a Remote connect to one booth. The booth holds
/// one; a phone holds one per booth it was paired with. The secret is the TLS pre-shared key.
struct BoothPairing: Codable, Hashable, Sendable, Identifiable {
    var boothID: UUID
    /// What a Remote calls the booth ("Booth 3F2A" until the Operator renames it).
    var name: String
    /// 256 random bits.
    var secret: Data

    var id: UUID { boothID }

    static func generate(boothID: UUID = UUID(), name: String? = nil) -> BoothPairing {
        BoothPairing(boothID: boothID, name: name ?? defaultName(for: boothID), secret: randomSecret())
    }

    static func defaultName(for boothID: UUID) -> String { "Booth \(boothID.uuidString.prefix(4))" }

    static func randomSecret() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            // SecRandomCopyBytes doesn't fail in practice; the system generator is the fallback.
            var generator = SystemRandomNumberGenerator()
            bytes = bytes.map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        }
        return Data(bytes)
    }
}

/// The `pbremote://pair` URL the booth's QR encodes and the Remote's scanner reads:
/// `pbremote://pair?v=1&id=<booth UUID>&name=<booth name>&key=<secret, base64url>`.
enum RemotePairingLink {
    static let scheme = "pbremote"
    static let host = "pair"

    static func url(for pairing: BoothPairing) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [
            URLQueryItem(name: "v", value: String(RemoteProtocol.version)),
            URLQueryItem(name: "id", value: pairing.boothID.uuidString),
            URLQueryItem(name: "name", value: pairing.name),
            URLQueryItem(name: "key", value: base64URL(pairing.secret)),
        ]
        // Only fails for malformed components, which these never are.
        return components.url ?? URL(string: "\(scheme)://\(host)")!
    }

    enum ParseError: Error, Equatable {
        /// Not a booth pairing code at all.
        case notAPairingCode
        /// A pairing code from another version of the app: "Update the app on both devices".
        case unsupportedVersion(Int)
    }

    static func pairing(from string: String) -> Result<BoothPairing, ParseError> {
        guard let components = URLComponents(string: string), components.scheme == scheme, components.host == host,
              let items = components.queryItems else { return .failure(.notAPairingCode) }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let version = value("v").flatMap(Int.init) else { return .failure(.notAPairingCode) }
        guard version == RemoteProtocol.version else { return .failure(.unsupportedVersion(version)) }
        guard let id = value("id").flatMap(UUID.init(uuidString:)),
              let secret = value("key").flatMap(data(base64URL:)), secret.count == 32 else { return .failure(.notAPairingCode) }
        let name = value("name").flatMap { $0.isEmpty ? nil : $0 } ?? BoothPairing.defaultName(for: id)
        return .success(BoothPairing(boothID: id, name: name, secret: secret))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func data(base64URL string: String) -> Data? {
        var base64 = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}

// MARK: - Storage

/// Where secrets are kept: the Keychain on a device, memory in tests and previews.
protocol SecretStore: Sendable {
    func read(_ account: String) -> Data?
    @discardableResult func write(_ data: Data, for account: String) -> Bool
    func delete(_ account: String)
}

/// Generic-password items for this device only, never synced to iCloud.
struct KeychainSecretStore: SecretStore {
    /// `com.example.photobooth.remote`, or the test sandbox's (`KioskLaunch.storage`).
    var service = KioskLaunch.storage.keychainService("remote")

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    func read(_ account: String) -> Data? {
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    @discardableResult
    func write(_ data: Data, for account: String) -> Bool {
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query(account) as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = query(account)
        add[kSecValueData as String] = data
        // Readable after the first unlock, so a booth relaunched behind the lock screen still pairs.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}

final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    init() {}

    func read(_ account: String) -> Data? { lock.withLock { items[account] } }
    @discardableResult func write(_ data: Data, for account: String) -> Bool { lock.withLock { items[account] = data }; return true }
    func delete(_ account: String) { lock.withLock { _ = items.removeValue(forKey: account) } }
}

/// The booth's own pairing: created on first use, replaced by "Reset Remote pairing".
@Observable
@MainActor
final class BoothPairingStore {
    static let account = "booth-pairing"

    /// The current pairing. Reading it creates one the first time.
    private(set) var pairing: BoothPairing
    /// The Keychain refused the pairing; it works until relaunch, then a new one is made.
    private(set) var saveFailed = false
    @ObservationIgnored private let store: any SecretStore

    /// - Parameter namePrefix: starts a new pairing's name, which is also the booth's Bonjour name
    ///   ("Test Booth 3F2A" in a test sandbox, so a test booth never passes for the real one).
    init(store: any SecretStore, namePrefix: String = "") {
        self.store = store
        if let data = store.read(Self.account), let saved = try? JSONDecoder().decode(BoothPairing.self, from: data) {
            pairing = saved
        } else {
            let boothID = UUID()
            pairing = .generate(boothID: boothID, name: namePrefix + BoothPairing.defaultName(for: boothID))
            save()
        }
    }

    /// A new secret under the same booth ID and name: every paired Remote stops working.
    func reset() {
        pairing = BoothPairing.generate(boothID: pairing.boothID, name: pairing.name)
        save()
    }

    func rename(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != pairing.name else { return }
        pairing.name = String(trimmed.prefix(40))
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(pairing) else { saveFailed = true; return }
        saveFailed = !store.write(data, for: Self.account)
    }
}
