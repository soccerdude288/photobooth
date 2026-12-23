import CoreGraphics
import Foundation
import ImageIO

/// One photo the Logo lab previews and scores the logo against, already downscaled
/// (`LogoBackdrops.maxPixel` on its long edge).
struct LogoBackdrop: Identifiable, Equatable {
    enum Source: Equatable {
        /// One of this Event's Original Shots.
        case eventShot(UUID)
        /// A photo the Operator picked from Photos, kept in the Event's `logo-backdrops/`.
        case fromPhotos
        /// A photo from the booth camera's Test shot, kept like a pick.
        case venueTestShot
        /// A built-in hard case, drawn in code.
        case sample(LogoBackdropSample)
    }

    /// Stable across loads: `shot-<uuid>`, `kept-<digest>` (a pick and a test shot of the same bytes
    /// are one backdrop) or `sample-<name>`. Combining sources de-duplicates on it.
    let id: String
    let source: Source
    /// Plain words for the strip ("Dark bookcase", "From Photos").
    let name: String
    let image: CGImage

    /// Picked and test-shot backdrops: the Operator can remove these (and only these).
    var isRemovable: Bool {
        switch source {
        case .fromPhotos, .venueTestShot: true
        case .eventShot, .sample: false
        }
    }

    static func == (lhs: LogoBackdrop, rhs: LogoBackdrop) -> Bool { lhs.id == rhs.id && lhs.source == rhs.source }
}

enum LogoBackdropError: LocalizedError, Equatable {
    case unreadableImage
    case notRemovable

    var errorDescription: String? {
        switch self {
        case .unreadableImage: "That photo couldn't be read."
        case .notRemovable: "Only photos you added can be removed."
        }
    }
}

/// The backdrops of the current Event for the Logo lab, from four
/// sources, in this order:
///
/// 1. **This Event's Shots:** the latest Original Shots, newest Session first. A Protected Event's
///    only while it is unlocked; they are decoded in memory (`originalShotThumbnail`) and never
///    written anywhere, so a caller drops them on lock by loading again.
/// 2. **Kept:** photos picked from Photos and venue test shots, stored downscaled in the Event's
///    `logo-backdrops/` folder (deleted with the Event), newest first.
/// 3. **Built-in samples:** hard cases drawn in code (`LogoBackdropSample`), always offered.
@MainActor
struct LogoBackdrops {
    /// Long edge, in pixels, of every backdrop: enough for scoring and previews.
    nonisolated static let maxPixel = 1200
    /// How many of the Event's Shots are offered.
    nonisolated static let defaultShotLimit = 8

    let store: EventStore

    /// Every source, combined and de-duplicated.
    func all(shotLimit: Int = Self.defaultShotLimit) async -> [LogoBackdrop] {
        Self.combine(await eventShots(limit: shotLimit), kept(), Self.samples)
    }

    /// Concatenates sources in order, keeping the first backdrop of each id.
    static func combine(_ sources: [LogoBackdrop]...) -> [LogoBackdrop] {
        var seen = Set<String>()
        return sources.joined().filter { seen.insert($0.id).inserted }
    }

    // MARK: This Event's Shots

    /// The latest `limit` Original Shots of the current Event, downscaled. None for a locked
    /// Protected Event, or if the Event is locked or switched while they load.
    func eventShots(limit: Int = Self.defaultShotLimit) async -> [LogoBackdrop] {
        guard limit > 0 else { return [] }
        let eventID = store.event.id
        let shots = await store.originalShotGroups().groups.flatMap(\.shots).prefix(limit)
        var backdrops: [LogoBackdrop] = []
        for (index, shot) in shots.enumerated() {
            guard let image = await store.originalShotThumbnail(shot, maxPixel: Self.maxPixel)?.cgImage else { continue }
            backdrops.append(LogoBackdrop(id: "shot-\(shot.id.uuidString)", source: .eventShot(shot.id),
                                          name: "Shot \(index + 1)", image: image))
        }
        guard store.event.id == eventID, !store.event.isProtected || store.vaultState == .unlocked else { return [] }
        return backdrops
    }

    // MARK: Kept (From Photos, venue test shots)

    /// The picked and test-shot backdrops kept with the current Event, newest first.
    func kept() -> [LogoBackdrop] {
        store.keptLogoBackdropFiles().compactMap { file in
            guard let data = try? Data(contentsOf: file.url, options: .mappedIfSafe),
                  let image = EventStore.thumbnail(of: data, maxPixel: Self.maxPixel) else { return nil }
            return LogoBackdrop(id: "kept-\(file.digest)", source: file.kind.source, name: file.kind.name, image: image)
        }
    }

    /// Keeps a photo picked from Photos (any format ImageIO reads) with the Event, downscaled.
    /// The same photo twice is kept once.
    @discardableResult
    func addFromPhotos(_ data: Data) async throws -> LogoBackdrop {
        try await keep(data, as: .fromPhotos)
    }

    /// Keeps a booth camera Test shot with the Event, downscaled.
    @discardableResult
    func addVenueTestShot(_ data: Data) async throws -> LogoBackdrop {
        try await keep(data, as: .venueTestShot)
    }

    /// Removes a picked or test-shot backdrop from the Event.
    func remove(_ backdrop: LogoBackdrop) throws {
        guard backdrop.isRemovable, backdrop.id.hasPrefix("kept-") else { throw LogoBackdropError.notRemovable }
        try store.removeKeptLogoBackdrop(digest: String(backdrop.id.dropFirst("kept-".count)))
    }

    private func keep(_ data: Data, as kind: KeptLogoBackdropKind) async throws -> LogoBackdrop {
        let digest = String(PhotoLibraryIndex.digest(data).prefix(32))
        if let existing = kept().first(where: { $0.id == "kept-\(digest)" }) { return existing }
        let maxPixel = Self.maxPixel
        let encoded: (Data, CGImage)? = await Task.detached(priority: .userInitiated) {
            guard let image = EventStore.thumbnail(of: data, maxPixel: maxPixel),
                  let jpeg = LogoBackdropImage.jpeg(image) else { return nil }
            return (jpeg, image)
        }.value
        guard let (jpeg, image) = encoded else { throw LogoBackdropError.unreadableImage }
        try store.writeKeptLogoBackdrop(jpeg, digest: digest, kind: kind)
        return LogoBackdrop(id: "kept-\(digest)", source: kind.source, name: kind.name, image: image)
    }

    // MARK: Built-in samples

    /// The built-in hard cases, drawn once per launch.
    static var samples: [LogoBackdrop] { LogoBackdropSample.rendered }
}

/// What a kept backdrop file came from: its file name's prefix.
enum KeptLogoBackdropKind: String, CaseIterable {
    case fromPhotos = "photo"
    case venueTestShot = "venue"

    var source: LogoBackdrop.Source {
        switch self {
        case .fromPhotos: .fromPhotos
        case .venueTestShot: .venueTestShot
        }
    }

    var name: String {
        switch self {
        case .fromPhotos: "From Photos"
        case .venueTestShot: "Venue test shot"
        }
    }
}

enum LogoBackdropImage {
    nonisolated static func jpeg(_ image: CGImage, quality: Double = 0.9) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
