import UIKit

extension EventStore {
    /// Two sample Photo Sessions with Original Shots, for `-screen gallery` and `-screen collageBuilder`
    /// (screenshots and the collage builder's UI tests). Written straight to disk, so the builder's
    /// first catalog read already finds them. An ordinary Event only; once per store. Save to Photos
    /// goes off, so saving a collage never raises the Photos prompt.
    func seedOriginalShotSamples(renderer: CompositeRenderer = CompositeRenderer()) {
        guard !event.isProtected, originalsCompositeIDs(forEvent: event.id).isEmpty else { return }
        event.saveToPhotos = false
        let layout = collageLayout
        let count = max(3, layout.shotCount)
        for session in 0..<2 {
            let images = (0..<count).compactMap { index -> UIImage? in
                let n = session * count + index
                return PartyScene.image(size: CGSize(width: 1500, height: 1000), time: Double(n) * 1.7 + 0.4, lit: true,
                                        variant: n % Layout.maxShots + 1)
            }
            let print = renderer.render(shots: images, layout: layout, overlay: overlayImage(),
                                        caption: FooterCaption(eventName: event.name), images: layouts.images,
                                        logo: logoImage(for: .corner), paperLogo: logoImage(for: .paper),
                                        logoBacking: logoBacking(for: .corner))
            guard let jpeg = print.jpegData(compressionQuality: 0.85),
                  let composite = try? saveComposite(jpegData: jpeg, layout: layout) else { continue }
            let folder = directory(forEvent: event.id).appendingPathComponent(OriginalShot.folder(for: composite.id), isDirectory: true)
            for (index, image) in images.enumerated() {
                guard let data = image.jpegData(compressionQuality: 0.85) else { continue }
                let id = UUID()
                let original = OriginalShot(id: id, compositeID: composite.id, position: index + 1, takenAt: composite.createdAt,
                                            cardFilename: nil, size: event.originalsSize,
                                            fileURL: folder.appendingPathComponent("\(id.uuidString).jpg"))
                try? Self.writeOriginal(original, data: data, sealingKey: nil)
            }
        }
    }
}
