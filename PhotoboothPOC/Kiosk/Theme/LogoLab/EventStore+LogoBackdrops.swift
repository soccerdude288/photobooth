import Foundation

/// The Logo lab's kept backdrops on disk:
///
///     Events/<id>/logo-backdrops/<kind>-<digest>.jpg    kind: photo (From Photos) or venue (test shot)
///
/// Downscaled JPEGs the Operator chose: Event setup, like the logo, so they stay readable on a
/// Protected Event and go when the Event's folder is deleted. Guest Shots are never written here.
extension EventStore {
    static let logoBackdropsFolder = "logo-backdrops"

    /// The current Event's `logo-backdrops/` folder (not created until something is kept).
    var logoBackdropsDirectory: URL {
        eventDirectory.appendingPathComponent(Self.logoBackdropsFolder, isDirectory: true)
    }

    struct KeptLogoBackdropFile: Equatable {
        let url: URL
        let kind: KeptLogoBackdropKind
        let digest: String
        let addedAt: Date
    }

    /// The kept backdrop files of the current Event, newest first.
    func keptLogoBackdropFiles() -> [KeptLogoBackdropFile] {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: logoBackdropsDirectory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        let files: [KeptLogoBackdropFile] = urls.compactMap { url in
            guard url.pathExtension == "jpg" else { return nil }
            let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-", maxSplits: 1)
            guard parts.count == 2, let kind = KeptLogoBackdropKind(rawValue: String(parts[0])) else { return nil }
            let added = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return KeptLogoBackdropFile(url: url, kind: kind, digest: String(parts[1]), addedAt: added)
        }
        return files.sorted { ($0.addedAt, $0.digest) > ($1.addedAt, $1.digest) }
    }

    func writeKeptLogoBackdrop(_ jpeg: Data, digest: String, kind: KeptLogoBackdropKind) throws {
        try FileManager.default.createDirectory(at: logoBackdropsDirectory, withIntermediateDirectories: true)
        try jpeg.write(to: logoBackdropsDirectory.appendingPathComponent("\(kind.rawValue)-\(digest).jpg"), options: .atomic)
    }

    /// Removes the kept backdrop with `digest`, whatever its kind. Nothing to remove is not an error.
    func removeKeptLogoBackdrop(digest: String) throws {
        for file in keptLogoBackdropFiles() where file.digest == digest {
            try FileManager.default.removeItem(at: file.url)
        }
    }
}
