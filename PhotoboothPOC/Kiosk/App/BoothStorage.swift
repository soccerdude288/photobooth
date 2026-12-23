import CryptoKit
import Foundation
import Security

/// Where this launch keeps what it saves: the booth's own places, or with `-testSandbox` the test
/// sandbox (`KioskLaunch.storage`). Every store reads its root, defaults suite and Keychain service
/// from here; none keeps a path of its own. A test build has the booth's bundle id, so on the booth
/// iPad this is what keeps a test run away from its Events, Print Queue, settings, Keychain and Photos.
///
/// The booth's values below are what every release so far has used; changing one orphans the booth's data.
struct BoothStorage: @unchecked Sendable {
    /// Application Support, or `Application Support/TestSandbox`.
    let supportURL: URL
    /// Documents: the camera log and reports pulled off a device. `TestSandbox/Documents` in the sandbox.
    let documentsURL: URL
    /// tmp: Session scratch, the unlocked cache and Recovery's fallback. `TestSandbox/tmp` in the sandbox.
    let temporaryURL: URL
    /// nil is `UserDefaults.standard`.
    let defaultsSuite: String?
    /// Keychain items use the service `<prefix>.<name>`.
    let keychainPrefix: String
    /// Starts a new booth pairing's name, which is also its Bonjour name ("Test Booth 3F2A").
    let boothNamePrefix: String
    let isSandbox: Bool

    static let appID = Bundle.main.bundleIdentifier ?? "com.example.photobooth"
    static let sandboxFolderName = "TestSandbox"
    static let sandboxSuffix = "testsandbox"

    /// The booth: Application Support, Documents, tmp, `.standard` and the app's bundle id as the
    /// Keychain prefix, so an update signed with the same id finds what it saved.
    static let booth = BoothStorage(
        supportURL: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        documentsURL: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0],
        temporaryURL: FileManager.default.temporaryDirectory,
        defaultsSuite: nil, keychainPrefix: appID, boothNamePrefix: "", isSandbox: false)

    /// The test sandbox inside `booth`: `TestSandbox/` under its Application Support, the suite and
    /// Keychain prefix `<booth prefix>.testsandbox`, and pairings named "Test …".
    static func sandbox(in booth: BoothStorage = .booth) -> BoothStorage {
        let root = booth.supportURL.appendingPathComponent(sandboxFolderName, isDirectory: true)
        let prefix = "\(booth.keychainPrefix).\(sandboxSuffix)"
        return BoothStorage(supportURL: root,
                            documentsURL: root.appendingPathComponent("Documents", isDirectory: true),
                            temporaryURL: root.appendingPathComponent("tmp", isDirectory: true),
                            defaultsSuite: prefix, keychainPrefix: prefix, boothNamePrefix: "Test ", isSandbox: true)
    }

    // MARK: - What the stores read

    /// `EventStore`'s root: the Events, Layouts, Print Queue, deletion journal, Recovery, save errors and Photos index.
    var kioskRootURL: URL { supportURL.appendingPathComponent("Kiosk", isDirectory: true) }
    /// Where Recovery rescues media when the Event's own folder can't be written.
    var recoveryTemporaryURL: URL { temporaryURL.appendingPathComponent("Kiosk-Recovery", isDirectory: true) }
    /// The Remote's full-size downloads while in use (`RemoteDownload`); emptied at launch.
    var remoteDownloadsURL: URL { temporaryURL.appendingPathComponent("RemoteDownloads", isDirectory: true) }
    /// The kiosk's log (`LogDump`). On hardware the POC `CameraController` also appends to the booth's copy.
    var cameraLogURL: URL { documentsURL.appendingPathComponent("camera-log.txt") }

    var defaults: UserDefaults { defaultsSuite.flatMap { UserDefaults(suiteName: $0) } ?? .standard }

    /// A named suite (previews, the Remote's demo booth): `name` for the booth, inside the sandbox's suite otherwise.
    func suiteName(_ name: String) -> String { defaultsSuite.map { "\($0).\(name)" } ?? name }
    func defaults(named name: String) -> UserDefaults { UserDefaults(suiteName: suiteName(name)) ?? defaults }
    /// The names passed to `defaults(named:)` and `suiteName(_:)`; `BoothFootprint` watches their booth suites.
    static let namedSuites = ["KioskPreview", "RemoteDemoBooth", "\(appID).preview.assistant"]

    func keychainService(_ name: String) -> String { "\(keychainPrefix).\(name)" }
    /// The Keychain services the app uses: the Remote's pairings, the AI assistant's key and the share site's upload token.
    var keychainServices: [String] { [keychainService("remote"), keychainService("assistant"), keychainService("share")] }

    // MARK: - Wiping the sandbox

    /// Empties the sandbox: its folder, its defaults suites and its Keychain items. Touches nothing
    /// else: the folder must be `TestSandbox` inside Application Support, and suites and Keychain
    /// services must start with the sandbox's own prefix and a dot.
    func wipe(preferencesURL: URL = BoothStorage.preferencesURL) {
        guard isSandbox, supportURL.lastPathComponent == Self.sandboxFolderName,
              let suite = defaultsSuite, suite == keychainPrefix, suite.hasSuffix(".\(Self.sandboxSuffix)") else {
            assertionFailure("Refusing to wipe \(supportURL.path): not a test sandbox")
            return
        }
        let fm = FileManager.default
        try? fm.removeItem(at: supportURL)
        for url in [supportURL, documentsURL, temporaryURL] {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        }

        let plists = (try? fm.contentsOfDirectory(atPath: preferencesURL.path)) ?? []
        let names = Set([suite] + plists.compactMap { file -> String? in
            guard file.hasSuffix(".plist") else { return nil }
            let name = String(file.dropLast(".plist".count))
            return name.hasPrefix("\(suite).") ? name : nil
        })
        for name in names { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }

        for service in Keychain.services(withPrefix: "\(keychainPrefix).") + [keychainPrefix] {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
        }
    }

    static var preferencesURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Preferences", isDirectory: true)
    }

    enum Keychain {
        /// Every generic-password service in this app's Keychain that starts with `prefix`.
        static func services(withPrefix prefix: String) -> [String] {
            items().compactMap { $0[kSecAttrService as String] as? String }.filter { $0.hasPrefix(prefix) }
        }

        /// The app's generic-password items, with their data when `data`.
        static func items(service: String? = nil, data: Bool = false) -> [[String: Any]] {
            var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                        kSecMatchLimit as String: kSecMatchLimitAll,
                                        kSecReturnAttributes as String: true]
            if let service { query[kSecAttrService as String] = service }
            if data { query[kSecReturnData as String] = true }
            var result: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return [] }
            return result as? [[String: Any]] ?? []
        }
    }
}

/// What the booth keeps outside the test sandbox, as lines per area: its Application Support (less
/// `TestSandbox/`), Documents, the tmp folders its stores own, its UserDefaults domain and named suites, and its
/// Keychain items. Two footprints differ when a sandboxed run wrote to the booth. The unit tests
/// compare one before and after the suite; `-sandboxFootprint` shows the launch's in the UI
/// (`SandboxFootprintTag`) so a UI test can compare launches.
struct BoothFootprint: Equatable, Sendable {
    /// Area → sorted lines ("path|size|modified", "key=digest", "service|account|digest").
    var areas: [String: [String]]

    /// Not the app's: written by iOS frameworks into the app's own domain.
    static let systemDefaultsPrefixes = ["Apple", "NS", "com.apple.", "AK", "UI", "PK", "WebKit", "MSV", "INNext", "CK"]

    static func take(of storage: BoothStorage, defaultsDomain: String? = Bundle.main.bundleIdentifier) -> BoothFootprint {
        var areas: [String: [String]] = [:]
        areas["support"] = files(in: storage.supportURL, skipping: [BoothStorage.sandboxFolderName])
        areas["documents"] = files(in: storage.documentsURL, skipping: [BoothStorage.sandboxFolderName])
        // Only the tmp folders the booth's stores own: the rest of tmp is the system's scratch.
        let owned = [storage.recoveryTemporaryURL, storage.remoteDownloadsURL,
                     storage.temporaryURL.appendingPathComponent("SessionScratch/Kiosk", isDirectory: true),
                     storage.temporaryURL.appendingPathComponent("Unlocked/Kiosk", isDirectory: true)]
        areas["tmp"] = owned.flatMap { root in files(in: root, skipping: []).map { "\(root.lastPathComponent)/\($0)" } }

        // The app's own domain, then the named suites (previews, the demo booth) as "<name>:key=digest".
        let domains = [("", storage.defaultsSuite ?? defaultsDomain ?? "")]
            + BoothStorage.namedSuites.map { ("\($0):", storage.suiteName($0)) }
        areas["defaults"] = domains.flatMap { label, domainName -> [String] in
            let domain = UserDefaults.standard.persistentDomain(forName: domainName) ?? [:]
            return domain.compactMap { key, value -> String? in
                guard !systemDefaultsPrefixes.contains(where: key.hasPrefix) else { return nil }
                let data = (try? PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)) ?? Data("\(value)".utf8)
                return "\(label)\(key)=\(digest(data))"
            }
        }.sorted()

        areas["keychain"] = storage.keychainServices.flatMap { service in
            BoothStorage.Keychain.items(service: service, data: true).map { item in
                let account = item[kSecAttrAccount as String] as? String ?? "?"
                return "\(service)|\(account)|\(digest(item[kSecValueData as String] as? Data ?? Data()))"
            }
        }.sorted()
        return BoothFootprint(areas: areas)
    }

    /// Lines added or removed since `earlier`, prefixed "+ area: " or "- area: ".
    func changes(since earlier: BoothFootprint) -> [String] {
        Set(areas.keys).union(earlier.areas.keys).sorted().flatMap { area -> [String] in
            let now = Set(areas[area] ?? []), before = Set(earlier.areas[area] ?? [])
            return now.subtracting(before).sorted().map { "+ \(area): \($0)" }
                + before.subtracting(now).sorted().map { "- \(area): \($0)" }
        }
    }

    /// One short digest per area ("defaults=1a2b3c4d keychain=…"), for the UI.
    var summary: String {
        areas.keys.sorted().map { "\($0)=\(Self.digest(Data(areas[$0]!.joined(separator: "\n").utf8)).prefix(8))" }
            .joined(separator: " ")
    }

    private static func files(in root: URL, skipping topLevel: Set<String>) -> [String] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
        var lines: [String] = []
        for case let url as URL in walker {
            let relative = StoragePath.relative(url, to: root, resolvingSymlinks: true) ?? url.lastPathComponent
            if let first = relative.split(separator: "/").first, topLevel.contains(String(first)) {
                walker.skipDescendants()
                continue
            }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                lines.append("\(relative)/")
            } else {
                let modified = values?.contentModificationDate.map { String(format: "%.3f", $0.timeIntervalSince1970) } ?? "?"
                lines.append("\(relative)|\(values?.fileSize ?? -1)|\(modified)")
            }
        }
        return lines.sorted()
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The kiosk's log in a test sandbox (`BoothStorage.cameraLogURL`), so a test run never appends to
/// the booth's camera log. `LogDump` sends this file in its place.
@MainActor
enum SandboxLog {
    private static let file: FileHandle? = {
        let url = KioskLaunch.storage.cameraLogURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        handle?.write(Data("=== Sandboxed launch \(Date()) ===\n".utf8))
        return handle
    }()

    static func append(_ text: String) {
        print("[PhotoboothPOC sandbox] \(text)")
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current,
                                                formatOptions: [.withTime, .withColonSeparatorInTime, .withFractionalSeconds])
        file?.write(Data("\(stamp) \(text)\n".utf8))
    }
}
