import Foundation
import Observation

/// The booths this phone was paired with, kept in the Keychain as one JSON array.
/// Scanning a booth again replaces its pairing, so a booth whose pairing was reset just needs its
/// new code scanned.
@Observable
@MainActor
final class RemotePairingsStore {
    static let account = "remote-pairings"

    /// In the order they were first paired.
    private(set) var pairings: [BoothPairing]
    /// The Keychain refused the list; it holds until relaunch.
    private(set) var saveFailed = false
    @ObservationIgnored private let store: any SecretStore

    init(store: any SecretStore) {
        self.store = store
        pairings = store.read(Self.account).flatMap { try? JSONDecoder().decode([BoothPairing].self, from: $0) } ?? []
    }

    func pairing(for boothID: UUID) -> BoothPairing? { pairings.first { $0.boothID == boothID } }

    /// Adds a booth, or replaces its pairing (new secret or name) in place.
    func add(_ pairing: BoothPairing) {
        if let i = pairings.firstIndex(where: { $0.boothID == pairing.boothID }) {
            pairings[i] = pairing
        } else {
            pairings.append(pairing)
        }
        save()
    }

    func remove(_ boothID: UUID) {
        pairings.removeAll { $0.boothID == boothID }
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(pairings) else { saveFailed = true; return }
        saveFailed = !store.write(data, for: Self.account)
    }
}

/// What a booth calls this phone in its list of connected Remotes: "iPhone 3F2A" until the
/// Operator types a name. The suffix is random and kept, so two phones are told apart.
struct RemoteDeviceName {
    static let nameKey = "remoteDeviceName"
    static let suffixKey = "remoteDeviceSuffix"

    var defaults: UserDefaults
    /// "iPhone" or "iPad".
    var model: String

    var defaultName: String {
        let suffix = defaults.string(forKey: Self.suffixKey) ?? {
            let new = String(UUID().uuidString.prefix(4))
            defaults.set(new, forKey: Self.suffixKey)
            return new
        }()
        return "\(model) \(suffix)"
    }

    /// The Operator's name, or the default.
    var current: String {
        let saved = defaults.string(forKey: Self.nameKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return saved.isEmpty ? defaultName : saved
    }

    /// An empty name goes back to the default.
    func set(_ name: String) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        if trimmed.isEmpty { defaults.removeObject(forKey: Self.nameKey) } else { defaults.set(trimmed, forKey: Self.nameKey) }
    }
}
