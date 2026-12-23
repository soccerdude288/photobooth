import CryptoKit
import Foundation

/// The deletion journal: what a deletion is about to remove, written before it touches any
/// store, with each step marked done as it finishes. A relaunch replays unfinished entries forward and
/// never restores anything. One file per item:
///
///     <root>/deletion-journal/<item id>.json
///
/// It lives at the storage root, beside the Photos-index, so deleting an Event can't take it along.
/// Paths are relative to the root, like the Print Queue's records. Replay never prompts for Photos and
/// never needs a Protected Event unlocked: removing a sealed file needs no key. A Protected
/// item's unlocked copy lives in `tmp/`, outside the root; the live step removes it, and launch wipes
/// the whole unlocked cache before replay runs (`EventStore.init` locks).
///
/// The Photos library step is last and is never replayed. An entry whose local steps are done but
/// whose Photos step isn't lists **Photos items left behind** and blocks nothing.
struct DeletionJournal {
    static let folderName = "deletion-journal"

    let rootURL: URL

    var directory: URL { rootURL.appendingPathComponent(Self.folderName, isDirectory: true) }

    func url(forItem id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).json") }

    struct Entry: Codable, Equatable {
        var version = 1
        let itemID: UUID
        let eventID: UUID
        /// The Operator's word for the item ("photo", "GIF", "message").
        let noun: String
        var createdAt = Date()
        var steps: [Step]
        /// The error history already lists this entry's Photos items left behind.
        var photosReported = false
        /// An Event deletion's Event name, for messages once its folder is gone. Absent in item entries.
        var eventName: String?

        /// Collages whose steps aren't all done: the deletion still holds them, like the item itself.
        var unfinishedCollages: Set<UUID> {
            Set(steps.compactMap { step -> UUID? in
                if case .collage(let id, _) = step.action, !step.done { return id }
                return nil
            })
        }

        /// The entry deletes a whole past Event (its item id is `eventEntryID(eventID)`).
        var isEventDeletion: Bool { steps.contains { if case .event = $0.action { return true }; return false } }

        var localStepsDone: Bool { steps.allSatisfy { $0.done || $0.action.isPhotos } }

        /// The Photos asset ids still to delete once the local steps are done.
        var photosLeftBehind: [String] {
            steps.compactMap { step -> [String]? in
                if case .photos(let ids) = step.action, !step.done { return ids }
                return nil
            }.flatMap { $0 }
        }
    }

    struct Step: Codable, Equatable {
        var action: Action
        var done = false
    }

    /// One store's part of the deletion, in the order the entry lists them.
    enum Action: Codable, Equatable {
        /// A Composite's `Originals/<id>/` folder (and, live, its unlocked copy). Ahead of the Composite, so
        /// it never goes while its Original Shots are left with nothing to find them from. Named by id,
        /// not path, so an entry can't name a wider folder.
        case originalShots(compositeID: UUID)
        /// A Composite's Prints in the Print Queue, waiting, failed or done (matched by the item id).
        /// First, so a relaunch never sends a Print of a Composite that is being deleted.
        case printQueue
        /// Root-relative files removed in order (metadata before media, or the sealed file).
        case files(paths: [String])
        /// The Event's email requests for this file name.
        case shareRecords(fileName: String)
        /// Photos-index keys planned for the item. Also clears a Composite's `compositeShots` link.
        case photosIndex(keys: [String])
        /// The Photos library copies the Operator selected. Last, and never replayed.
        case photos(assetIDs: [String])
        /// A past Event's deletion. The folders come from the entry's Event id, so nothing is stored.
        case event(EventStep)
        /// One store's part of deleting a collage made from the item's Original Shots (a Composite whose
        /// `sourceCompositeIDs` name it). It goes in the same entry, ahead of the item's own media.
        case collage(compositeID: UUID, step: CollageStep)

        var kind: Kind {
            switch self {
            case .originalShots: return .originalShots
            case .printQueue: return .printQueue
            case .files: return .media
            case .shareRecords: return .shareRecords
            case .photosIndex: return .photosIndex
            case .photos: return .photos
            case .event(let step): return step.kind
            case .collage(_, let step): return step.kind
            }
        }

        var isPhotos: Bool { kind == .photos }
    }

    /// A collage's steps, as the item's own but naming the collage. Its Photos copies join the item's
    /// single Photos step.
    enum CollageStep: Codable, Equatable, Sendable {
        /// Its Prints in the Print Queue (matched by the collage's id).
        case prints
        /// Its root-relative files (metadata before media, or the sealed file).
        case files(paths: [String])
        /// The Event's email requests for its file name.
        case shareRecords(fileName: String)
        /// Its Photos-index keys; also clears its `compositeShots` link.
        case photosIndex(keys: [String])

        var kind: Kind {
            switch self {
            case .prints: return .printQueue
            case .files: return .media
            case .shareRecords: return .shareRecords
            case .photosIndex: return .photosIndex
            }
        }
    }

    enum Kind: String, Sendable { case originalShots, printQueue, media, shareRecords, photosIndex, photos }

    /// Deleting a past Event, in order: every Print whose Composite is in the Event folder or its Recovery
    /// folder, then the Event folder with everything in it. The Recovery folder stays for the Operator.
    enum EventStep: String, Codable, Sendable {
        case prints, folder

        var kind: Kind { self == .prints ? .printQueue : .media }

        var description: String { self == .prints ? "the Event's Prints in the Print Queue" : "the Event folder" }
    }

    /// An Event deletion's entry id: derived from the Event id, so it never collides with an item's entry
    /// or another entry keyed by the Event id itself, and the live path and launch can both find it.
    static func eventEntryID(_ eventID: UUID) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("deletion-journal/event/\(eventID.uuidString)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5 (name-based)
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// The folders an Event deletion's Print Queue step and launch hold cover, relative to the root.
    static func eventFolders(_ id: UUID) -> [String] { ["Events/\(id.uuidString)", "Recovery/\(id.uuidString)"] }

    /// Where a deletion is, for tests that copy the root mid-deletion.
    enum Checkpoint: Equatable, Sendable, CustomStringConvertible {
        case written
        case done(Kind)

        var description: String {
            switch self {
            case .written: return "written"
            case .done(let kind): return "done(\(kind.rawValue))"
            }
        }
    }

    enum JournalError: LocalizedError {
        case invalidEntry
        case invalidPath(String)
        case photosIndexUnavailable(String)

        var errorDescription: String? {
            switch self {
            case .invalidEntry: return "The saved deletion can't be read."
            case .invalidPath(let path): return "The saved deletion names a file outside its Event (\(path))."
            case .photosIndexUnavailable(let reason): return "the Photos index couldn't be saved (\(reason))"
            }
        }
    }

    struct Report {
        /// Entries replay removed because every step was done.
        var finished: [UUID] = []
        /// Entries waiting only on their Photos step.
        var photosLeftBehind: [Entry] = []
        /// Operator-facing text for each entry replay couldn't finish or read.
        var problems: [String] = []
    }

    // MARK: Reading and writing

    /// Every readable entry, oldest first. Unreadable files are left for `replay` to report.
    func entries() -> [Entry] {
        entryURLs().compactMap { try? load($0) }.sorted { $0.createdAt < $1.createdAt }
    }

    /// An entry with unfinished local steps, or an unreadable one, holds its item, and an unfinished
    /// collage step holds that collage. Photos items left behind don't.
    func blocksDeletion(ofItem id: UUID) -> Bool {
        if entries().contains(where: { $0.unfinishedCollages.contains(id) }) { return true }
        let url = url(forItem: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        guard let entry = try? load(url) else { return true }
        return !entry.localStepsDone
    }

    /// Composites whose entries still have local steps to finish, or can't be read (the file name is the
    /// item id). The Print Queue holds their Prints, in case replay couldn't remove them.
    /// An unfinished collage step holds that collage's Prints too.
    func heldItems() -> Set<UUID> {
        Set(entryURLs().flatMap { url -> [UUID] in
            guard let entry = try? load(url) else { return UUID(uuidString: url.deletingPathExtension().lastPathComponent).map { [$0] } ?? [] }
            return entry.localStepsDone ? [] : [entry.itemID] + entry.unfinishedCollages
        })
    }

    /// Folders whose Prints the Print Queue holds: an unfinished Event deletion's Event and Recovery
    /// folders. An unreadable entry may be an Event deletion: its folders are held if its file name is
    /// the entry id of an Event folder or Recovery folder on disk.
    func heldFolders() -> [URL] {
        let fileManager = FileManager.default
        lazy var onDisk: [UUID: UUID] = {
            let names = ["Events", "Recovery"].flatMap {
                (try? fileManager.contentsOfDirectory(atPath: rootURL.appendingPathComponent($0).path)) ?? []
            }
            return Dictionary(names.compactMap(UUID.init(uuidString:)).map { (Self.eventEntryID($0), $0) },
                              uniquingKeysWith: { first, _ in first })
        }()
        return entryURLs().flatMap { url -> [URL] in
            let id: UUID?
            if let entry = try? load(url) {
                id = entry.isEventDeletion && !entry.localStepsDone ? entry.eventID : nil
            } else {
                id = UUID(uuidString: url.deletingPathExtension().lastPathComponent).flatMap { onDisk[$0] }
            }
            return id.map { Self.eventFolders($0).map { rootURL.appendingPathComponent($0, isDirectory: true) } } ?? []
        }
    }

    func save(_ entry: Entry) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(entry).write(to: url(forItem: entry.itemID), options: .atomic)
    }

    func remove(_ entry: Entry) throws {
        let url = url(forItem: entry.itemID)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    /// Saves `entry` with step `i` done, removing it once every step is.
    func markDone(_ entry: inout Entry, step i: Int) throws {
        entry.steps[i].done = true
        if entry.steps.allSatisfy(\.done) { try remove(entry) } else { try save(entry) }
    }

    private func entryURLs() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
    }

    private func load(_ url: URL) throws -> Entry {
        let entry = try JSONDecoder().decode(Entry.self, from: Data(contentsOf: url))
        guard entry.version == 1, !entry.steps.isEmpty, url.deletingPathExtension().lastPathComponent == entry.itemID.uuidString else {
            throw JournalError.invalidEntry
        }
        return entry
    }

    // MARK: Paths

    /// `url` relative to the root, refusing anything outside it (symlinks included).
    func relativePath(for url: URL) throws -> String {
        guard url.isFileURL, let relative = StoragePath.relative(url, to: rootURL),
              StoragePath.isWithin(url, rootURL, resolvingSymlinks: true) else {
            throw JournalError.invalidPath(url.path)
        }
        return relative
    }

    /// The file a stored path names, which must sit inside the entry's Event folder.
    func fileURL(for relative: String, event: UUID) throws -> URL {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !relative.isEmpty, !relative.hasPrefix("/"),
              !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              parts.count > 2, parts[0] == "Events", parts[1] == Substring(event.uuidString) else {
            throw JournalError.invalidPath(relative)
        }
        let url = rootURL.appendingPathComponent(relative)
        guard try relativePath(for: url) == relative else { throw JournalError.invalidPath(relative) }
        return url
    }

    // MARK: Replay

    /// Finishes every entry's local steps, in file-name order (each step is idempotent, so order doesn't matter), then leaves Photos items left behind in place.
    /// Runs at launch before anything reads the Events; tests call it against a copied root. Problems go
    /// to `history` (when given), and an entry's Photos items left behind are reported there once.
    @MainActor
    @discardableResult
    func replay(index: PhotoLibraryIndex, history: SaveErrorHistory? = nil,
                eventName: (UUID) -> String? = { _ in nil }) -> Report {
        var report = Report()
        for url in entryURLs().sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var entry: Entry
            do {
                entry = try load(url)
                try validate(entry)
            } catch {
                let message = "A saved deletion (\(url.lastPathComponent)) couldn't be finished and was kept untouched: " +
                    "\(error.localizedDescription) Nothing it names was removed."
                report.problems.append(message)
                history?.record(message: message, operation: "Delete everywhere")
                continue
            }
            let name = eventName(entry.eventID) ?? entry.eventName
            let event = name.map { "\"\($0)\"" } ?? "an Event"
            do {
                try finishLocalSteps(&entry, index: index)
            } catch {
                let what = entry.isEventDeletion ? name.map { "the Event \"\($0)\"" } ?? "an Event" : "\(Self.phrase(entry.noun)) from \(event)"
                let message = "Couldn't finish deleting \(what): \(Self.leftText(entry)) (\(error.localizedDescription)). " +
                    "Relaunch the app to retry."
                report.problems.append(message)
                history?.record(message: message, operation: entry.isEventDeletion ? "Delete Event" : "Delete everywhere")
                continue
            }
            guard !entry.photosLeftBehind.isEmpty else {
                report.finished.append(entry.itemID)
                continue
            }
            report.photosLeftBehind.append(entry)
            if let history, !entry.photosReported {
                history.record(message: Self.leftBehindMessage(count: entry.photosLeftBehind.count, noun: entry.noun, event: event),
                               operation: "Delete everywhere")
                entry.photosReported = true
                try? save(entry)
            }
        }
        return report
    }

    static func leftBehindMessage(count: Int, noun: String, event: String) -> String {
        let subject = phrase(noun)
        return "\(subject.prefix(1).uppercased() + subject.dropFirst()) from \(event) \(noun.hasSuffix("s") ? "were" : "was") " +
            "deleted from this device, but \(count) cop\(count == 1 ? "y was" : "ies were") " +
            "left in the Photos app. Delete or keep \(count == 1 ? "it" : "them") in Status → Photos items left behind."
    }

    /// The noun with its article: "a Composite", "an Event", "the Original Shots".
    static func phrase(_ noun: String) -> String {
        let term = term(noun)
        if term.hasSuffix("s") { return "the \(term)" }
        return "\("AEIOUaeiou".contains(term.prefix(1)) ? "an" : "a") \(term)"
    }

    /// What the app calls an entry's noun (entries store the delete page's "photo" and "message").
    static func term(_ noun: String) -> String {
        switch noun {
        case "photo": return "Composite"
        case "message": return "Guestbook Message"
        default: return noun.prefix(1).uppercased() + noun.dropFirst()
        }
    }

    /// The local steps still to do, with their verb: "the media file is left", "the Original Shots, … are left".
    static func leftText(_ entry: Entry) -> String {
        let left = entry.steps.filter { !$0.done && !$0.action.isPhotos }.map(\.action)
        // Only the media file and the Event folder (both `.media`) are singular.
        let singular = left.count == 1 && left[0].kind == .media
        return "\(left.map { describe($0) }.joined(separator: ", ")) \(singular ? "is" : "are") left"
    }

    static func describe(_ kind: Kind) -> String {
        switch kind {
        case .originalShots: return "the Original Shots"
        case .media: return "the media file"
        case .shareRecords: return "the \"Email me\" requests"
        case .printQueue: return "the Prints in the Print Queue"
        case .photosIndex: return "the Photos index entries"
        case .photos: return "the Photos copies"
        }
    }

    /// What's left of one step, for the Operator.
    static func describe(_ action: Action) -> String {
        if case .event(let step) = action { return step.description }
        if case .collage = action { return "the collage's " + describe(action.kind).dropFirst("the ".count) }
        return describe(action.kind)
    }

    /// Every stored path names a file in one of the entry's Event's media folders, before any step runs.
    func validate(_ entry: Entry) throws {
        for step in entry.steps {
            switch step.action {
            case .files(let paths), .collage(_, .files(let paths)):
                guard !paths.isEmpty else { throw JournalError.invalidEntry }
                for path in paths { _ = try mediaFileURL(for: path, event: entry.eventID) }
            default:
                break
            }
        }
    }

    /// `Events/<event>/<media folder>/<file>`, and not a folder: removing a file step's path must never
    /// take a whole folder (or `event.json`) with it.
    private func mediaFileURL(for relative: String, event: UUID) throws -> URL {
        let url = try fileURL(for: relative, event: event)
        let parts = relative.split(separator: "/")
        var isDirectory: ObjCBool = false
        guard parts.count == 4, MediaRecovery.sealedFolders.contains(String(parts[2])),
              !(FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue) else {
            throw JournalError.invalidPath(relative)
        }
        return url
    }

    @MainActor
    private func finishLocalSteps(_ entry: inout Entry, index: PhotoLibraryIndex) throws {
        for i in entry.steps.indices where !entry.steps[i].done && !entry.steps[i].action.isPhotos {
            try run(entry.steps[i].action, in: entry, index: index)
            try markDone(&entry, step: i)
        }
    }

    /// Replays one local step. Idempotent: a file or record already gone counts as done.
    @MainActor
    private func run(_ action: Action, in entry: Entry, index: PhotoLibraryIndex) throws {
        switch action {
        case .originalShots(let id):
            try EventStore.removeOriginalShots(forComposite: id, inEventDirectory: EventStore.eventDirectory(root: rootURL, id: entry.eventID))
        case .printQueue:
            try PrintQueue.removeSavedPrints(of: entry.itemID, storageURL: rootURL.appendingPathComponent(PrintQueue.fileName))
        case .files(let paths):
            try removeFiles(paths, event: entry.eventID)
        case .shareRecords(let fileName):
            try EventStore.removeShareRecords(forFileName: fileName,
                                              inEventDirectory: EventStore.eventDirectory(root: rootURL, id: entry.eventID))
        case .photosIndex(let keys):
            index.forget(keys: keys, compositeID: entry.itemID)
            if let error = index.persistenceError { throw JournalError.photosIndexUnavailable(error) }
        case .photos:
            break
        case .event(.prints):
            try PrintQueue.removeSavedPrints(inFolders: Self.eventFolders(entry.eventID),
                                             storageURL: rootURL.appendingPathComponent(PrintQueue.fileName))
        case .event(.folder):
            do {
                try FileManager.default.removeItem(at: EventStore.eventDirectory(root: rootURL, id: entry.eventID))
            } catch let error as NSError where error.domain == NSCocoaErrorDomain
                && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {}
        case .collage(let id, .prints):
            try PrintQueue.removeSavedPrints(of: id, storageURL: rootURL.appendingPathComponent(PrintQueue.fileName))
        case .collage(_, .files(let paths)):
            try removeFiles(paths, event: entry.eventID)
        case .collage(_, .shareRecords(let fileName)):
            try EventStore.removeShareRecords(forFileName: fileName,
                                              inEventDirectory: EventStore.eventDirectory(root: rootURL, id: entry.eventID))
        case .collage(let id, .photosIndex(let keys)):
            index.forget(keys: keys, compositeID: id)
            if let error = index.persistenceError { throw JournalError.photosIndexUnavailable(error) }
        }
    }

    /// A file step's paths, each inside the entry's Event; one already gone counts as removed.
    private func removeFiles(_ paths: [String], event: UUID) throws {
        for path in paths {
            let url = try mediaFileURL(for: path, event: event)
            do {
                try FileManager.default.removeItem(at: url)
            } catch let error as NSError where error.domain == NSCocoaErrorDomain
                && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
                continue
            }
            SealedMediaCache.shared.remove(url)
        }
    }
}

extension EventStore {
    /// Launch: finishes interrupted deletions before the Gallery, the Print Queue or the Remote read
    /// any Event, reporting what's left to the save-error history.
    @discardableResult
    func replayDeletionJournal(index: PhotoLibraryIndex) -> DeletionJournal.Report {
        let names = Dictionary(allEvents().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let report = DeletionJournal(rootURL: rootURL).replay(index: index, history: saveErrors) { names[$0] }
        if !report.finished.isEmpty || !report.photosLeftBehind.isEmpty { contentRevision += 1 }
        return report
    }
}
