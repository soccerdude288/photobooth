import CryptoKit
import Foundation

/// Rescue files remain independent of the Event gallery and Print Queue. Import copies them;
/// it never removes a source, prints, backs up to Photos, or recreates a deleted Event.
@MainActor
struct MediaRecovery {
    let rootURL: URL
    let temporaryRootURL: URL
    private let files = FileManager.default

    init(rootURL: URL, temporaryRootURL: URL) {
        self.rootURL = Self.canonicalRoot(rootURL)
        self.temporaryRootURL = Self.canonicalRoot(temporaryRootURL)
    }

    /// Foundation does not consistently resolve ancestors when the final folder is absent.
    ///
    /// When resolving only adds or drops the system's `/private` (on a device `/var` is a symlink to
    /// `/private/var`, and `NSTemporaryDirectory()` says `/private/var/…`), the caller's spelling is kept, so
    /// the URLs recovery hands out (rescued files, reimport destinations) match the Event Store's and the
    /// Print Queue's for the same file.
    private static func canonicalRoot(_ original: URL) -> URL {
        if StoragePath.components(original, resolvingSymlinks: true) == StoragePath.components(original) {
            return original
        }
        var ancestor = original.standardizedFileURL
        var suffix: [String] = []
        while !FileManager.default.fileExists(atPath: ancestor.path) {
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { break }
            suffix.insert(ancestor.lastPathComponent, at: 0)
            ancestor = parent
        }
        return suffix.reduce(ancestor.resolvingSymlinksInPath().standardizedFileURL) { $0.appendingPathComponent($1) }
    }

    /// `directory`'s entries, spelled under `directory` as given. `contentsOfDirectory(at:)` can answer with
    /// the resolved `/private/var/…` for a `/var/…` folder, and a record's URL must equal the one recovery
    /// wrote the file at.
    private func entries(of directory: URL) throws -> [URL] {
        try files.contentsOfDirectory(atPath: directory.path).map { directory.appendingPathComponent($0) }
    }

    enum Payload: Codable, Hashable {
        case composite(Composite)
        case gif(Gif)
        case message(GuestbookMessage)
        case original(OriginalShot)

        var id: UUID {
            switch self {
            case .composite(let value): value.id
            case .gif(let value): value.id
            case .message(let value): value.id
            case .original(let value): value.id
            }
        }
        var fileURL: URL {
            switch self {
            case .composite(let value): value.fileURL
            case .gif(let value): value.fileURL
            case .message(let value): value.fileURL
            case .original(let value): value.fileURL
            }
        }
        var isTest: Bool {
            switch self {
            case .composite(let value): value.isTest
            case .gif(let value): value.isTest
            case .message(let value): value.isTest
            case .original: false
            }
        }
        var capturedAt: Date {
            switch self {
            case .composite(let value): value.createdAt
            case .gif(let value): value.createdAt
            case .message(let value): value.recordedAt
            case .original(let value): value.takenAt
            }
        }
        var kind: String {
            switch self {
            case .composite: "Composite"
            case .gif: "GIF"
            case .message: "Guestbook Message"
            case .original: "Original Shot"
            }
        }
        /// The item's folder under its Event's folder. Original Shots sit one level down, per Composite.
        var folder: String {
            if isTest { return "TestSessions" }
            return switch self {
            case .composite: "Composites"
            case .gif: "Gifs"
            case .message: "Guestbook"
            case .original(let value): OriginalShot.folder(for: value.compositeID)
            }
        }
        func rebased(to url: URL) -> Payload {
            switch self {
            case .composite(var value): value.fileURL = url; return .composite(value)
            case .gif(var value): value.fileURL = url; return .gif(value)
            case .message(var value): value.fileURL = url; return .message(value)
            case .original(var value): value.fileURL = url; return .original(value)
            }
        }
        func encodedModel() throws -> Data {
            switch self {
            case .composite(let value): try JSONEncoder().encode(value)
            case .gif(let value): try JSONEncoder().encode(value)
            case .message(let value): try JSONEncoder().encode(value)
            case .original(let value): try JSONEncoder().encode(value)
            }
        }
        /// `data` decoded as the same kind of model as this one.
        func decodingSameKind(_ data: Data) -> Payload? {
            let decoder = JSONDecoder()
            return switch self {
            case .composite: (try? decoder.decode(Composite.self, from: data)).map(Payload.composite)
            case .gif: (try? decoder.decode(Gif.self, from: data)).map(Payload.gif)
            case .message: (try? decoder.decode(GuestbookMessage.self, from: data)).map(Payload.message)
            case .original: (try? decoder.decode(OriginalShot.self, from: data)).map(Payload.original)
            }
        }
    }

    struct Envelope: Codable {
        var version = 1
        let eventID: UUID
        let eventName: String
        let reason: String
        let rescuedAt: Date
        var payload: Payload
    }

    struct Record: Identifiable {
        var id: String { metadataURL.path }
        let metadataURL: URL
        let eventID: UUID
        let eventName: String?
        let payload: Payload?
        let fileURL: URL?
        let reason: String
        let issue: String?
        let isTemporary: Bool
        let isImported: Bool
        /// A Protected Event's sealed rescue copy (`<id>.<folder>.sealed`): its media folder. Its
        /// model is sealed, so `payload` is nil; it is reimported by copying the sealed file as it is.
        var sealedFolder: String? = nil
        var capturedAt: Date? { payload?.capturedAt }
        var canImport: Bool { (payload != nil || sealedFolder != nil) && issue == nil }
    }

    /// Folders whose sealed items an unlock decrypts. Original Shots are left out (they are decrypted
    /// when asked for, `EventStore.originals(for:)`); Recovery accepts them too (`isSealedRescueFolder`).
    static let sealedFolders = ["Composites", "Gifs", "Guestbook", "TestSessions"]

    /// A sealed rescue copy's folder as it appears in its file name, `<id>.<tag>.sealed`.
    static func rescueTag(forFolder folder: String) -> String { folder.replacingOccurrences(of: "/", with: "_") }

    /// The folder a sealed rescue copy's tag names, if it is one Recovery can put it back into.
    static func sealedRescueFolder(forTag tag: String) -> String? {
        if sealedFolders.contains(tag) { return tag }
        let parts = tag.split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "Originals", let composite = UUID(uuidString: String(parts[1])) else { return nil }
        return OriginalShot.folder(for: composite)
    }

    enum RecoveryError: LocalizedError, Equatable {
        case invalidRecord, missingEvent, conflictingDestination
        var errorDescription: String? {
            switch self {
            case .invalidRecord: "Recovery metadata or media is missing, invalid, or outside its rescue folder. Export the available file for manual recovery."
            case .missingEvent: "The original Event is missing or was deleted. Export the rescued file instead."
            case .conflictingDestination: "An existing item with this ID has different content or metadata. It was kept unchanged."
            }
        }
    }

    /// The source recording is only removed by the caller after this returns successfully.
    /// A Protected Event passes its `sealingKey`, and the rescue copy is sealed (`<id>.<folder>.sealed`).
    func rescue(_ original: Payload, event: Event, reason: String, data: Data? = nil,
                sealingKey: Curve25519.KeyAgreement.PublicKey? = nil) throws -> Payload {
        do { return try write(original, event: event, reason: reason, data: data, root: persistentRoot, sealingKey: sealingKey) }
        catch { return try write(original, event: event, reason: reason, data: data, root: temporaryRootURL, sealingKey: sealingKey) }
    }

    private var persistentRoot: URL { rootURL.appendingPathComponent("Recovery", isDirectory: true) }

    private func write(_ original: Payload, event: Event, reason: String, data: Data?, root: URL,
                       sealingKey: Curve25519.KeyAgreement.PublicKey?) throws -> Payload {
        let directory = root.appendingPathComponent(event.id.uuidString, isDirectory: true)
        guard (root != persistentRoot || safe(root, under: rootURL)), safe(directory, under: root) else {
            throw RecoveryError.invalidRecord
        }
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        guard safe(directory, under: root) else { throw RecoveryError.invalidRecord }
        if let sealingKey {
            let url = directory.appendingPathComponent("\(original.id).\(Self.rescueTag(forFolder: original.folder)).\(SealedFile.fileExtension)")
            guard !files.fileExists(atPath: url.path) else { throw RecoveryError.conflictingDestination }
            let logical = original.rebased(to: URL(fileURLWithPath: "\(original.id).\(original.plainExtension)"))
            let header = try JSONEncoder().encode(SealedItemHeader(
                payload: logical,
                rescue: .init(eventID: event.id, eventName: event.name, reason: reason, rescuedAt: Date())))
            if let data { try SealedFile.seal(header: header, body: data, to: url, publicKey: sealingKey) }
            else { try SealedFile.seal(header: header, bodyFileAt: original.fileURL, to: url, publicKey: sealingKey) }
            return original.rebased(to: url)
        }
        let url = directory.appendingPathComponent("\(original.id).\(original.fileURL.pathExtension)")
        let metadataURL = directory.appendingPathComponent("\(original.id).json")
        guard !files.fileExists(atPath: url.path), !files.fileExists(atPath: metadataURL.path) else {
            throw RecoveryError.conflictingDestination
        }
        let payload = original.rebased(to: url)
        do {
            if let data { try data.write(to: url, options: .atomic) }
            else { try files.copyItem(at: original.fileURL, to: url) }
            let record = Envelope(eventID: event.id, eventName: event.name, reason: reason,
                                  rescuedAt: Date(), payload: payload)
            try JSONEncoder().encode(record).write(to: metadataURL, options: .atomic)
        } catch {
            // Never remove the original recording if rescue metadata could not be saved.
            try? files.removeItem(at: url)
            throw error
        }
        return payload
    }

    struct Inventory {
        let records: [Record]
        /// Enumeration failures mean an incomplete inventory, never an empty success.
        let issues: [String]
    }

    func records(events: [Event]) -> [Record] { inventory(events: events).records }

    func inventory(events: [Event]) -> Inventory {
        var records: [Record] = []
        var issues: [String] = []
        for root in [persistentRoot, temporaryRootURL] {
            guard root != persistentRoot || safe(root, under: rootURL) else {
                issues.append("Couldn't inspect Recovery at \(root.path): the folder redirects outside the storage root.")
                continue
            }
            let directories: [URL]
            do { directories = try entries(of: root) }
            catch {
                // A root that has never held a rescued capture is normally absent.
                let code = (error as NSError).code
                if (error as NSError).domain != NSCocoaErrorDomain
                    || ![CocoaError.fileReadNoSuchFile.rawValue, CocoaError.fileNoSuchFile.rawValue].contains(code) {
                    issues.append("Couldn't inspect Recovery at \(root.path): \(error.localizedDescription)")
                }
                continue
            }
            for directory in directories {
                guard let eventID = UUID(uuidString: directory.lastPathComponent) else { continue }
                guard safe(directory, under: root) else {
                    issues.append("Couldn't inspect Recovery for Event \(eventID) at \(directory.path): the folder redirects outside its rescue root.")
                    continue
                }
                let event = events.first { $0.id == eventID }
                let contents: [URL]
                do { contents = try entries(of: directory) }
                catch {
                    issues.append("Couldn't inspect Recovery for Event \(eventID) at \(directory.path): \(error.localizedDescription)")
                    continue
                }
                for url in contents where url.pathExtension == SealedFile.fileExtension {
                    let parts = url.deletingPathExtension().lastPathComponent.split(separator: ".")
                    guard parts.count == 2, let id = UUID(uuidString: String(parts[0])),
                          let folder = Self.sealedRescueFolder(forTag: String(parts[1])),
                          safe(url, under: directory), regular(url) else { continue }
                    records.append(Record(metadataURL: url, eventID: eventID, eventName: event?.name, payload: nil, fileURL: nil,
                                          reason: "Sealed rescue copy from a Protected Event",
                                          issue: event == nil ? RecoveryError.missingEvent.localizedDescription : nil,
                                          isTemporary: root == temporaryRootURL,
                                          isImported: sameBytes(url, sealedDestination(id: id, folder: folder, eventID: eventID)),
                                          sealedFolder: folder))
                }
                let metadata = contents.filter { $0.pathExtension == "json" }
                var represented = Set<String>()
                for url in metadata {
                    let record = inspect(url, directory: directory, eventID: eventID, event: event,
                                         temporary: root == temporaryRootURL)
                    if let fileURL = record.fileURL { represented.insert(fileURL.lastPathComponent) }
                    records.append(record)
                }
                for url in contents where ["jpg", "gif", "mov", "mp4"].contains(url.pathExtension.lowercased()) && !represented.contains(url.lastPathComponent) {
                    guard safe(url, under: directory) else { continue }
                    records.append(Record(metadataURL: url, eventID: eventID, eventName: event?.name, payload: nil,
                                          fileURL: regular(url) ? url : nil, reason: "Unlisted rescue file",
                                          issue: "Recovery metadata is missing; export this file for manual recovery.",
                                          isTemporary: root == temporaryRootURL, isImported: false))
                }
            }
        }
        return Inventory(records: records.sorted { ($0.capturedAt ?? .distantPast) > ($1.capturedAt ?? .distantPast) },
                         issues: issues)
    }

    private func inspect(_ metadataURL: URL, directory: URL, eventID: UUID, event: Event?, temporary: Bool) -> Record {
        var payload: Payload?
        var name = event?.name
        var reason = "Rescued capture (legacy metadata)"
        var invalid = false
        if safe(metadataURL, under: directory), regular(metadataURL), let data = try? Data(contentsOf: metadataURL) {
            if let envelope = try? JSONDecoder().decode(Envelope.self, from: data) {
                payload = envelope.payload
                name = envelope.eventName
                reason = envelope.reason
                invalid = envelope.version != 1 || envelope.eventID != eventID
            } else {
                // The original rescue format wrote model JSON directly. Extension determines
                // the model: Composite's backward-compatible decoder also accepts some GIF JSON.
                for ext in ["jpg", "gif", "mov", "mp4"] {
                    let candidate = directory.appendingPathComponent(metadataURL.deletingPathExtension().lastPathComponent + "." + ext)
                    guard files.fileExists(atPath: candidate.path) else { continue }
                    payload = decodeModel(data, extension: ext)
                    if payload != nil { break }
                }
                // Missing media still needs a row with its original context.
                if payload == nil, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let text = object["fileURL"] as? String, let url = URL(string: text) {
                    payload = decodeModel(data, extension: url.pathExtension.lowercased())
                }
            }
        }
        var url: URL?
        var issue: String?
        if let value = payload {
            let ext = value.fileURL.pathExtension.lowercased()
            let expected = "\(value.id).\(ext)"
            let candidate = directory.appendingPathComponent(expected)
            let validExtension: Bool
            switch value {
            case .composite: validExtension = ext == "jpg"
            case .gif: validExtension = ext == "gif"
            case .message: validExtension = ["mov", "mp4"].contains(ext)
            case .original: validExtension = ext == "jpg"
            }
            invalid = invalid || metadataURL.deletingPathExtension().lastPathComponent != value.id.uuidString
                || value.fileURL.lastPathComponent != expected || !validExtension || !safe(candidate, under: directory)
            if !invalid {
                payload = value.rebased(to: candidate)
                if regular(candidate) { url = candidate }
                else { issue = "The rescued media file is missing or unreadable." }
            }
        } else { invalid = true }
        if invalid {
            payload = nil
            issue = "Recovery metadata is corrupt or does not match its Event and file."
            // A corrupt JSON may still have a same-ID rescue file that can be exported safely.
            if UUID(uuidString: metadataURL.deletingPathExtension().lastPathComponent) != nil {
                for ext in ["jpg", "gif", "mov", "mp4"] {
                    let candidate = metadataURL.deletingPathExtension().appendingPathExtension(ext)
                    if safe(candidate, under: directory), regular(candidate) { url = candidate; break }
                }
            }
        }
        if issue == nil, event == nil { issue = RecoveryError.missingEvent.localizedDescription }
        let imported = payload.map { destinationMatches($0, eventID: eventID) } ?? false
        return Record(metadataURL: metadataURL, eventID: eventID, eventName: name, payload: payload, fileURL: url,
                      reason: reason, issue: issue, isTemporary: temporary, isImported: imported)
    }

    private func decodeModel(_ data: Data, extension ext: String) -> Payload? {
        let decoder = JSONDecoder()
        switch ext {
        case "jpg": return (try? decoder.decode(Composite.self, from: data)).map(Payload.composite)
        case "gif": return (try? decoder.decode(Gif.self, from: data)).map(Payload.gif)
        case "mov", "mp4": return (try? decoder.decode(GuestbookMessage.self, from: data)).map(Payload.message)
        default: return nil
        }
    }

    /// Resolve the row again from trusted roots; never trust a stale or caller-created Record.
    /// Repeated imports after a restart compare metadata and bytes, rather than using a receipt
    /// whose write could have failed after the Event import already succeeded.
    func reimport(_ requested: Record, events: [Event]) throws -> Payload {
        guard let event = events.first(where: { $0.id == requested.eventID }) else { throw RecoveryError.missingEvent }
        let eventDirectory = EventStore.eventDirectory(root: rootURL, id: event.id)
        guard safe(eventDirectory, under: rootURL),
              let eventData = try? Data(contentsOf: eventDirectory.appendingPathComponent("event.json")),
              let saved = try? JSONDecoder().decode(Event.self, from: eventData), saved.id == event.id else {
            throw RecoveryError.missingEvent
        }
        guard let record = records(events: events).first(where: { $0.id == requested.id }),
              record.canImport, let payload = record.payload, let source = record.fileURL else { throw RecoveryError.invalidRecord }
        let directory = eventDirectory.appendingPathComponent(payload.folder, isDirectory: true)
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        let metadataURL = directory.appendingPathComponent("\(payload.id).json")
        guard safe(directory, under: eventDirectory), safe(destination, under: directory), safe(metadataURL, under: directory) else {
            throw RecoveryError.invalidRecord
        }
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let imported = payload.rebased(to: destination)
        if files.fileExists(atPath: metadataURL.path) {
            guard destinationMatches(payload, eventID: event.id) else { throw RecoveryError.conflictingDestination }
            return imported
        }
        let alreadyCopied = files.fileExists(atPath: destination.path)
        if alreadyCopied {
            guard sameBytes(source, destination) else { throw RecoveryError.conflictingDestination }
        } else { try files.copyItem(at: source, to: destination) }
        do { try imported.encodedModel().write(to: metadataURL, options: .atomic) }
        catch {
            if !alreadyCopied { try? files.removeItem(at: destination) }
            throw error
        }
        return imported
    }

    private func sealedDestination(id: UUID, folder: String, eventID: UUID) -> URL {
        EventStore.eventDirectory(root: rootURL, id: eventID).appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent("\(id.uuidString).\(SealedFile.fileExtension)")
    }

    /// Copies a sealed rescue copy into its Protected Event as it is (no key needed). Re-running
    /// after a successful copy is a no-op; a different file already there is kept and reported.
    func reimportSealed(_ requested: Record, events: [Event]) throws {
        guard events.contains(where: { $0.id == requested.eventID }) else { throw RecoveryError.missingEvent }
        guard let record = records(events: events).first(where: { $0.id == requested.id }), record.canImport,
              let folder = record.sealedFolder,
              let id = UUID(uuidString: String(record.metadataURL.deletingPathExtension().lastPathComponent.split(separator: ".")[0]))
        else { throw RecoveryError.invalidRecord }
        let eventDirectory = EventStore.eventDirectory(root: rootURL, id: record.eventID)
        let destination = sealedDestination(id: id, folder: folder, eventID: record.eventID)
        guard safe(eventDirectory, under: rootURL), safe(destination, under: eventDirectory) else { throw RecoveryError.invalidRecord }
        if files.fileExists(atPath: destination.path) {
            guard sameBytes(record.metadataURL, destination) else { throw RecoveryError.conflictingDestination }
            return
        }
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: record.metadataURL, to: destination)
    }

    private func destinationMatches(_ payload: Payload, eventID: UUID) -> Bool {
        let directory = EventStore.eventDirectory(root: rootURL, id: eventID).appendingPathComponent(payload.folder)
        let destination = directory.appendingPathComponent(payload.fileURL.lastPathComponent)
        let metadataURL = directory.appendingPathComponent("\(payload.id).json")
        guard safe(directory, under: rootURL), safe(destination, under: directory), safe(metadataURL, under: directory),
              let data = try? Data(contentsOf: metadataURL),
              let saved = payload.decodingSameKind(data),
              saved.rebased(to: destination) == payload.rebased(to: destination) else { return false }
        return sameBytes(payload.fileURL, destination)
    }

    private func sameBytes(_ first: URL, _ second: URL) -> Bool {
        guard regular(first), regular(second),
              let lhs = try? Data(contentsOf: first, options: .mappedIfSafe),
              let rhs = try? Data(contentsOf: second, options: .mappedIfSafe) else { return false }
        return lhs == rhs
    }

    private func regular(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true && files.isReadableFile(atPath: url.path)
    }

    private func safe(_ url: URL, under directory: URL) -> Bool {
        let parent = StoragePath.components(directory)
        let path = StoragePath.components(url)
        guard path.starts(with: parent) else { return false }
        // System container ancestors may be symlinks (/var -> /private/var); only redirects
        // inside the trusted directory are forbidden.
        let suffix = path.dropFirst(parent.count)
        let expected = suffix.reduce(directory.resolvingSymlinksInPath().standardizedFileURL) { $0.appendingPathComponent($1) }
        return StoragePath.components(url, resolvingSymlinks: true) == StoragePath.components(expected)
    }
}
