import CryptoKit
import Foundation

/// The sealed header of every Protected Event item (`<id>.sealed` in the Event's media folders, or
/// `<id>.<folder>.sealed` in Recovery): the item's model, plus rescue context for a Recovery copy.
/// A rescue copy is reimported by copying the file as it is, so both places share this format.
struct SealedItemHeader: Codable {
    struct Rescue: Codable {
        var eventID: UUID
        var eventName: String
        var reason: String
        var rescuedAt: Date
    }

    var version = 1
    var payload: MediaRecovery.Payload
    var rescue: Rescue?
}

/// Plaintext Composites sealed on this run, kept in memory so their Prints come out while the
/// Event is locked. Keyed by the sealed file's path; holds the latest `limit` items.
final class SealedMediaCache: @unchecked Sendable {
    static let shared = SealedMediaCache()

    private let lock = NSLock()
    private var items: [(path: String, data: Data)] = []
    private var vault: UnlockedVault?
    let limit: Int

    /// Posted when an Event is unlocked, so Prints waiting for it can go.
    static let didUnlock = Notification.Name("SealedMediaCache.didUnlock")

    /// The current Protected Event's key while unlocked (`EventStore.unlock` / `lock`).
    var unlockedVault: UnlockedVault? {
        get { lock.lock(); defer { lock.unlock() }; return vault }
        set {
            lock.lock()
            vault = newValue
            lock.unlock()
            if newValue != nil { NotificationCenter.default.post(name: Self.didUnlock, object: self) }
        }
    }

    /// True when `url` can be read now: it's held in memory or the Event is unlocked.
    func canRead(_ url: URL) -> Bool { data(for: url) != nil || unlockedVault != nil }

    /// A sealed Composite's plaintext: from memory, else decrypted with the unlocked key.
    func plaintext(for url: URL) throws -> Data {
        if let data = data(for: url) { return data }
        guard let vault = unlockedVault else { throw ProtectedEventError.locked }
        let body = try vault.open(url).body
        insert(body, for: url)
        return body
    }

    init(limit: Int = 30) { self.limit = limit }

    func insert(_ data: Data, for sealedURL: URL) {
        let path = StoragePath.key(sealedURL)
        lock.lock(); defer { lock.unlock() }
        items.removeAll { $0.path == path }
        items.append((path, data))
        if items.count > limit { items.removeFirst(items.count - limit) }
    }

    func data(for sealedURL: URL) -> Data? {
        let path = StoragePath.key(sealedURL)
        lock.lock(); defer { lock.unlock() }
        return items.last { $0.path == path }?.data
    }

    func remove(_ sealedURL: URL) {
        let path = StoragePath.key(sealedURL)
        lock.lock(); defer { lock.unlock() }
        items.removeAll { $0.path == path }
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        items.removeAll()
    }
}

enum ProtectedEventError: LocalizedError {
    case vaultMissing
    case locked

    var errorDescription: String? {
        switch self {
        case .vaultMissing: return "This Protected Event's vault.json is missing, so nothing can be saved without exposing it."
        case .locked: return "Unlock the Event to open this."
        }
    }
}

extension MediaRecovery.Payload {
    /// The item's file extension in plaintext (`jpg`, `gif`, `mov` or `mp4`).
    var plainExtension: String {
        let ext = fileURL.pathExtension.lowercased()
        if !ext.isEmpty, ext != SealedFile.fileExtension { return ext }
        switch self {
        case .composite, .original: return "jpg"
        case .gif: return "gif"
        case .message: return "mov"
        }
    }
}

/// What `EventStore.sealItem` seals: bytes in memory, or a file (a Guestbook Message), which is
/// moved into the Session scratch afterwards.
enum SealedBody {
    case data(Data)
    case file(URL)
}

extension EventStore {
    func clearSessionScratch() {
        try? FileManager.default.removeItem(at: sessionScratchURL)
    }

    /// The public key `event`'s guest content is sealed with; nil for an ordinary Event.
    func sealingKey(for event: Event) throws -> Curve25519.KeyAgreement.PublicKey? {
        guard event.isProtected else { return nil }
        let vault = event.id == self.event.id ? self.vault : try EventVault.load(fromEventDirectory: directory(forEvent: event.id))
        guard let vault else { throw ProtectedEventError.vaultMissing }
        return try vault.sealingKey
    }

    /// `composite` as the Print Queue keeps it: on a Protected Event its sealed file, not the
    /// Session scratch copy that disappears when the Session ends.
    func printable(_ composite: Composite, event: Event) -> Composite {
        guard event.isProtected, composite.fileURL.pathExtension != SealedFile.fileExtension else { return composite }
        var stored = composite
        stored.fileURL = directory(forEvent: event.id)
            .appendingPathComponent(composite.isTest ? "TestSessions" : "Composites", isDirectory: true)
            .appendingPathComponent("\(composite.id.uuidString).\(SealedFile.fileExtension)")
        return stored
    }

    /// A Gallery Composite as the Print Queue keeps it. On a Protected Event that is its sealed file
    /// (the unlocked copy goes when the Event locks), with the plaintext kept in memory so the
    /// reprint still comes out after locking.
    func reprintable(_ composite: Composite) -> Composite {
        guard event.isProtected, let sealed = sealedFileURL(id: composite.id) else { return composite }
        if let data = try? Data(contentsOf: composite.fileURL) { SealedMediaCache.shared.insert(data, for: sealed) }
        var stored = composite
        stored.fileURL = sealed
        return stored
    }

    /// Seals one item of the current Protected Event as `<dir>/<id>.sealed` and returns it pointing
    /// at a plaintext copy in the Session scratch. Composites also stay in memory for printing.
    func sealItem(_ payload: MediaRecovery.Payload, body: SealedBody, in dir: URL) throws -> MediaRecovery.Payload {
        guard let vault else { throw ProtectedEventError.vaultMissing }
        let fm = FileManager.default
        let sealedURL = dir.appendingPathComponent("\(payload.id.uuidString).\(SealedFile.fileExtension)")
        let header = try JSONEncoder().encode(SealedItemHeader(payload: payload))
        switch body {
        case .data(let data): try SealedFile.seal(header: header, body: data, to: sealedURL, publicKey: vault.sealingKey)
        case .file(let url): try SealedFile.seal(header: header, bodyFileAt: url, to: sealedURL, publicKey: vault.sealingKey)
        }
        if case .composite = payload, case .data(let data) = body { SealedMediaCache.shared.insert(data, for: sealedURL) }

        // The guest's own copy for Review, Share and Playback. Failing to make it costs only those.
        let scratch = sessionScratchURL.appendingPathComponent("\(payload.id.uuidString).\(payload.plainExtension)")
        try? fm.createDirectory(at: sessionScratchURL, withIntermediateDirectories: true)
        switch body {
        case .data(let data):
            try? data.write(to: scratch, options: [.atomic, .completeFileProtection])
        case .file(let url):
            if (try? fm.moveItem(at: url, to: scratch)) == nil { try? fm.removeItem(at: url) }
        }
        contentRevision += 1
        return payload.rebased(to: scratch)
    }

    /// Removes a Protected Event item (sealed file, its unlocked and in-memory copies) by id.
    func deleteSealedItem(id: UUID, reportsFailure: Bool = true) throws {
        let fm = FileManager.default
        let name = "\(id.uuidString).\(SealedFile.fileExtension)"
        for folder in MediaRecovery.sealedFolders {
            let url = eventDirectory.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path) else { continue }
            do { try fm.removeItem(at: url) } catch {
                if reportsFailure { reportSaveFailure(error, operation: "the media deletion", event: event) }
                throw error
            }
            SealedMediaCache.shared.remove(url)
        }
        removeUnlockedCopy(id: id)
        contentRevision += 1
    }
}

extension EventStore {
    /// Zips the unlocked Protected Event's Composites, GIFs, Guestbook Messages and Original Shots
    /// (no Test Sessions or Retaken Composites) as plain files inside an AES-256 zip opened by `password`, with the card
    /// manifest (`OriginalsExport`). The zip is written into the unlocked cache, so locking removes
    /// it too. Refuses before decrypting or writing anything when there isn't room.
    func exportProtectedArchive(password: String) async throws -> URL {
        guard event.isProtected, vaultState == .unlocked else { throw ProtectedEventError.locked }
        try checkExportSpace(forEventDirectory: eventDirectory)
        let safeName = event.name.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
        let exportFolder = unlockedRootURL.appendingPathComponent("Export", isDirectory: true)
        let stamp = UUID().uuidString.prefix(6)
        let output = exportFolder.appendingPathComponent("\(safeName)-\(stamp).zip")
        // No Original Shots here (they follow, by Session) and no Retaken Composites (the host never gets them).
        let media = unlockedItems(includingTests: false)
            .filter { switch $0 { case .original: false; case .composite(let c): !c.retaken; default: true } }
            .sorted { $0.capturedAt < $1.capturedAt }
        var entries = media.map { (url: $0.fileURL, name: "\(safeName)/\($0.folder)/\($0.fileURL.lastPathComponent)", date: $0.capturedAt) }
        // One Composite's Original Shots decrypted at a time, into the unlocked cache.
        let originals = OriginalsExport(composites().map { composite in
            (composite: composite, compositePath: "Composites/\(composite.fileURL.lastPathComponent)", originals: self.originals(for: composite))
        })
        entries += originals.entries.map { (url: $0.source, name: "\(safeName)/\($0.path)", date: $0.date) }
        let manifestFolder = exportFolder.appendingPathComponent("manifest-\(stamp)", isDirectory: true)
        try FileManager.default.createDirectory(at: manifestFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: manifestFolder) }
        try originals.writeManifest(into: manifestFolder)
        for file in [OriginalsExport.manifestFileName, OriginalsExport.readmeFileName] {
            entries.append((url: manifestFolder.appendingPathComponent(file), name: "\(safeName)/\(file)", date: Date()))
        }
        let zipEntries = entries
        try await Task.detached {
            let zip = try AESZipWriter(url: output, password: password)
            for entry in zipEntries { try zip.addFile(at: entry.url, as: entry.name, modified: entry.date) }
            try zip.finish()
        }.value
        return output
    }
}
