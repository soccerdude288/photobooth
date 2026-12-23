import Foundation
import ImageIO
import UIKit

/// The current Event's Original Shots for the collage builder: grouped by Session, thumbnails, and
/// the JPEG bytes for the renderer. A Protected Event's are read only while it is unlocked, one
/// Composite at a time (`loadOriginals`, as `originals(for:)` does), and nothing new is written in
/// the clear: thumbnails stay in memory and are dropped on lock.
extension EventStore {
    /// One group per Session of the current Event that has Original Shots, newest first, its Shots
    /// in position order. Which Composites have them comes from the `Originals/` folder listing, so
    /// leftover folders of deleted Composites, Test Sessions and collages are never read. Reading
    /// (and on a Protected Event decrypting) runs off the main actor.
    func originalShotGroups() async -> OriginalShotCatalog {
        let event = self.event
        if event.isProtected, vaultState != .unlocked { return .locked }
        let kept = Set(originalsCompositeIDs(forEvent: event.id))
        let composites = composites().filter { kept.contains($0.id) }.sorted { $0.createdAt > $1.createdAt }
        var groups: [OriginalShotGroup] = []
        for composite in composites {
            guard let location = originalsLocation(forComposite: composite.id) else { return .locked }
            let shots = await Task.detached(priority: .userInitiated) { Self.loadOriginals(location) }.value
            // Locked or switched meanwhile: what was just decrypted must not outlive the lock.
            guard self.event.id == event.id, !event.isProtected || vaultState == .unlocked else {
                if let opened = location.openedDirectory { try? FileManager.default.removeItem(at: opened) }
                if self.event.isProtected, vaultState != .unlocked { return .locked }
                return await originalShotGroups()
            }
            if !shots.isEmpty { groups.append(OriginalShotGroup(composite: composite, shots: shots)) }
        }
        if groups.isEmpty { return .empty(event.keepOriginals ? .noneYet : .keepOriginalsOff) }
        return .groups(groups)
    }

    /// A small image of `shot`, its long edge at most `maxPixel`, upright. Decoded off the main
    /// actor at reduced size (a Full original is never decoded whole) and kept among the last few
    /// in memory. Nil while the Event is locked or once the Shot is gone.
    func originalShotThumbnail(_ shot: OriginalShot, maxPixel: Int = 400) async -> UIImage? {
        guard let location = originalsLocation(forComposite: shot.compositeID) else { return nil }
        if let cached = originalShotThumbnails.image(for: shot.id, maxPixel: maxPixel) { return cached }
        let image = await Task.detached(priority: .userInitiated) {
            Self.readOriginal(shot, at: location).flatMap { Self.thumbnail(of: $0, maxPixel: maxPixel) }
        }.value
        // Locked meanwhile: don't keep it.
        guard let image, originalsLocation(forComposite: shot.compositeID) != nil else { return nil }
        let thumbnail = UIImage(cgImage: image)
        originalShotThumbnails.insert(thumbnail, for: shot.id, maxPixel: maxPixel)
        return thumbnail
    }

    /// `shot`'s JPEG bytes, for the renderer, read off the main actor. On a Protected Event they come
    /// from the unlocked cache, or are decrypted again in memory if a lock has emptied it since.
    func originalShotData(_ shot: OriginalShot) async throws -> Data {
        guard let location = originalsLocation(forComposite: shot.compositeID) else { throw OriginalShotReadError.locked }
        let data = await Task.detached(priority: .userInitiated) { Self.readOriginal(shot, at: location) }.value
        guard originalsLocation(forComposite: shot.compositeID) != nil else { throw OriginalShotReadError.locked }
        guard let data else { throw OriginalShotReadError.missing }
        return data
    }

    /// The Shot's bytes from its folder, or a Protected Event's unlocked copy, or its sealed file
    /// opened in memory (never written out).
    nonisolated static func readOriginal(_ shot: OriginalShot, at location: OriginalsLocation) -> Data? {
        let name = shot.fileURL.lastPathComponent
        guard let (_, vault) = location.unlocked, let opened = location.openedDirectory else {
            return try? Data(contentsOf: location.directory.appendingPathComponent(name), options: .mappedIfSafe)
        }
        if let data = try? Data(contentsOf: opened.appendingPathComponent(name), options: .mappedIfSafe) { return data }
        let sealed = location.directory.appendingPathComponent("\(shot.id.uuidString).\(SealedFile.fileExtension)")
        return try? vault.open(sealed).body
    }

    /// `jpeg` scaled to `maxPixel` on its long edge, its EXIF orientation applied. From the full
    /// image, not the camera's tiny embedded preview; ImageIO decodes it subsampled.
    nonisolated static func thumbnail(of jpeg: Data, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
