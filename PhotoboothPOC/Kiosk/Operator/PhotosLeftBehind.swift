import SwiftUI

// "Photos items left behind": a deletion that finished on this device but whose Photos
// step was declined, cancelled or cut off by a relaunch. The Operator deletes the copies from Photos
// here, or keeps them. Neither touches anything else: the item, its share records and its
// Photos-index keys are already gone.

/// The deletion journal's entries waiting only on their Photos step, and the two ways to finish them.
@MainActor
struct PhotosLeftBehind {
    let journal: DeletionJournal
    let photos: any PhotosLibraryAccess

    /// One entry, with the copies still in the library.
    struct Item: Identifiable, Equatable {
        let entry: DeletionJournal.Entry
        let copies: [String]

        var id: UUID { entry.itemID }
    }

    struct Listing: Equatable {
        /// Photos access is off: the entries are listed without counting their copies.
        var photosAccess = true
        var items: [Item] = []
    }

    enum LeftBehindError: LocalizedError, Equatable {
        /// The entry is gone, or it still has local steps for a relaunch to finish.
        case notLeftBehind
        case noPhotosAccess

        var errorDescription: String? {
            switch self {
            case .notLeftBehind: return "This deletion has changed. Open the page again."
            case .noPhotosAccess: return "Photos access is off. Allow full Photos access for SnapSpot Booth in Settings, then try again."
            }
        }
    }

    init(journal: DeletionJournal, photos: (any PhotosLibraryAccess)? = nil) {
        self.journal = journal
        self.photos = photos ?? PreviewPhotosLibrary.forLaunch
    }

    /// Entries whose local steps are done and whose Photos step isn't, oldest first. Reads only the
    /// journal, so Status can count them without asking for Photos access.
    func entries() -> [DeletionJournal.Entry] {
        journal.entries().filter { $0.localStepsDone && !$0.photosLeftBehind.isEmpty }
    }

    /// Each entry with the copies still in the library. A copy the Operator deleted in the Photos app
    /// isn't counted, and an entry with none left is removed. With access off nothing is counted or removed.
    func list() async -> Listing {
        let entries = entries()
        guard !entries.isEmpty else { return Listing() }
        guard await photos.authorize() else {
            return Listing(photosAccess: false, items: entries.map { Item(entry: $0, copies: $0.photosLeftBehind) })
        }
        var listing = Listing()
        for entry in entries {
            let copies = photos.existing(entry.photosLeftBehind)
            if copies.isEmpty {
                try? finish(entry)
            } else {
                listing.items.append(Item(entry: entry, copies: copies))
            }
        }
        return listing
    }

    /// **Delete from Photos**: retries the Photos step for one entry (iOS asks to confirm). Copies already
    /// gone count as done. Returns how many copies are left: 0 once the entry is removed. A decline keeps
    /// the entry with the copies still there.
    @discardableResult
    func deleteFromPhotos(_ id: UUID) async throws -> Int {
        guard await photos.authorize() else { throw LeftBehindError.noPhotosAccess }
        var entry = try entry(id)
        let copies = photos.existing(entry.photosLeftBehind)
        guard !copies.isEmpty else {
            try finish(entry)
            return 0
        }
        do {
            try await photos.delete(copies)
        } catch {
            let left = photos.existing(copies)
            guard !left.isEmpty else {
                try finish(entry)
                return 0
            }
            setCopies(left, in: &entry)
            try journal.save(entry)
            return left.count
        }
        try finish(entry)
        return 0
    }

    /// **Keep them**: the Operator keeps the copies. The entry goes; the library isn't touched.
    func keep(_ id: UUID) throws {
        try finish(entry(id))
    }

    private func entry(_ id: UUID) throws -> DeletionJournal.Entry {
        guard let entry = journal.entries().first(where: { $0.itemID == id }),
              entry.localStepsDone, !entry.photosLeftBehind.isEmpty else {
            throw LeftBehindError.notLeftBehind
        }
        return entry
    }

    /// Marks the Photos step done, which removes the entry (every other step already is).
    private func finish(_ entry: DeletionJournal.Entry) throws {
        var entry = entry
        guard let i = entry.steps.firstIndex(where: { $0.action.isPhotos && !$0.done }) else { return }
        try journal.markDone(&entry, step: i)
    }

    private func setCopies(_ ids: [String], in entry: inout DeletionJournal.Entry) {
        guard let i = entry.steps.firstIndex(where: { $0.action.isPhotos && !$0.done }) else { return }
        entry.steps[i].action = .photos(assetIDs: ids)
    }

    /// The Operator's name for what was deleted.
    static func title(forNoun noun: String) -> String { DeletionJournal.term(noun) }
}

/// An in-memory Photos library for screen previews and UI tests, so they never show the permission
/// alert. In a test sandbox `PhotoLibrary` saves here instead of the Photo Library.
@MainActor
final class PreviewPhotosLibrary: PhotosLibraryAccess {
    static let shared = PreviewPhotosLibrary()

    var library: [String] = []

    func authorize() async -> Bool { true }
    func existing(_ ids: [String]) -> [String] { ids.filter(library.contains) }
    func ids(createdFrom start: Date, to end: Date, videos: Bool) -> [String] { [] }
    func delete(_ ids: [String]) async throws { library.removeAll(where: ids.contains) }

    /// The Photos library of `-screen` previews and test-sandbox runs; the real one otherwise.
    static var forLaunch: any PhotosLibraryAccess {
        KioskLaunch.screen != nil || KioskLaunch.storage.isSandbox ? shared : LivePhotosLibrary()
    }

    /// Two deleted items whose Photos copies were left behind: a GIF with one copy and a Composite with three.
    static func seedSamples(in store: EventStore) {
        let journal = DeletionJournal(rootURL: store.rootURL)
        let event = "Events/\(store.event.id.uuidString)"
        let samples: [(noun: String, file: String, copies: [String], age: TimeInterval)] = [
            ("photo", "Composites/sample.jpg", ["preview-composite", "preview-shot-1", "preview-shot-2"], 50 * 60),
            ("GIF", "GIFs/sample.gif", ["preview-gif"], 12 * 60),
        ]
        for sample in samples {
            let entry = DeletionJournal.Entry(
                itemID: UUID(), eventID: store.event.id, noun: sample.noun, createdAt: Date().addingTimeInterval(-sample.age),
                steps: [
                    .init(action: .files(paths: ["\(event)/\(sample.file)"]), done: true),
                    .init(action: .shareRecords(fileName: (sample.file as NSString).lastPathComponent), done: true),
                    .init(action: .photosIndex(keys: []), done: true),
                    .init(action: .photos(assetIDs: sample.copies)),
                ],
                photosReported: true)
            try? journal.save(entry)
            shared.library += sample.copies
        }
    }
}

// MARK: - UI

/// Status → Photos items left behind: each finished deletion whose Photos copies are still in the library.
struct PhotosLeftBehindView: View {
    @Environment(EventStore.self) private var store

    @State private var listing: PhotosLeftBehind.Listing?
    @State private var working: UUID?
    @State private var notice: String?

    private var model: PhotosLeftBehind {
        PhotosLeftBehind(journal: DeletionJournal(rootURL: store.rootURL), photos: PreviewPhotosLibrary.forLaunch)
    }

    var body: some View {
        List {
            Section {
                Text("These were deleted from this device, but their copies in the Photos app weren't: the iOS confirmation was cancelled or declined, or the app closed before it finished. Delete from Photos asks iOS again. Keep them leaves the copies in the Photos app.")
                    .foregroundStyle(.secondary)
            }
            if let listing, !listing.photosAccess {
                Section {
                    Text("Photos access is off, so copies in the Photos app can't be found or deleted. Allow full Photos access for SnapSpot Booth in Settings, then try again.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("photosLeftBehindNoAccess")
                }
            }
            if let notice {
                Section { Text(notice).accessibilityIdentifier("photosLeftBehindNotice") }
            }
            if let listing {
                if listing.items.isEmpty {
                    ContentUnavailableView("Nothing left behind", systemImage: "checkmark.circle",
                                           description: Text("Every deletion finished in the Photos app too."))
                }
                ForEach(listing.items) { item in
                    Section { row(item, photosAccess: listing.photosAccess) }
                }
            } else {
                ProgressView("Finding the Photos copies…")
            }
        }
        .navigationTitle("Photos items left behind")
        .compactBackToBooth()
        .accessibilityIdentifier("screen.PhotosLeftBehind")
        .operatorIdleHold(working != nil)
        .task { await reload() }
    }

    @ViewBuilder
    private func row(_ item: PhotosLeftBehind.Item, photosAccess: Bool) -> some View {
        let count = item.copies.count
        VStack(alignment: .leading, spacing: 6) {
            Text(PhotosLeftBehind.title(forNoun: item.entry.noun)).font(.headline)
            Text(eventName(item.entry.eventID))
            Text("Deleted \(item.entry.createdAt.formatted(date: .abbreviated, time: .shortened))").font(.caption)
            if photosAccess {
                Label("\(count) cop\(count == 1 ? "y" : "ies") still in the Photos app", systemImage: "photo.on.rectangle")
                    .foregroundStyle(.orange)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("photosLeftBehindItem")
        HStack {
            Button("Delete from Photos", systemImage: "trash", role: .destructive) {
                Task { await deleteFromPhotos(item) }
            }
            .disabled(!photosAccess || working != nil)
            .accessibilityIdentifier("deleteLeftBehindFromPhotos")
            Spacer()
            Button("Keep them", systemImage: "hand.raised") { keep(item) }
                .disabled(working != nil)
                .accessibilityIdentifier("keepLeftBehind")
        }
        .buttonStyle(.borderless)
        .frame(minHeight: 44)
    }

    private func eventName(_ id: UUID) -> String {
        store.allEvents().first { $0.id == id }.map { "From \($0.name)" } ?? "From a deleted Event"
    }

    /// Recounts, and tells Status (which counts the entries) that the list changed.
    private func reload() async {
        listing = await model.list()
        store.contentRevision += 1
    }

    private func deleteFromPhotos(_ item: PhotosLeftBehind.Item) async {
        working = item.id
        defer { working = nil }
        do {
            let left = try await model.deleteFromPhotos(item.id)
            notice = left == 0
                ? "Deleted from the Photos app."
                : "Not deleted: \(left) cop\(left == 1 ? "y is" : "ies are") still in the Photos app."
        } catch {
            notice = error.localizedDescription
        }
        await reload()
    }

    private func keep(_ item: PhotosLeftBehind.Item) {
        do {
            try model.keep(item.id)
            notice = "Kept in the Photos app."
        } catch {
            notice = error.localizedDescription
        }
        Task { await reload() }
    }
}
