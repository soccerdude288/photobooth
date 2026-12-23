import Photos
import SwiftUI

// "Delete everywhere": removes a Composite, GIF or Guestbook Message from the Event, the Print
// Queue, the email requests and the Photos library (the booth's saved copy and, for a Composite,
// the copies of its Shots). A Composite's Original Shots go with it, on the device and in Photos, and
// so do the collages made from them (Composites whose `sourceCompositeIDs` name it).
// "Delete originals" removes an Event's Original Shots the same way and keeps everything else.

/// Something a guest made that the Operator can delete.
enum DeletableItem: Identifiable, Hashable {
    case composite(Composite)
    case gif(Gif)
    case message(GuestbookMessage)

    var id: UUID {
        switch self {
        case .composite(let c): return c.id
        case .gif(let g): return g.id
        case .message(let m): return m.id
        }
    }

    var fileURL: URL {
        switch self {
        case .composite(let c): return c.fileURL
        case .gif(let g): return g.fileURL
        case .message(let m): return m.fileURL
        }
    }

    var createdAt: Date {
        switch self {
        case .composite(let c): return c.createdAt
        case .gif(let g): return g.createdAt
        case .message(let m): return m.recordedAt
        }
    }

    var noun: String {
        switch self {
        case .composite: return "photo"
        case .gif: return "GIF"
        case .message: return "message"
        }
    }
}

/// One Photos library item that may belong to the deleted item.
struct PhotosCandidate: Identifiable, Hashable {
    enum Role: Hashable {
        /// The copy the booth saved (recorded when it was saved).
        case boothCopy
        /// A copy of one of the Composite's Shots: its Original Shot, or the camera's file (recorded).
        case cameraOriginal
        /// Not recorded, but made around the same time (older items, before recording began).
        case nearby
        /// The booth's copy of a collage made from the Composite's Shots (recorded), which goes with it.
        case collageCopy
    }
    let id: String
    let role: Role
}

/// What deleting an item will remove.
struct DeletionPlan {
    let item: DeletableItem
    let eventID: UUID
    var waitingPrints: [Print.ID] = []
    var printingNow = false
    var emailRequests = 0
    var photos: [PhotosCandidate] = []
    var photosAccess = true
    /// A plan built without a durable Photos index cannot identify every saved copy.
    var photosIndexError: String?
    /// Index keys behind the recorded Photos items, forgotten once they are deleted.
    var indexKeys: [String] = []
    /// Collages made from a Composite's Original Shots (their `sourceCompositeIDs` name it), oldest
    /// first. They are deleted with it, in the same journal entry; deleting a collage takes nothing else.
    var collages: [Composite] = []
    /// Each collage's Photos-index keys (its booth copy's digest and its `compositeShots` link).
    var collageIndexKeys: [UUID: [String]] = [:]

    /// The confirm step's sentence naming the collages, or nil when there are none.
    var collagesText: String? {
        guard !collages.isEmpty else { return nil }
        let count = collages.count
        return "\(count) collage\(count == 1 ? "" : "s") made from this \(item.noun)'s Shots will be deleted too."
    }
}

/// What deleting an Event's Original Shots will remove.
struct OriginalsDeletionPlan {
    let event: Event
    /// The Composites whose `Originals/<id>/` folders go (deleted Composites' leftovers too).
    var compositeIDs: [UUID] = []
    /// What they take on this device.
    var bytes: Int64 = 0
    /// Their recorded Photos copies still in the library.
    var photoIDs: [String] = []
    var photosAccess = true
    var photosIndexError: String?
    /// Index keys behind `photoIDs`, forgotten once those are deleted.
    var indexKeys: [String] = []
}

/// The Photos library side, behind a protocol so the rest is testable.
@MainActor
protocol PhotosLibraryAccess {
    func authorize() async -> Bool
    /// The ids that still exist in the library.
    func existing(_ ids: [String]) -> [String]
    /// Items made between `start` and `end` (images, or videos when `videos`).
    func ids(createdFrom start: Date, to end: Date, videos: Bool) -> [String]
    func delete(_ ids: [String]) async throws
}

@MainActor
struct LivePhotosLibrary: PhotosLibraryAccess {
    func authorize() async -> Bool {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite) == .authorized
    }

    func existing(_ ids: [String]) -> [String] {
        guard !ids.isEmpty else { return [] }
        let found = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        return (0..<found.count).map { found.object(at: $0).localIdentifier }
    }

    func ids(createdFrom start: Date, to end: Date, videos: Bool) -> [String] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@", start as NSDate, end as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let found = PHAsset.fetchAssets(with: videos ? .video : .image, options: options)
        return (0..<found.count).map { found.object(at: $0).localIdentifier }
    }

    func delete(_ ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        // iOS asks the Operator to confirm the deletion from the library.
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets)
        }
    }
}

@MainActor
final class EverywhereDeleter {
    let store: EventStore
    let printQueue: PrintQueue
    let index: PhotoLibraryIndex
    let photos: any PhotosLibraryAccess
    /// The latest Session's Original Shots save, still running (`SessionFlow.originalsSave`).
    let originalsSave: @MainActor () -> Task<Void, Never>?

    /// How far around the item's time unrecorded Photos items are offered (not preselected).
    static let nearbyBefore: TimeInterval = 120
    static let nearbyAfter: TimeInterval = 240

    init(store: EventStore, printQueue: PrintQueue, index: PhotoLibraryIndex = .shared,
         photos: (any PhotosLibraryAccess)? = nil, originalsSave: @escaping @MainActor () -> Task<Void, Never>? = { nil }) {
        self.store = store
        self.printQueue = printQueue
        self.index = index
        self.photos = photos ?? PreviewPhotosLibrary.forLaunch
        self.originalsSave = originalsSave
    }

    func plan(for item: DeletableItem) async -> DeletionPlan {
        // A Composite's Original Shots may still be saving: their Photos copies and index links come with them.
        if case .composite = item { await originalsSave()?.value }
        var plan = DeletionPlan(item: item, eventID: store.event.id)
        plan.photosIndexError = index.persistenceError
        if case .composite(let composite) = item {
            plan.collages = collages(madeFrom: composite.id)
            let ids = Set([composite.id] + plan.collages.map(\.id))
            let prints = printQueue.items.filter { ids.contains($0.composite.id) }
            plan.waitingPrints = prints.filter { $0.status != .printing }.map(\.id)
            plan.printingNow = prints.contains { $0.status == .printing }
        }
        let fileNames = Set([item.fileURL.lastPathComponent] + plan.collages.map(\.fileURL.lastPathComponent))
        plan.emailRequests = store.shareRecords(forEvent: plan.eventID).filter { fileNames.contains($0.fileName) }.count
        // Before Photos access: the collages go even when their Photos copies can't be found.
        for collage in plan.collages {
            var keys: [String] = []
            if let data = try? Data(contentsOf: collage.fileURL) { keys.append(PhotoLibraryIndex.digest(data)) }
            for key in index.shotDigests(forComposite: collage.id) where !keys.contains(key) { keys.append(key) }
            plan.collageIndexKeys[collage.id] = keys
        }

        // Recorded library items.
        var copyKeys: [String] = []
        var originalKeys: [String] = []
        switch item {
        case .composite(let composite):
            if let data = try? Data(contentsOf: composite.fileURL) { copyKeys.append(PhotoLibraryIndex.digest(data)) }
            originalKeys = index.shotDigests(forComposite: composite.id)
        case .gif(let gif):
            if let data = try? Data(contentsOf: gif.fileURL) { copyKeys.append(PhotoLibraryIndex.digest(data)) }
        case .message(let message):
            copyKeys.append(PhotoLibraryIndex.fileKey(message.fileURL))
        }
        plan.indexKeys = copyKeys + originalKeys

        guard await photos.authorize() else {
            plan.photosAccess = false
            return plan
        }
        var seen = Set<String>()
        func add(_ ids: [String], _ role: PhotosCandidate.Role) {
            for id in photos.existing(ids) where seen.insert(id).inserted {
                plan.photos.append(PhotosCandidate(id: id, role: role))
            }
        }
        add(copyKeys.flatMap(index.assetIDs(forKey:)), .boothCopy)
        add(originalKeys.flatMap(index.assetIDs(forKey:)), .cameraOriginal)
        add(plan.collages.flatMap { plan.collageIndexKeys[$0.id] ?? [] }.flatMap(index.assetIDs(forKey:)), .collageCopy)
        // A Retaken Composite never reached Photos, and the accepted take's copy was saved moments after
        // it, so nothing nearby is offered.
        if case .composite(let composite) = item, composite.retaken { return plan }
        let isVideo: Bool
        if case .message = item { isVideo = true } else { isVideo = false }
        add(photos.ids(createdFrom: item.createdAt.addingTimeInterval(-Self.nearbyBefore),
                       to: item.createdAt.addingTimeInterval(Self.nearbyAfter), videos: isVideo), .nearby)
        return plan
    }

    /// The current Event's collages made from `compositeID`'s Original Shots. A collage's sources are
    /// always Session Composites, so there is no chain to follow. Test Sessions keep no Original Shots.
    func collages(madeFrom compositeID: UUID) -> [Composite] {
        store.composites().filter { $0.id != compositeID && $0.sourceCompositeIDs.contains(compositeID) }
    }

    /// Tests: runs once the journal entry is written and after each step.
    var afterStep: (@MainActor (DeletionJournal.Checkpoint) -> Void)?

    enum Outcome: Equatable {
        case deleted
        /// Deleted from this device; the Photos step was declined and this many copies remain.
        case photosLeftBehind(Int)
    }

    /// Deletes the item everywhere through the deletion journal. `photoIDs` are the Photos
    /// items the Operator confirmed. The entry is saved before any store changes; then a Composite's
    /// Original Shots and Prints, the media, its "Email me" requests and its Photos-index keys go, each
    /// marked done once its store has saved, and the Photos copies go last. A declined Photos confirmation leaves the entry as
    /// Photos items left behind; a local step that fails leaves it for the next launch.
    @discardableResult
    func delete(_ plan: DeletionPlan, photoIDs: Set<String>) async throws -> Outcome {
        // Before the checks and the entry, so a save still running can't recreate `Originals/<id>/` afterwards.
        if case .composite = plan.item { await originalsSave()?.value }
        try Task.checkCancellation()
        if let error = plan.photosIndexError ?? index.persistenceError {
            throw DeletionError.photosIndexUnavailable(error)
        }
        let eventFolder = store.directory(forEvent: plan.eventID)
        // A Protected Event's item is shown from its unlocked copy; its source is the sealed file.
        let isSealed = store.event.isProtected
        let source = isSealed ? store.sealedFileURL(id: plan.item.id) : plan.item.fileURL
        guard let source, plan.eventID == store.event.id, StoragePath.isWithin(source, eventFolder),
              FileManager.default.fileExists(atPath: source.path) else {
            throw DeletionError.stalePlan
        }
        // A collage made or deleted since the plan: a new one would be left naming a deleted source.
        let collageSources = try plan.collages.map { collage -> URL in
            let url = isSealed ? store.sealedFileURL(id: collage.id) : collage.fileURL
            guard let url, StoragePath.isWithin(url, eventFolder),
                  FileManager.default.fileExists(atPath: url.path) else { throw DeletionError.stalePlan }
            return url
        }
        if case .composite(let composite) = plan.item,
           collages(madeFrom: composite.id).map(\.id) != plan.collages.map(\.id) {
            throw DeletionError.stalePlan
        }
        guard !journal.blocksDeletion(ofItem: plan.item.id),
              !plan.collages.contains(where: { journal.blocksDeletion(ofItem: $0.id) }) else { throw DeletionError.unfinishedDeletion }
        // The hold refuses a Print in flight (the item's or a collage's) and keeps new ones from starting.
        // It only covers the local steps: Photos comes after them.
        let hold = try printQueue.beginDeletingSources(at: [source] + collageSources, isDirectory: false)
        var entry: DeletionJournal.Entry
        do {
            defer { printQueue.endDeletingSource(hold) }
            entry = try deleteLocally(plan, source: source, isSealed: isSealed, photoIDs: photoIDs, hold: hold)
        }
        // The Event as it was: the Operator can switch Events during the iOS confirmation.
        return await deletePhotos(&entry, noun: plan.item.noun, event: store.event)
    }

    private var journal: DeletionJournal { DeletionJournal(rootURL: store.rootURL) }

    /// Writes the entry, then runs its local steps in order, marking each done once its store has saved.
    private func deleteLocally(_ plan: DeletionPlan, source: URL, isSealed: Bool, photoIDs: Set<String>,
                               hold: UUID) throws -> DeletionJournal.Entry {
        let journal = self.journal
        let fileName = plan.item.fileURL.lastPathComponent
        let metadata = Self.metadataURL(for: plan.item.id, fileURL: plan.item.fileURL)
        let files = try (isSealed ? [source] : [metadata, plan.item.fileURL]).map { try journal.relativePath(for: $0) }
        // Each collage's files, the same way (a Protected Event's collage is sealed like its source).
        var collagesByID: [UUID: Composite] = [:]
        let collageFiles = try plan.collages.map { collage -> [String] in
            collagesByID[collage.id] = collage
            let urls = isSealed ? [store.sealedFileURL(id: collage.id)].compactMap { $0 }
                                : [Self.metadataURL(for: collage.id, fileURL: collage.fileURL), collage.fileURL]
            return try urls.map { try journal.relativePath(for: $0) }
        }
        // Refused here, before the entry, rather than kept as unreadable at the next launch.
        try journal.validate(DeletionJournal.Entry(itemID: plan.item.id, eventID: plan.eventID, noun: plan.item.noun,
                                                   steps: [.init(action: .files(paths: files))]
                                                       + collageFiles.map { .init(action: .collage(compositeID: plan.item.id, step: .files(paths: $0))) }))
        var steps: [DeletionJournal.Step] = []
        if case .composite = plan.item { steps += [.init(action: .originalShots(compositeID: plan.item.id)), .init(action: .printQueue)] }
        // The collages before the item's own media, as its Original Shots go before it: Prints first, so a
        // relaunch never sends one, then each collage's files, "Email me" requests and Photos-index keys.
        steps += plan.collages.map { .init(action: .collage(compositeID: $0.id, step: .prints)) }
        for (collage, paths) in zip(plan.collages, collageFiles) {
            steps += [
                .init(action: .collage(compositeID: collage.id, step: .files(paths: paths))),
                .init(action: .collage(compositeID: collage.id, step: .shareRecords(fileName: collage.fileURL.lastPathComponent))),
                .init(action: .collage(compositeID: collage.id, step: .photosIndex(keys: plan.collageIndexKeys[collage.id] ?? []))),
            ]
        }
        steps += [
            .init(action: .files(paths: files)),
            .init(action: .shareRecords(fileName: fileName)),
            .init(action: .photosIndex(keys: plan.indexKeys)),
        ]
        // The order the Operator saw them in, so a retry offers the same list.
        let selected = plan.photos.map(\.id).filter(photoIDs.contains) + photoIDs.subtracting(plan.photos.map(\.id)).sorted()
        if !selected.isEmpty { steps.append(.init(action: .photos(assetIDs: selected))) }
        var entry = DeletionJournal.Entry(itemID: plan.item.id, eventID: plan.eventID, noun: plan.item.noun, steps: steps)
        try journal.save(entry)
        afterStep?(.written)

        do {
            for i in entry.steps.indices where !entry.steps[i].action.isPhotos {
                switch entry.steps[i].action {
                case .originalShots(let id):
                    // The unlocked copy first (it lives outside the root, so the entry can't name it).
                    try store.deleteOriginals(forComposite: id)
                case .printQueue:
                    try printQueue.removePrints(of: plan.item.id, heldBy: hold)
                case .files:
                    if isSealed {
                        try store.deleteSealedItem(id: plan.item.id, reportsFailure: false)
                    } else {
                        try store.deleteMedia(fileURL: plan.item.fileURL, metadataURL: metadata, reportsFailure: false)
                    }
                case .shareRecords:
                    try store.deleteShareRecords(forFileName: fileName, event: plan.eventID)
                case .photosIndex:
                    // A Composite's id also clears its `compositeShots` link; for a GIF or message it's a no-op.
                    index.forget(keys: plan.indexKeys, compositeID: plan.item.id)
                    if let error = index.persistenceError { throw DeletionJournal.JournalError.photosIndexUnavailable(error) }
                case .photos:
                    break
                case .event:
                    break
                case .collage(let id, .prints):
                    try printQueue.removePrints(of: id, heldBy: hold)
                case .collage(let id, .files):
                    if isSealed {
                        try store.deleteSealedItem(id: id, reportsFailure: false)
                    } else if let collage = collagesByID[id] {
                        try store.deleteMedia(fileURL: collage.fileURL, metadataURL: Self.metadataURL(for: id, fileURL: collage.fileURL),
                                              reportsFailure: false)
                    }
                case .collage(_, .shareRecords(let name)):
                    try store.deleteShareRecords(forFileName: name, event: plan.eventID)
                case .collage(let id, .photosIndex(let keys)):
                    index.forget(keys: keys, compositeID: id)
                    if let error = index.persistenceError { throw DeletionJournal.JournalError.photosIndexUnavailable(error) }
                }
                try journal.markDone(&entry, step: i)
                afterStep?(.done(entry.steps[i].action.kind))
            }
        } catch {
            let reason = "\(DeletionJournal.leftText(entry)) (\(error.localizedDescription))"
            store.saveErrors.record(message: "Couldn't finish deleting \(DeletionJournal.phrase(plan.item.noun)) from \"\(store.event.name)\": \(reason). Relaunch the app to retry.",
                                    operation: "Delete everywhere", event: store.event)
            throw DeletionError.unfinishedLocally(reason)
        }
        return entry
    }

    /// An item's metadata file, beside its media.
    private static func metadataURL(for id: UUID, fileURL: URL) -> URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("\(id.uuidString).json")
    }

    /// The Photos step, last. Declined, cancelled or failed, the local deletion stands and the copies
    /// still in the library stay in the entry as Photos items left behind.
    private func deletePhotos(_ entry: inout DeletionJournal.Entry, noun: String, event: Event) async -> Outcome {
        guard let photosStep = entry.steps.firstIndex(where: \.action.isPhotos),
              case .photos(let selected) = entry.steps[photosStep].action else { return .deleted }
        do {
            try await photos.delete(selected)
            try journal.markDone(&entry, step: photosStep)
            afterStep?(.done(.photos))
            return .deleted
        } catch {
            let left = photos.existing(selected)
            entry.steps[photosStep].action = .photos(assetIDs: left)
            guard !left.isEmpty else {
                try? journal.markDone(&entry, step: photosStep)
                return .deleted
            }
            entry.photosReported = true
            try? journal.save(entry)
            store.saveErrors.record(message: DeletionJournal.leftBehindMessage(count: left.count, noun: noun,
                                                                               event: "\"\(event.name)\""),
                                    operation: "Delete everywhere", event: event)
            return .photosLeftBehind(left.count)
        }
    }

    // MARK: Delete originals

    /// Plans removing every Original Shot of `event`. Their Photos copies are found from the digests
    /// of the files on disk, not the Composite's whole Photos-index link: that also holds the camera
    /// files' digests (the same bytes at Full), and Delete everywhere still needs it for the Composite.
    func planOriginals(for event: Event) async -> OriginalsDeletionPlan {
        // A Session's Original Shots may still be saving (into the Event it was taken at).
        await originalsSave()?.value
        var plan = OriginalsDeletionPlan(event: event)
        plan.photosIndexError = index.persistenceError
        plan.compositeIDs = store.originalsCompositeIDs(forEvent: event.id)
        plan.bytes = store.originalsSize(forEvent: event.id)
        // A Protected Event's never went to Photos.
        guard !event.isProtected, !plan.compositeIDs.isEmpty else { return plan }
        let keys = await EventStore.originalsPhotosKeys(inEventDirectory: store.directory(forEvent: event.id))
        let recorded = keys.filter { !index.assetIDs(forKey: $0).isEmpty }
        // Nothing recorded: no Photos prompt.
        guard !recorded.isEmpty else { return plan }
        guard await photos.authorize() else {
            plan.photosAccess = false
            return plan
        }
        var seen = Set<String>()
        plan.photoIDs = photos.existing(recorded.flatMap(index.assetIDs(forKey:))).filter { seen.insert($0).inserted }
        plan.indexKeys = recorded
        return plan
    }

    /// Deletes the plan's Original Shots through the deletion journal: one Original Shots step
    /// per folder (sealed or not), then the Photos-index keys of their copies, then the copies themselves
    /// (iOS asks to confirm). A declined Photos confirmation leaves the entry as Photos items left behind.
    /// A Protected Event must be current and unlocked.
    @discardableResult
    func deleteOriginals(_ plan: OriginalsDeletionPlan) async throws -> Outcome {
        // Before the checks and the entry, so a save still running can't add a folder afterwards.
        await originalsSave()?.value
        try Task.checkCancellation()
        if let error = plan.photosIndexError ?? index.persistenceError {
            throw DeletionError.photosIndexUnavailable(error)
        }
        try checkOriginalsPlan(plan)
        // Its own id: an Event's id would collide with deleting the Event, and a second run would overwrite
        // Photos items left behind by the first. Only the keys of copies about to go are forgotten; the
        // Composites' `compositeShots` links stay for Delete everywhere (the entry's id matches no Composite).
        var steps = plan.compositeIDs.map { DeletionJournal.Step(action: .originalShots(compositeID: $0)) }
        steps.append(.init(action: .photosIndex(keys: plan.indexKeys)))
        if !plan.photoIDs.isEmpty { steps.append(.init(action: .photos(assetIDs: plan.photoIDs))) }
        var entry = DeletionJournal.Entry(itemID: UUID(), eventID: plan.event.id, noun: Self.originalsNoun, steps: steps)
        try journal.save(entry)
        afterStep?(.written)

        do {
            for i in entry.steps.indices where !entry.steps[i].action.isPhotos {
                switch entry.steps[i].action {
                case .originalShots(let id):
                    // The unlocked copy first (it lives outside the root, so the entry can't name it).
                    try store.deleteOriginals(forComposite: id, in: plan.event)
                case .photosIndex(let keys):
                    index.forget(keys: keys, compositeID: entry.itemID)
                    if let error = index.persistenceError { throw DeletionJournal.JournalError.photosIndexUnavailable(error) }
                default:
                    break
                }
                try journal.markDone(&entry, step: i)
                afterStep?(.done(entry.steps[i].action.kind))
            }
        } catch {
            let reason = "\(DeletionJournal.leftText(entry)) (\(error.localizedDescription))"
            store.saveErrors.record(message: "Couldn't finish deleting the Original Shots of \"\(plan.event.name)\": \(reason). Relaunch the app to retry.",
                                    operation: "Delete originals", event: plan.event)
            throw DeletionError.unfinishedLocally(reason)
        }
        return await deletePhotos(&entry, noun: Self.originalsNoun, event: plan.event)
    }

    /// The journal's word for an Event's Original Shots (Photos items left behind shows it as is).
    static let originalsNoun = "Original Shots"

    /// The Event still exists with the same Original Shots folders (a Session finishing meanwhile adds one).
    private func checkOriginalsPlan(_ plan: OriginalsDeletionPlan) throws {
        guard FileManager.default.fileExists(atPath: store.directory(forEvent: plan.event.id).path),
              store.originalsCompositeIDs(forEvent: plan.event.id) == plan.compositeIDs else {
            throw DeletionError.stalePlan
        }
        if plan.event.isProtected, plan.event.id != store.event.id || store.vaultState != .unlocked {
            throw DeletionError.locked
        }
    }

    enum DeletionError: LocalizedError, Equatable {
        case stalePlan
        case photosIndexUnavailable(String)
        case locked
        /// An earlier deletion of this item still has local steps to finish.
        case unfinishedDeletion
        /// The journal entry was written but a local step failed; the next launch finishes it.
        case unfinishedLocally(String)

        var errorDescription: String? {
            switch self {
            case .unfinishedDeletion:
                return "An earlier deletion of this item hasn't finished. Relaunch the app to finish it; nothing more was removed."
            case .unfinishedLocally(let reason):
                return "This device's copy was only partly removed: \(reason). Relaunch the app to finish the deletion."
            case .stalePlan: return "The Event or item changed. Open the deletion page again; nothing was removed."
            case .locked: return "Unlock the Event with its password first; nothing was removed."
            case .photosIndexUnavailable(let reason):
                return "The Photos index is unavailable, so this deletion may omit saved copies. Repair and retry the Photos index, then reopen this deletion page. \(reason)"
            }
        }
    }
}

// MARK: - UI

/// Pushes the delete page for `item` inside the detail sheet's NavigationStack. (A sheet presented
/// from inside another sheet's toolbar didn't open reliably on the iPad.)
struct DeleteEverywhereButton: View {
    let item: DeletableItem
    var onDeleted: () -> Void

    var body: some View {
        NavigationLink {
            DeleteEverywhereSheet(item: item) { deleted in
                if deleted { onDeleted() }
            }
        } label: {
            Label("Delete everywhere…", systemImage: "trash")
                .foregroundStyle(.red)
        }
        .accessibilityIdentifier("deleteEverywhere")
    }
}

struct DeleteEverywhereSheet: View {
    let item: DeletableItem
    let done: (_ deleted: Bool) -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(EventStore.self) private var store
    @Environment(PrintQueue.self) private var printQueue

    @Environment(\.dismiss) private var dismiss
    @State private var plan: DeletionPlan?
    @State private var selectedPhotos = Set<String>()
    @State private var confirming = false
    @State private var working = false
    @State private var errorText: String?
    /// Deleted from this device, but the Photos confirmation was declined.
    @State private var leftBehindText: String?

    var body: some View {
        Group {
            Group {
                if let plan {
                    form(plan)
                } else {
                    ProgressView("Finding every copy…")
                }
            }
            .navigationTitle("Delete this \(item.noun)")
            .navigationBarBackButtonHidden(true)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if leftBehindText != nil {
                        Button("Done") { done(true); dismiss() }
                            .accessibilityIdentifier("doneDeleteEverywhere")
                    } else {
                        Button("Cancel") { done(false); dismiss() }
                            .disabled(working)
                            .accessibilityIdentifier("cancelDeleteEverywhere")
                    }
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button("Delete", role: .destructive) { confirming = true }
                        .disabled(plan == nil || working || leftBehindText != nil || plan?.printingNow == true
                                  || plan?.photosIndexError != nil)
                        .accessibilityIdentifier("confirmDeleteEverywhere")
                }
            }
            .confirmationDialog("Delete this \(item.noun) everywhere?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Delete everywhere", role: .destructive) { Task { await run() } }
            } message: {
                Text([plan?.collagesText,
                      !selectedPhotos.isEmpty
                        ? "This can't be undone. It's removed from this device first; if you cancel the iOS confirmation, only the Photos copies are left."
                        : "This can't be undone."].compactMap { $0 }.joined(separator: " "))
            }
        }
        .operatorIdleHold(true)
        .task {
            let deleter = self.deleter
            let made = await deleter.plan(for: item)
            plan = made
            selectedPhotos = Set(made.photos.filter { $0.role != .nearby }.map(\.id))
        }
    }

    private var deleter: EverywhereDeleter {
        let flow = env.flow
        return EverywhereDeleter(store: store, printQueue: printQueue, originalsSave: { flow.originalsSave })
    }

    private func form(_ plan: DeletionPlan) -> some View {
        Form {
            Section("On this device") {
                Label("The \(item.noun) in this Event (Gallery, export, party reel, start screen)", systemImage: "checkmark.circle.fill")
                if let collagesText = plan.collagesText {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(collagesText, systemImage: "checkmark.circle.fill")
                            .accessibilityIdentifier("deleteCollages")
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) {
                                ForEach(plan.collages) { CollageThumbnail(composite: $0) }
                            }
                        }
                    }
                }
                if !plan.waitingPrints.isEmpty {
                    Label("\(plan.waitingPrints.count) Print\(plan.waitingPrints.count == 1 ? "" : "s") removed from the Print Queue", systemImage: "checkmark.circle.fill")
                }
                if plan.printingNow {
                    Label("A copy is printing right now. Wait for it to finish, then open this page again to delete.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if plan.emailRequests > 0 {
                    Label("\(plan.emailRequests) \"Email me\" request\(plan.emailRequests == 1 ? "" : "s") removed", systemImage: "checkmark.circle.fill")
                }
            }
            Section {
                if let error = plan.photosIndexError {
                    Text("Deletion is paused because the Photos index could not be read or saved. Repair and retry it in Status, then reopen this page. \(error)")
                        .foregroundStyle(.red)
                } else if !plan.photosAccess {
                    Text("Photos access is off, so copies in the Photos app can't be found. Allow full Photos access for SnapSpot Booth in Settings, then try again.")
                        .foregroundStyle(.secondary)
                } else if plan.photos.isEmpty {
                    Text("Nothing in the Photos app matches.").foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], spacing: 12) {
                        ForEach(plan.photos) { candidate in
                            PhotosCandidateTile(candidate: candidate, selected: selectedPhotos.contains(candidate.id)) {
                                if selectedPhotos.contains(candidate.id) { selectedPhotos.remove(candidate.id) } else { selectedPhotos.insert(candidate.id) }
                            }
                        }
                    }
                    .padding(.vertical, 8)
                }
            } header: {
                HStack {
                    Text("In the Photos app")
                    Spacer()
                    if !plan.photos.isEmpty {
                        Button(selectedPhotos.count == plan.photos.count ? "Select none" : "Select all") {
                            selectedPhotos = selectedPhotos.count == plan.photos.count ? [] : Set(plan.photos.map(\.id))
                        }
                        .textCase(nil)
                        .accessibilityIdentifier("selectAllPhotos")
                    }
                }
            } footer: {
                Text("This device's copy is removed first, then checked items are deleted from Photos (iOS asks you to confirm; cancelling leaves only the Photos copies). \"Saved by the booth\", \"Camera original\" and \"Collage\" were recorded when they were saved. \"Same time\" items weren't recorded (older photos); check the ones that belong to this \(item.noun). The camera's memory card keeps its own copy of every original: delete it on the camera.")
            }
            if let leftBehindText {
                Section { Text(leftBehindText).foregroundStyle(.orange) }
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
            if working {
                Section { ProgressView("Deleting…") }
            }
        }
    }

    private func run() async {
        guard let plan else { return }
        working = true
        defer { working = false }
        do {
            let outcome = try await deleter.delete(plan, photoIDs: selectedPhotos)
            if case .photosLeftBehind(let count) = outcome {
                errorText = nil
                leftBehindText = "Deleted from this device. \(count) cop\(count == 1 ? "y was" : "ies were") left in the Photos app; Status lists \(count == 1 ? "it" : "them")."
                return
            }
            done(true)
        } catch {
            errorText = "Couldn't complete deletion: \(error.localizedDescription)"
        }
    }
}

private struct PhotosCandidateTile: View {
    let candidate: PhotosCandidate
    let selected: Bool
    let toggle: () -> Void

    @State private var image: UIImage?

    var body: some View {
        Button(action: toggle) {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else {
                            Color.secondary.opacity(0.2)
                        }
                    }
                    .frame(width: 130, height: 100)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .opacity(selected ? 1 : 0.45)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(selected ? .red : .white)
                        .shadow(radius: 2)
                        .padding(6)
                }
                Text(label).font(.caption).foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .task { image = await Self.thumbnail(candidate.id) }
    }

    private var label: String {
        switch candidate.role {
        case .boothCopy: return "Saved by the booth"
        case .cameraOriginal: return "Camera original"
        case .nearby: return "Same time"
        case .collageCopy: return "Collage"
        }
    }

    @MainActor
    static func thumbnail(_ id: String) async -> UIImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.isNetworkAccessAllowed = false
        return await withCheckedContinuation { continuation in
            var resumed = false
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 260, height: 200),
                                                  contentMode: .aspectFill, options: options) { image, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                guard !resumed, !degraded || image == nil else { return }
                resumed = true
                continuation.resume(returning: image)
            }
        }
    }
}

/// A small thumbnail of a collage that goes with the deleted Composite.
private struct CollageThumbnail: View {
    let composite: Composite

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Color.secondary.opacity(0.2)
            }
        }
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
        .task(id: composite.id) {
            let url = composite.fileURL
            image = await Task.detached(priority: .utility) { () -> UncheckedBox<UIImage?> in
                UncheckedBox((try? Data(contentsOf: url)).flatMap { Shot.thumbnail(of: $0, maxPixelSize: 128) })
            }.value.value
        }
    }
}
