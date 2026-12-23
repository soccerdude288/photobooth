import Foundation
import UIKit

/// One Session's Original Shots, for the collage builder's picker.
struct OriginalShotGroup: Identifiable, Hashable, Sendable {
    /// The Session's Composite; never a Test Session's.
    let composite: Composite
    /// In position order.
    let shots: [OriginalShot]

    var id: UUID { composite.id }
    /// When the Session took them.
    var date: Date { composite.createdAt }
}

/// Every Original Shot of the current Event, as `EventStore.originalShotGroups()` finds them.
enum OriginalShotCatalog: Equatable, Sendable {
    /// Newest Session first; never empty.
    case groups([OriginalShotGroup])
    /// A Protected Event that isn't unlocked (`ProtectedContentGate`).
    case locked
    /// Nothing to pick, and why.
    case empty(EmptyReason)

    enum EmptyReason: Equatable, Sendable {
        /// The Event has Keep original Shots off and kept none before.
        case keepOriginalsOff
        /// Keep original Shots is on, but no Session has kept any yet.
        case noneYet
    }

    var groups: [OriginalShotGroup] {
        if case .groups(let groups) = self { groups } else { [] }
    }
}

enum OriginalShotReadError: LocalizedError {
    case locked
    case missing

    var errorDescription: String? {
        switch self {
        case .locked: return "The Event is locked."
        case .missing: return "The Original Shot is no longer on this device."
        }
    }
}

/// The last few Original Shot thumbnails, in memory only: a Protected Event's Shots must never be
/// written out in the clear. `EventStore` empties it on every lock and Event switch.
@MainActor
final class OriginalShotThumbnailCache {
    static let limit = 24

    private struct Key: Hashable {
        let id: UUID
        let maxPixel: Int
    }

    private var images: [Key: UIImage] = [:]
    /// Least recently used first.
    private var order: [Key] = []

    var count: Int { images.count }

    func image(for id: UUID, maxPixel: Int) -> UIImage? {
        let key = Key(id: id, maxPixel: maxPixel)
        guard let image = images[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return image
    }

    func insert(_ image: UIImage, for id: UUID, maxPixel: Int) {
        let key = Key(id: id, maxPixel: maxPixel)
        order.removeAll { $0 == key }
        order.append(key)
        images[key] = image
        while order.count > Self.limit { images[order.removeFirst()] = nil }
    }

    func removeAll() {
        images = [:]
        order = []
    }
}
