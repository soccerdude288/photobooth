import Foundation

extension EventStore {
    enum DuplicateEventError: Error, LocalizedError, Equatable {
        case eventNotFound
        case eventPendingDeletion

        var errorDescription: String? {
            switch self {
            case .eventNotFound:
                return "That Event is no longer on this device."
            case .eventPendingDeletion:
                return "That Event is being deleted and can't be duplicated."
            }
        }
    }

    /// Duplicates an existing Event's setup (settings, Overlay, logo, Logo lab backdrops and Party
    /// Reel soundtrack) into a new ordinary Event with an empty Gallery, and makes the copy current.
    ///
    /// Never copies Composites, GIFs, Guestbook Messages, Original Shots, Test Sessions, guest email
    /// requests, the Event log, Party Reel exclusions or a Protected Event's vault.
    @discardableResult
    func duplicateEvent(id sourceID: UUID, named name: String) throws -> Event {
        try performDuplicate(from: sourceID, named: name, vault: nil)
    }

    /// Duplicates an existing Event's setup into a new Protected Event with a fresh vault and
    /// one-time recovery key, makes it current (locked), and returns both.
    func duplicateProtectedEvent(id sourceID: UUID, named name: String, password: String) async throws -> (event: Event, recoveryKey: String) {
        // Check the source before spending time on PBKDF2.
        _ = try loadSourceForDuplicate(id: sourceID)
        let iterations = vaultIterations
        let (vault, recoveryKey) = try await Task.detached {
            try EventVault.create(password: password, iterations: iterations)
        }.value
        let created = try performDuplicate(from: sourceID, named: name, vault: vault)
        return (created, recoveryKey)
    }

    private func loadSourceForDuplicate(id sourceID: UUID) throws -> Event {
        guard !DeletionJournal(rootURL: rootURL).blocksDeletion(ofItem: DeletionJournal.eventEntryID(sourceID)) else {
            throw DuplicateEventError.eventPendingDeletion
        }
        if sourceID == event.id { return event }
        guard let loaded = Self.loadEvent(at: Self.eventDirectory(root: rootURL, id: sourceID)) else {
            throw DuplicateEventError.eventNotFound
        }
        return loaded
    }

    private func performDuplicate(from sourceID: UUID, named name: String, vault: EventVault?) throws -> Event {
        let source = try loadSourceForDuplicate(id: sourceID)
        let fm = FileManager.default
        let sourceDir = directory(forEvent: source.id)

        var copy = source
        copy.id = UUID()
        copy.name = name
        copy.createdAt = Date()
        copy.isProtected = vault != nil
        copy.layoutCycleRound = ShuffledRound()
        copy.enforceProtection()

        let destinationDir = directory(forEvent: copy.id)
        try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        do {
            // 1. Overlay
            if let overlayName = copy.overlayFileName {
                if Self.isSafeSingleFileName(overlayName) {
                    let sourceOverlay = sourceDir.appendingPathComponent(overlayName)
                    if fm.fileExists(atPath: sourceOverlay.path) {
                        try fm.copyItem(at: sourceOverlay, to: destinationDir.appendingPathComponent(overlayName))
                    } else {
                        copy.overlayFileName = nil
                    }
                } else {
                    copy.overlayFileName = nil
                }
            }

            // 2. Host logo and cached variants (migrating legacy logo.png to logo-original.png in the copy)
            try copyLogoFiles(from: sourceDir, to: destinationDir, fileManager: fm)

            // 3. Logo lab backdrops
            let sourceBackdrops = sourceDir.appendingPathComponent(Self.logoBackdropsFolder, isDirectory: true)
            if fm.fileExists(atPath: sourceBackdrops.path) {
                try fm.copyItem(at: sourceBackdrops, to: destinationDir.appendingPathComponent(Self.logoBackdropsFolder, isDirectory: true))
            }

            // 4. Party Reel soundtrack (songs only, never gallery exclusions)
            try copyReelSoundtrack(from: sourceDir, to: destinationDir, fileManager: fm)

            // 5. Fresh vault for a Protected duplicate (never copy the source Event's vault)
            if let vault {
                try vault.write(toEventDirectory: destinationDir)
            }
        } catch {
            try? fm.removeItem(at: destinationDir)
            throw error
        }

        event = copy
        contentRevision += 1
        return copy
    }

    private func copyLogoFiles(from sourceDir: URL, to destinationDir: URL, fileManager fm: FileManager) throws {
        let names = (try? fm.contentsOfDirectory(atPath: sourceDir.path)) ?? []
        let hasModernOriginal = names.contains(Self.logoOriginalFileName)
        for name in names where Self.isLogoFile(name) {
            let sourceURL = sourceDir.appendingPathComponent(name)
            if name == Self.legacyLogoFileName {
                if !hasModernOriginal {
                    try fm.copyItem(at: sourceURL, to: destinationDir.appendingPathComponent(Self.logoOriginalFileName))
                }
            } else {
                try fm.copyItem(at: sourceURL, to: destinationDir.appendingPathComponent(name))
            }
        }
    }

    private func copyReelSoundtrack(from sourceDir: URL, to destinationDir: URL, fileManager fm: FileManager) throws {
        let sourceReel = ReelSettingsStore(eventDirectory: sourceDir)
        let settings = sourceReel.load()
        guard !settings.songs.isEmpty else { return }
        let destMusicDir = destinationDir.appendingPathComponent("Reel", isDirectory: true)
            .appendingPathComponent("Music", isDirectory: true)
        try fm.createDirectory(at: destMusicDir, withIntermediateDirectories: true)
        var copiedSongs: [ReelSong] = []
        for song in settings.songs {
            guard Self.isSafeSingleFileName(song.fileName) else { continue }
            let src = sourceReel.url(for: song)
            guard fm.fileExists(atPath: src.path) else { continue }
            try fm.copyItem(at: src, to: destMusicDir.appendingPathComponent(song.fileName))
            copiedSongs.append(song)
        }
        if !copiedSongs.isEmpty {
            let destReel = ReelSettingsStore(eventDirectory: destinationDir)
            destReel.save(ReelSettings(excluded: [], songs: copiedSongs))
        }
    }

    private static func isSafeSingleFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\")
    }
}
