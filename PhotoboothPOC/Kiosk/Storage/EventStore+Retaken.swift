import Foundation

/// Retaken Composites: the Composite a Retake rejected stays in the Event's
/// Composites folder, flagged `retaken`, instead of being deleted. `composites()` leaves it out unless
/// asked, so the export, the Party Reel, guest screens and the Remote never see it; the Gallery's
/// Retaken filter does. Delete everywhere and the deletion journal treat it like any Composite.
extension EventStore {
    /// Flags `composite`, Review's Composite in the current Event, as a Retaken Composite. An ordinary
    /// Event rewrites its metadata; a Protected Event seals it again from `jpeg` with the flag in its
    /// header (the public key is enough) and drops its in-memory copy, since the Session never
    /// prints it. Returns nil, changing nothing, when it isn't a saved Composite of the Event (a Recovery
    /// copy or a Test Session's); throws when the flag can't be written, leaving the item as it was.
    func markRetaken(_ composite: Composite, jpeg: Data) throws -> Composite? {
        guard !composite.isTest else { return nil }
        var kept = composite
        kept.retaken = true
        let fm = FileManager.default
        if event.isProtected {
            guard let sealed = sealedFileURL(id: composite.id),
                  StoragePath.components(sealed.deletingLastPathComponent()) == StoragePath.components(compositesDirectory) else { return nil }
            guard let vault else { throw ProtectedEventError.vaultMissing }
            // The header names the item's place in the Event, as `sealItem` wrote it, not the scratch copy.
            kept.fileURL = compositesDirectory.appendingPathComponent("\(composite.id.uuidString).jpg")
            let header = try JSONEncoder().encode(SealedItemHeader(payload: .composite(kept)))
            try SealedFile.seal(header: header, body: jpeg, to: sealed, publicKey: vault.sealingKey)
            SealedMediaCache.shared.remove(sealed)
            // An unlocked cache that already decrypted it decrypts it again, flagged.
            removeUnlockedCopy(id: composite.id)
            syncUnlockedCache()
            kept.fileURL = composite.fileURL
        } else {
            let dir = composite.fileURL.deletingLastPathComponent()
            guard StoragePath.components(dir) == StoragePath.components(compositesDirectory),
                  fm.fileExists(atPath: composite.fileURL.path) else { return nil }
            try JSONEncoder().encode(kept).write(to: dir.appendingPathComponent("\(composite.id.uuidString).json"), options: .atomic)
        }
        contentRevision += 1
        return kept
    }
}
