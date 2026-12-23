import Foundation
import Observation
import UIKit

/// The Operator's saved Layouts, shared by every Event. Layout on disk:
///
///     <root>/Layouts/<id>.json         one Layout
///     <root>/Layouts/Images/<name>     background and sticker images the Layouts use
///
/// Built-ins are not stored; `all` lists them first.
///
/// Images no saved Layout uses are deleted on every save and delete, and at launch. While an editor
/// is open (`beginEditing()`), images imported since it opened are held: another save (Design with
/// AI's Save to Mine, inside the builder) never deletes them. When the last editor closes, the hold
/// ends and its unsaved leftovers are cleaned up.
@Observable
@MainActor
final class LayoutStore {
    enum ImageKind {
        case background
        case sticker

        fileprivate var maxDimension: CGFloat { self == .background ? 2400 : 1200 }
    }

    enum StoreError: Error, LocalizedError {
        case notAnImage

        var errorDescription: String? { "That file isn't an image the booth can use." }
    }

    @ObservationIgnored let directory: URL
    @ObservationIgnored private let fileManager = FileManager.default

    private(set) var saved: [Layout] = []
    /// Bumped on every save or delete so thumbnails know to redraw.
    private(set) var revision = 0
    /// Open editors, and the images imported while any was open (see `beginEditing()`).
    @ObservationIgnored private var openSessions: Set<UUID> = []
    @ObservationIgnored private var heldImages: Set<String> = []

    var imagesDirectory: URL { directory.appendingPathComponent("Images", isDirectory: true) }
    var images: LayoutImages { LayoutImages(directory: imagesDirectory) }
    var all: [Layout] { BuiltInLayouts.all + saved }

    /// - Parameter rootURL: the kiosk root (`EventStore.rootURL`); Layouts live in its `Layouts` folder.
    init(rootURL: URL = EventStore.defaultRootURL) {
        directory = rootURL.appendingPathComponent("Layouts", isDirectory: true)
        load()
        // Leftovers of an editor that never closed (the app was killed with the builder open).
        removeUnusedImages()
    }

    func layout(id: String) -> Layout? {
        BuiltInLayouts.layout(id: id) ?? saved.first { $0.id == id }
    }

    /// The Layout with `id`, or the built-in `fallbackID` when it was deleted or never existed.
    func resolve(id: String, fallbackID: String) -> Layout {
        layout(id: id) ?? BuiltInLayouts.layout(id: fallbackID) ?? BuiltInLayouts.heroAndTwo
    }

    // MARK: Library

    /// Saves `layout` as one of the Operator's own (built-ins are never overwritten).
    func save(_ layout: Layout) throws {
        var layout = layout
        if layout.isBuiltIn || BuiltInLayouts.layout(id: layout.id) != nil {
            layout = layout.copy()
        }
        layout.isBuiltIn = false
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(layout)
        try data.write(to: fileURL(for: layout.id), options: .atomic)
        if let index = saved.firstIndex(where: { $0.id == layout.id }) {
            saved[index] = layout
        } else {
            saved.append(layout)
            sortSaved()
        }
        revision += 1
        removeUnusedImages()
    }

    @discardableResult
    func duplicate(_ layout: Layout) throws -> Layout {
        let copy = layout.copy(named: "\(layout.name) copy")
        try save(copy)
        return copy
    }

    func delete(id: String) {
        guard saved.contains(where: { $0.id == id }) else { return }
        try? fileManager.removeItem(at: fileURL(for: id))
        saved.removeAll { $0.id == id }
        revision += 1
        removeUnusedImages()
    }

    // MARK: Images

    /// Decodes `data`, normalises its orientation, shrinks it to a sensible size and stores it.
    /// Stickers keep transparency (PNG); backgrounds are JPEG. Returns the stored file name.
    func importImage(data: Data, kind: ImageKind) throws -> String {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { throw StoreError.notAnImage }
        let longest = max(image.size.width, image.size.height)
        let factor = min(1, kind.maxDimension / longest)
        let size = CGSize(width: (image.size.width * factor).rounded(), height: (image.size.height * factor).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = kind == .background
        let normalized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        let name = UUID().uuidString + (kind == .background ? ".jpg" : ".png")
        guard let encoded = kind == .background ? normalized.jpegData(compressionQuality: 0.9) : normalized.pngData() else {
            throw StoreError.notAnImage
        }
        try fileManager.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
        try encoded.write(to: imagesDirectory.appendingPathComponent(name), options: .atomic)
        if !openSessions.isEmpty { heldImages.insert(name) }
        return name
    }

    // MARK: Editing sessions

    /// An open editor's hold on the images imported while it is open. Ends on `end()` or when it is
    /// released, whichever comes first.
    @MainActor
    final class EditingSession {
        private weak var store: LayoutStore?
        private let id = UUID()
        private var isOpen = true

        fileprivate init(store: LayoutStore) {
            self.store = store
            store.openSessions.insert(id)
        }

        /// Ends the hold. When no other editor is open, images no saved Layout uses are deleted.
        func end() {
            guard isOpen else { return }
            isOpen = false
            store?.endSession(id)
        }

        isolated deinit { end() }
    }

    /// Opens an editing session: until it ends, images imported through this store (by the builder, or
    /// by Design with AI's Use this) are never deleted by a save. One session covers the builder and
    /// everything opened on top of it. It holds every import rather than the names the editor shows,
    /// so the editor's undo history and art the chat kept but no Layout uses yet are covered too.
    func beginEditing() -> EditingSession {
        EditingSession(store: self)
    }

    private func endSession(_ id: UUID) {
        openSessions.remove(id)
        guard openSessions.isEmpty else { return }
        heldImages = []
        removeUnusedImages()
    }

    /// Pixel size of a stored image, for sizing a new sticker.
    func imageSize(named name: String) -> CGSize? {
        images.image(named: name)?.size
    }

    // MARK: Disk

    private func fileURL(for id: String) -> URL { directory.appendingPathComponent("\(id).json") }

    private func load() {
        let files = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        saved = files.filter { $0.pathExtension == "json" }.compactMap { url in
            guard var layout = (try? Data(contentsOf: url)).flatMap({ try? JSONDecoder().decode(Layout.self, from: $0) }) else { return nil }
            layout.isBuiltIn = false
            return layout
        }
        sortSaved()
    }

    private func sortSaved() {
        saved.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Deletes stored images no saved Layout references any more, except those an open editor holds.
    private func removeUnusedImages() {
        var used = heldImages
        for layout in saved {
            if let name = layout.background.imageFileName { used.insert(name) }
            layout.stickers.forEach { used.insert($0.imageFileName) }
        }
        let files = (try? fileManager.contentsOfDirectory(at: imagesDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in files where !used.contains(file.lastPathComponent) {
            try? fileManager.removeItem(at: file)
        }
    }
}
