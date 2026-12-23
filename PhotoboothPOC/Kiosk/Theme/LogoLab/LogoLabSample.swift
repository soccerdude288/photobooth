import UIKit

/// The `-screen logoLab` preview's fakes: a thin purple script ring drawn in code (the shape of the case
/// that started the Logo lab; no client file) and a print template with a corner logo spot, so every
/// place has something to show.
enum LogoLabSample {
    static let purple = UIColor(red: 0x5B / 255, green: 0x2C / 255, blue: 0x86 / 255, alpha: 1)
    static let eventName = "Avery & Jordan"

    /// A thin purple ring with a script name inside, 1200 px on transparency, as PNG.
    static func ringLogoPNG() -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1200), format: format).pngData { context in
            let cg = context.cgContext
            cg.setStrokeColor(purple.cgColor)
            cg.setLineWidth(6)
            cg.strokeEllipse(in: CGRect(x: 60, y: 60, width: 1080, height: 1080))
            cg.setLineWidth(3)
            cg.strokeEllipse(in: CGRect(x: 84, y: 84, width: 1032, height: 1032))
            let script = NSAttributedString(string: eventName, attributes: [
                .font: UIFont(name: "SnellRoundhand", size: 130) ?? UIFont.italicSystemFont(ofSize: 130),
                .foregroundColor: purple,
            ])
            let size = script.size()
            script.draw(at: CGPoint(x: 600 - size.width / 2, y: 600 - size.height / 2))
        }
    }

    /// The Editorial single on cream paper, with a corner logo spot over its photo: a Layout that uses
    /// both print places.
    static func layout() -> Layout? {
        guard var layout = PrintTemplates.all.first(where: { $0.id == "editorial-single" })?.copy(named: "Logo lab sample") else {
            return nil
        }
        let photo = LayoutGeometry(layout: layout).photoRects[0]
        layout.logo = LayoutGeometry.normalized(CGRect(x: photo.maxX - 400, y: photo.maxY - 320, width: 360, height: 280),
                                                canvas: layout.canvasSize)
        return layout
    }

    /// Seeds `store`'s Event for the preview: the ring logo, a dark Look, the sample Layout for every
    /// photo Preset, and one photo kept "From Photos".
    @MainActor
    static func seed(_ store: EventStore) {
        store.event.name = eventName
        store.event.themeID = .weddingEditorial
        if let png = ringLogoPNG() { try? store.setLogo(pngData: png) }
        if let layout = layout(), (try? store.layouts.save(layout)) != nil {
            store.event.singleLayoutID = layout.id
            store.use(layout, for: .collage)
        }
        // Kept as `LogoBackdrops.addFromPhotos` keeps a pick, but synchronously, so the lab finds it on first load.
        if let photo = PartyScene.image(size: CGSize(width: 1500, height: 1000), time: 2.4, lit: true, variant: 3)?
            .jpegData(compressionQuality: 0.85),
           let image = EventStore.thumbnail(of: photo, maxPixel: LogoBackdrops.maxPixel),
           let jpeg = LogoBackdropImage.jpeg(image) {
            try? store.writeKeptLogoBackdrop(jpeg, digest: String(PhotoLibraryIndex.digest(photo).prefix(32)), kind: .fromPhotos)
        }
    }
}
