import CryptoKit
import Foundation

/// Original Shots: each accepted Photo Session's Shots, kept beside its Composite at the Event's
/// `originalsSize`. On disk under the Event's folder:
///
///     Originals/<composite id>/<id>.jpg     + <id>.json (OriginalShot metadata)
///     Originals/<composite id>/<id>.sealed  a Protected Event's, metadata included
///
/// An unlock doesn't decrypt them all (an Event can hold gigabytes); `originals(for:)` decrypts one
/// Composite's into the unlocked cache when asked.
extension EventStore {
    /// Saves `shots`, in order, as the Original Shots of `composite` in `event` (the current Event
    /// by default) at its `originalsSize`. Resizing, sealing and writing run off the main actor,
    /// one Shot at a time. A Shot that can't be saved goes to Recovery; nothing throws. A Test
    /// Session's Composite gets none.
    @discardableResult
    func saveOriginals(_ shots: [Shot], for composite: Composite, in event: Event? = nil) async -> [OriginalShot] {
        let event = event ?? self.event
        guard !composite.isTest, !shots.isEmpty else { return [] }
        let size = event.originalsSize
        let directory = directory(forEvent: event.id).appendingPathComponent(OriginalShot.folder(for: composite.id), isDirectory: true)
        let key: Curve25519.KeyAgreement.PublicKey?
        do { key = try sealingKey(for: event) } catch {
            reportSaveFailure(error, operation: "the Original Shots", event: event)
            return []
        }
        var saved: [OriginalShot] = []
        for (index, shot) in shots.enumerated() {
            let id = UUID()
            var original = OriginalShot(id: id, compositeID: composite.id, position: index + 1, takenAt: shot.takenAt,
                                        cardFilename: shot.cardFilename, size: size,
                                        fileURL: directory.appendingPathComponent("\(id.uuidString).jpg"), focus: shot.focus)
            let camera = shot.imageData
            // A Shot that won't resize (never seen from the Main Camera) is kept as the camera's file.
            let data: Data
            if let resized = await Task.detached(priority: .utility, operation: { try? size.encode(camera) }).value {
                data = resized
            } else {
                data = camera
                original = original.resized(to: .full)
            }
            let item = original
            let written = await Task.detached(priority: .utility) {
                Result { try Self.writeOriginal(item, data: data, sealingKey: key) }
            }.value
            switch written {
            case .success: saved.append(item)
            case .failure(let error): rescueOriginal(item, data: data, event: event, error: error)
            }
        }
        return saved
    }

    /// One Original Shot into its Event folder: `<id>.jpg` + `<id>.json`, or one `<id>.sealed`.
    nonisolated static func writeOriginal(_ original: OriginalShot, data: Data,
                                          sealingKey: Curve25519.KeyAgreement.PublicKey?) throws {
        let fm = FileManager.default
        let directory = original.fileURL.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if let sealingKey {
            let header = try JSONEncoder().encode(SealedItemHeader(payload: .original(original)))
            try SealedFile.seal(header: header, body: data,
                                to: directory.appendingPathComponent("\(original.id.uuidString).\(SealedFile.fileExtension)"),
                                publicKey: sealingKey)
            return
        }
        try data.write(to: original.fileURL, options: .atomic)
        do {
            try JSONEncoder().encode(original).write(to: directory.appendingPathComponent("\(original.id.uuidString).json"),
                                                     options: .atomic)
        } catch {
            // A failed metadata write must not leave an unlisted file behind.
            try? fm.removeItem(at: original.fileURL)
            throw error
        }
    }

    private func rescueOriginal(_ original: OriginalShot, data: Data, event: Event, error: Error) {
        do {
            let rescued = try recovery.rescue(.original(original), event: event, reason: error.localizedDescription, data: data,
                                              sealingKey: try sealingKey(for: event))
            reportSaveFailure(error, operation: "Original Shot \(original.position); recovery copy at \(rescued.fileURL.path)", event: event)
        } catch let rescueError {
            reportSaveFailure(error, operation: "Original Shot \(original.position)", event: event)
            reportSaveFailure(rescueError, operation: "Original Shot \(original.position)'s recovery copy", event: event)
        }
        contentRevision += 1
    }

    /// `composite`'s Original Shots in the current Event, in Shot order. A Protected Event's come
    /// from the unlocked cache (decrypted now if need be), and none while it is locked.
    func originals(for composite: Composite) -> [OriginalShot] {
        originalsLocation(forComposite: composite.id).map(Self.loadOriginals) ?? []
    }

    /// Where one Composite's Original Shots are read from, so they can be read off the main actor.
    struct OriginalsLocation: Sendable {
        /// `Originals/<composite id>`.
        let folder: String
        /// That folder in the Event's folder.
        let directory: URL
        /// A Protected Event's unlocked cache and key; nil for an ordinary Event.
        let unlocked: (cache: URL, vault: UnlockedVault)?

        /// The folder decrypted copies go to; nil for an ordinary Event.
        var openedDirectory: URL? { unlocked.map { $0.cache.appendingPathComponent(folder, isDirectory: true) } }
    }

    /// Nil for a locked Protected Event.
    func originalsLocation(forComposite id: UUID) -> OriginalsLocation? {
        let folder = OriginalShot.folder(for: id)
        let directory = eventDirectory.appendingPathComponent(folder, isDirectory: true)
        guard event.isProtected else { return OriginalsLocation(folder: folder, directory: directory, unlocked: nil) }
        guard vaultState == .unlocked, let unlockedVault else { return nil }
        return OriginalsLocation(folder: folder, directory: directory, unlocked: (unlockedCacheURL, unlockedVault))
    }

    /// `originals(for:)`'s work: one Composite's Original Shots in Shot order, decrypting a Protected
    /// Event's into its unlocked cache if need be.
    nonisolated static func loadOriginals(_ location: OriginalsLocation) -> [OriginalShot] {
        let fm = FileManager.default
        let folder = location.folder
        let directory = location.directory
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        var found: [OriginalShot] = []
        if let (cache, unlockedVault) = location.unlocked {
            for url in files where url.pathExtension == SealedFile.fileExtension {
                let opened = cache.appendingPathComponent(folder, isDirectory: true)
                    .appendingPathComponent(url.deletingPathExtension().lastPathComponent)
                if let data = try? Data(contentsOf: opened.appendingPathExtension("json")),
                   let original = try? decoder.decode(OriginalShot.self, from: data),
                   fm.fileExists(atPath: original.fileURL.path) {
                    found.append(original)
                } else if case .success(.original(let original)) = Self.decrypt(url, with: unlockedVault, into: cache) {
                    found.append(original)
                }
            }
        } else {
            for url in files where url.pathExtension == "json" {
                guard let data = try? Data(contentsOf: url), var original = try? decoder.decode(OriginalShot.self, from: data) else { continue }
                original.fileURL = directory.appendingPathComponent(original.fileURL.lastPathComponent)
                guard fm.fileExists(atPath: original.fileURL.path) else { continue }
                found.append(original)
            }
        }
        return found.sorted { $0.position < $1.position }
    }

    /// Removes the Original Shots of Composite `id` in `event` (the current Event by default): files,
    /// or sealed files and their unlocked copies. For Delete everywhere and Delete originals; nothing
    /// to remove is not an error. Both callers are journaled and report a failure themselves.
    func deleteOriginals(forComposite id: UUID, in event: Event? = nil) throws {
        let event = event ?? self.event
        let fm = FileManager.default
        let folder = OriginalShot.folder(for: id)
        let directory = directory(forEvent: event.id).appendingPathComponent(folder, isDirectory: true)
        // The unlocked copy goes first, so a failure never leaves one without its sealed file. Only the
        // current Event has one.
        let opened = event.id == self.event.id ? [unlockedCacheURL.appendingPathComponent(folder, isDirectory: true)] : []
        for url in opened + [directory] where fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
        contentRevision += 1
    }

    /// The deletion journal's replay of a Composite's Original Shots: its `Originals/<id>/`
    /// folder in any Event, sealed or not, without a key. A folder already gone, or its Event with it,
    /// counts as done. The unlocked copy lives outside the root, and launch wipes it.
    nonisolated static func removeOriginalShots(forComposite id: UUID, inEventDirectory directory: URL) throws {
        let folder = directory.appendingPathComponent(OriginalShot.folder(for: id), isDirectory: true)
        do {
            try FileManager.default.removeItem(at: folder)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
        }
    }

    /// The Composites an Event has Original Shots folders for, deleted Composites' leftovers included.
    func originalsCompositeIDs(forEvent id: UUID) -> [UUID] {
        let originals = directory(forEvent: id).appendingPathComponent("Originals", isDirectory: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: originals, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { UUID(uuidString: $0.lastPathComponent) }.sorted { $0.uuidString < $1.uuidString }
    }

    /// The Photos-index keys of an Event's plain Original Shots (the digests their Photos copies were
    /// recorded under). Reads every file, so it runs off the main actor. Sealed ones never went to Photos.
    nonisolated static func originalsPhotosKeys(inEventDirectory directory: URL) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let originals = directory.appendingPathComponent("Originals", isDirectory: true)
            var keys: [String] = []
            for folder in (try? fm.contentsOfDirectory(at: originals, includingPropertiesForKeys: nil)) ?? [] {
                for url in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                where url.pathExtension == "jpg" {
                    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { continue }
                    let key = PhotoLibraryIndex.digest(data)
                    if !keys.contains(key) { keys.append(key) }
                }
            }
            return keys
        }.value
    }

    /// Bytes an Event's Original Shots take on this device.
    func originalsSize(forEvent id: UUID) -> Int64 {
        Self.sizeOnDisk(of: directory(forEvent: id).appendingPathComponent("Originals", isDirectory: true), fileManager: .default)
    }
}

private extension OriginalShot {
    func resized(to size: OriginalsSize) -> OriginalShot {
        OriginalShot(id: id, compositeID: compositeID, position: position, takenAt: takenAt, cardFilename: cardFilename,
                     size: size, fileURL: fileURL, focus: focus)
    }
}
