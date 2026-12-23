import AVFoundation
import Foundation

/// What the Operator decided for an Event's party reel, remembered so a re-render starts from it.
struct ReelSettings: Codable, Equatable, Sendable {
    /// Composites, GIFs and Guestbook Messages taken out of the reel. Excluded rather than included,
    /// so anything recorded later is in by default.
    var excluded: Set<UUID> = []
    /// The soundtrack, in play order.
    var songs: [ReelSong] = []
}

/// Reads and writes an Event's `ReelSettings` and keeps the soundtrack files.
///
///     <event folder>/Reel/reel.json         exclusions and the song list
///     <event folder>/Reel/Music/<id>.<ext>  a copy of each chosen song
///
/// The songs are copied (not bookmarked) so they survive Files changes. They can be large, so
/// `EventStore.exportArchive` leaves the `Reel` folder out of the export.
struct ReelSettingsStore {
    let eventDirectory: URL

    private var folder: URL { eventDirectory.appendingPathComponent("Reel", isDirectory: true) }
    private var musicFolder: URL { folder.appendingPathComponent("Music", isDirectory: true) }
    private var settingsFile: URL { folder.appendingPathComponent("reel.json") }

    func load() -> ReelSettings {
        guard let data = try? Data(contentsOf: settingsFile),
              var settings = try? JSONDecoder().decode(ReelSettings.self, from: data) else { return ReelSettings() }
        // A song whose file has gone is dropped rather than failing the render later.
        settings.songs.removeAll { !FileManager.default.fileExists(atPath: url(for: $0).path) }
        return settings
    }

    func save(_ settings: ReelSettings) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(settings).write(to: settingsFile, options: .atomic)
        } catch {
            // Not being able to remember the choices must not stop the reel being made.
        }
    }

    func url(for song: ReelSong) -> URL { musicFolder.appendingPathComponent(song.fileName) }

    /// Copies an audio file (a security-scoped URL from Files) into the Event and measures it.
    func addSong(from source: URL) async throws -> ReelSong {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try FileManager.default.createDirectory(at: musicFolder, withIntermediateDirectories: true)
        let id = UUID()
        let ext = source.pathExtension.isEmpty ? "m4a" : source.pathExtension.lowercased()
        let name = "\(id.uuidString).\(ext)"
        let copy = musicFolder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: source, to: copy)
        let asset = AVURLAsset(url: copy)
        guard let length = try? await asset.load(.duration).seconds, length.isFinite, length > 0,
              (try? await asset.loadTracks(withMediaType: .audio))?.isEmpty == false else {
            try? FileManager.default.removeItem(at: copy)
            throw CocoaError(.fileReadCorruptFile)
        }
        return ReelSong(id: id, title: source.deletingPathExtension().lastPathComponent, fileName: name, duration: length)
    }

    func removeFile(of song: ReelSong) {
        try? FileManager.default.removeItem(at: url(for: song))
    }
}
