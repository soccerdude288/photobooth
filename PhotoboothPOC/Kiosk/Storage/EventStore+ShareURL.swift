import Foundation

/// A Composite's share page: once Review's upload succeeds, its address is kept in
/// the Composite's metadata, so the Remote's Gallery can show the QR code and share the link later.
extension EventStore {
    /// Writes `url` into `composite`'s metadata and returns the updated Composite. Nil, changing
    /// nothing, when it isn't a saved Composite of the current Event or a Test Session (a Recovery copy,
    /// a scratch copy, a Protected Event's sealed one: those never upload); throws when the metadata
    /// can't be written.
    func recordShareURL(_ url: URL, for composite: Composite) throws -> Composite? {
        guard !event.isProtected else { return nil }
        let dir = composite.fileURL.deletingLastPathComponent()
        let folders = [compositesDirectory, testSessionsDirectory].map { StoragePath.components($0) }
        guard folders.contains(StoragePath.components(dir)),
              FileManager.default.fileExists(atPath: composite.fileURL.path) else { return nil }
        var updated = composite
        updated.shareURL = url
        try JSONEncoder().encode(updated).write(to: dir.appendingPathComponent("\(composite.id.uuidString).json"), options: .atomic)
        contentRevision += 1
        return updated
    }
}
