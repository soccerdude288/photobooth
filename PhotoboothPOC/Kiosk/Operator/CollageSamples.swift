import UIKit

/// `-collageSamples` (UI tests, with `-freshStore`): a Composite and a collage made from its Shots, so
/// Delete everywhere can be checked without the collage builder. Seeds once, into an empty Event.
@MainActor
enum CollageSamples {
    static func seed(in store: EventStore) {
        guard store.composites().isEmpty,
              let source = PartyScene.image(size: CGSize(width: 1200, height: 1800), time: 1, lit: true, variant: 1)?
                .jpegData(compressionQuality: 0.8),
              let collage = PartyScene.image(size: CGSize(width: 1200, height: 1800), time: 3, lit: true, variant: 3)?
                .jpegData(compressionQuality: 0.8),
              let made = try? store.saveComposite(jpegData: source, layout: store.collageLayout) else { return }
        _ = try? store.saveComposite(jpegData: collage, layout: store.singleLayout, sourceCompositeIDs: [made.id])
    }
}
