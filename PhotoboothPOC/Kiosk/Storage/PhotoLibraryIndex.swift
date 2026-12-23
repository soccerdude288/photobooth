import CryptoKit
import Foundation

/// Remembers which Photos library items the booth created, so "Delete everywhere" can remove
/// exactly those: the Composite / GIF / Guestbook Message copies, and a Composite's Shots (the
/// camera's full-size files, and its Original Shots at the kept size).
///
/// Keys are content digests (photos and GIFs: SHA-256 of the bytes saved) or `file:<name>` for
/// videos saved from a file. A Composite is linked to its Shots' digests when it is made, and to
/// each Original Shot's digest before that is saved to Photos.
///
/// Failures never drop mappings: they stay in memory and `persistenceError` says what went wrong.
/// An index file that exists but cannot be decoded is left untouched; writes wait until
/// `retryPersistence()` succeeds after the file is repaired, so the original evidence is not overwritten.
final class PhotoLibraryIndex: @unchecked Sendable {
    static let shared = PhotoLibraryIndex(url: EventStore.defaultRootURL.appendingPathComponent("photos-index.json"))

    private struct Stored: Codable {
        var assets: [String: [String]] = [:]       // key → Photos local identifiers
        var compositeShots: [String: [String]] = [:] // Composite id → Shot digests
    }

    private let url: URL
    private let lock = NSLock()
    private var stored = Stored()
    /// True while the file exists but could not be loaded. Changes made meanwhile are kept in `pending`
    /// and replayed onto the file's contents once a retry loads it.
    private var unreadable = false
    private var pending: [(inout Stored) -> Void] = []
    private var lastError: String?
    private var failureReporter: (@Sendable (String) -> Void)?

    /// Called after releasing the index lock, including failures that a later save clears.
    func reportFailures(to reporter: @escaping @Sendable (String) -> Void) {
        lock.lock()
        failureReporter = reporter
        lock.unlock()
    }

    private func unlockAndReportFailure() {
        let error = lastError
        let reporter = failureReporter
        lock.unlock()
        if let error { reporter?(error) }
    }

    /// Human-readable description of the last failed load or save; nil when the index matches disk.
    var persistenceError: String? {
        lock.lock(); defer { lock.unlock() }
        return lastError
    }

    init(url: URL) {
        self.url = url
        adoptFile()
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func fileKey(_ url: URL) -> String { "file:\(url.lastPathComponent)" }

    func record(key: String, assetID: String) {
        update { $0.assets[key, default: []].append(assetID) }
    }

    /// Adds `shotDigests` to those linked with the Composite, keeping any already there.
    func link(compositeID: UUID, shotDigests: [String]) {
        update { stored in
            var linked = stored.compositeShots[compositeID.uuidString] ?? []
            for digest in shotDigests where !linked.contains(digest) { linked.append(digest) }
            stored.compositeShots[compositeID.uuidString] = linked
        }
    }

    func assetIDs(forKey key: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return stored.assets[key] ?? []
    }

    func shotDigests(forComposite id: UUID) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return stored.compositeShots[id.uuidString] ?? []
    }

    /// Forgets keys whose library items were deleted.
    func forget(keys: [String], compositeID: UUID? = nil) {
        lock.lock(); defer { unlockAndReportFailure() }
        if unreadable {
            // Memory may lack a key's history while the file is unreadable, so the replay removes only the
            // IDs this call saw. Mappings the file holds beyond that stay until a later delete finds them.
            let seenAssets = keys.map { ($0, stored.assets[$0] ?? []) }
            let seenShots = compositeID.map { ($0.uuidString, stored.compositeShots[$0.uuidString] != nil) }
            pending.append { stored in
                for (key, ids) in seenAssets {
                    stored.assets[key]?.removeAll { ids.contains($0) }
                    if stored.assets[key]?.isEmpty == true { stored.assets[key] = nil }
                }
                if let seenShots, seenShots.1 { stored.compositeShots[seenShots.0] = nil }
            }
        }
        for key in keys { stored.assets[key] = nil }
        if let compositeID { stored.compositeShots[compositeID.uuidString] = nil }
        if !unreadable { save() }
    }

    /// Re-reads an unreadable index file (replaying changes made meanwhile), then saves the current state.
    /// Clears `persistenceError` on success; if the file is still unreadable, the error is updated.
    func retryPersistence() {
        lock.lock(); defer { unlockAndReportFailure() }
        if unreadable && !adoptFile() { return }
        save()
    }

    /// Mutates and persists under one lock so writes reach disk in the order they were applied;
    /// a snapshot written after the lock is released could land after a newer one and drop mappings.
    private func update(_ change: @escaping (inout Stored) -> Void) {
        lock.lock(); defer { unlockAndReportFailure() }
        change(&stored)
        if unreadable {
            pending.append(change)
            return
        }
        save()
    }

    /// Loads the file into `stored`, replays pending changes, and clears the error. Returns false, with
    /// `unreadable` set, when the file exists but cannot be decoded. Caller holds the lock or is initializing.
    @discardableResult
    private func adoptFile() -> Bool {
        var loaded = Stored()
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                loaded = try JSONDecoder().decode(Stored.self, from: Data(contentsOf: url))
            } catch {
                unreadable = true
                lastError = "Photo index at \(url.path) could not be loaded (\(error.localizedDescription)). " +
                    "Booth writes are paused so the existing file is not overwritten. Repair or move the file aside, then retry."
                return false
            }
        }
        stored = loaded
        for change in pending { change(&stored) }
        pending.removeAll()
        unreadable = false
        lastError = nil
        return true
    }

    /// Writes the full snapshot. Caller holds the lock.
    private func save() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(stored).write(to: url, options: .atomic)
            lastError = nil
        } catch {
            lastError = "Photo index could not be saved to \(url.path) (\(error.localizedDescription)). " +
                "Changes are kept in memory; retry to save them."
        }
    }
}
