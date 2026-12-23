import Foundation

/// Which Composites the Operator's Gallery lists: the Event's photos, which
/// leave Retaken Composites out, or only the Retaken Composites.
enum GalleryFilter: String, CaseIterable, Identifiable, Sendable {
    case photos, retaken

    var id: String { rawValue }

    /// `all` (the Event's Composites, Retaken ones included, oldest first) as the Gallery lists them
    /// under this filter: newest first.
    func composites(from all: [Composite]) -> [Composite] {
        all.filter { $0.retaken == (self == .retaken) }.reversed()
    }

    /// The segment's title; the Retaken one carries its count.
    func title(retakenCount: Int) -> String {
        switch self {
        case .photos: return "Photos"
        case .retaken: return "Retaken (\(retakenCount))"
        }
    }
}
