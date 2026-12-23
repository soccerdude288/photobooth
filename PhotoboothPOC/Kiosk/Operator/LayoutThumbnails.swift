import Observation
import UIKit

/// Small rendered previews of each Layout, drawn by `CompositeRenderer` from sample photographic
/// Shots so the Operator sees the real slot geometry. Built-ins render once per launch; saved
/// Layouts redraw whenever the library changes.
@Observable
@MainActor
final class LayoutThumbnails {
    static let shared = LayoutThumbnails()

    private(set) var images: [String: UIImage] = [:]
    @ObservationIgnored private var renderedRevision: [String: Int] = [:]

    /// Sample Shots shared by thumbnails and the builder's live preview (4 is the most a Layout takes).
    nonisolated static func sampleShots(width: CGFloat = 900) -> [UIImage] {
        if let image = UIImage(named: "LayoutSample") {
            let size = CGSize(width: width, height: width * image.size.height / image.size.width)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let sample = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            return Array(repeating: sample, count: Layout.maxShots)
        }
        return (1...Layout.maxShots).compactMap {
            PartyScene.image(size: CGSize(width: width, height: width * 2 / 3), time: Double($0) * 1.3, lit: true, variant: $0)
        }
    }

    func prepare(layouts store: LayoutStore) {
        let stale = store.all.filter { layout in
            images[layout.id] == nil || (!layout.isBuiltIn && renderedRevision[layout.id] != store.revision)
        }
        guard !stale.isEmpty else { return }
        let shots = Self.sampleShots()
        let renderer = CompositeRenderer()
        let caption = FooterCaption(eventName: "Alex & Morgan")
        for layout in stale {
            images[layout.id] = renderer.render(shots: shots, layout: layout, overlay: nil, caption: caption,
                                                images: store.images, scale: 0.3)
            renderedRevision[layout.id] = store.revision
        }
    }
}
