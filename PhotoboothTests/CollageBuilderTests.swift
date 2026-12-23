import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// Serialized: the Protected Event test shares `SealedMediaCache.shared` with the rest of the process.
@Suite(.serialized)
@MainActor
struct CollageBuilderTests {
    static let red = UIColor(red: 1, green: 0, blue: 0, alpha: 1)
    static let green = UIColor(red: 0, green: 1, blue: 0, alpha: 1)
    static let blue = UIColor(red: 0, green: 0, blue: 1, alpha: 1)
    static let magenta = UIColor(red: 1, green: 0, blue: 1, alpha: 1)

    static func builder(_ h: FlowHarness) -> CollageBuilder {
        CollageBuilder(store: h.store, printQueue: h.queue, savePhoto: { [saved = h.saved] _ in saved.add("photo") },
                       photosIndex: h.photosIndex)
    }

    /// A solid-colour Original Shot's JPEG.
    static func jpeg(_ color: UIColor, size: CGSize = CGSize(width: 600, height: 400)) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.jpegData(compressionQuality: 0.95)!
    }

    /// An Overlay for the Event's Collage Layout: transparent, with an opaque magenta square top left.
    static func overlayPNG(canvas: CGSize) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: canvas, format: format).image { context in
            magenta.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
        }.pngData()!
    }

    /// RGB (0–255) at a point in image pixels, top-left origin.
    static func pixel(_ image: UIImage, at point: CGPoint) -> (r: Int, g: Int, b: Int) {
        let cg = image.cgImage!
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(cg, in: CGRect(x: -point.x, y: -(CGFloat(cg.height) - 1 - point.y), width: CGFloat(cg.width), height: CGFloat(cg.height)))
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
    }

    static func matches(_ pixel: (r: Int, g: Int, b: Int), _ color: UIColor) -> Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return abs(pixel.r - Int(r * 255)) < 40 && abs(pixel.g - Int(g * 255)) < 40 && abs(pixel.b - Int(b * 255)) < 40
    }

    // MARK: - Render

    @Test func theCollageHasTheLayoutsCanvasAndEachShotInItsSlots() async throws {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let colors = [Self.red, Self.green, Self.blue]
        let a = UUID(), b = UUID()
        let shots = [CollageShot(compositeID: a, jpeg: Self.jpeg(Self.red)),
                     CollageShot(compositeID: b, jpeg: Self.jpeg(Self.green)),
                     CollageShot(compositeID: a, jpeg: Self.jpeg(Self.blue))]
        for layout in [BuiltInLayouts.stripOfThree, BuiltInLayouts.heroAndTwo] {
            let collage = try await Self.builder(h).render(layout: layout, shots: shots)
            let cg = try #require(collage.image.cgImage)
            #expect(CGSize(width: cg.width, height: cg.height) == layout.canvasSize)
            #expect(UIImage(data: collage.jpeg)?.size == layout.canvasSize)
            let geometry = LayoutGeometry(layout: layout)
            for (index, slot) in layout.slots.enumerated() {
                let rect = geometry.photoRects[index]
                let found = Self.pixel(collage.image, at: CGPoint(x: rect.midX, y: rect.midY))
                #expect(Self.matches(found, colors[slot.shot]), "\(layout.id) slot \(index): \(found)")
            }
            #expect(collage.sourceCompositeIDs == [a, b])
        }
    }

    @Test func aLayoutThatRepeatsAShotIndexTakesOneShotPerIndex() async throws {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        var layout = BuiltInLayouts.heroAndTwo
        layout.slots[0].shot = 1
        layout.slots[1].shot = 0
        layout.slots[2].shot = 1
        #expect(layout.shotCount == 2)
        let builder = Self.builder(h)
        let a = UUID()
        await #expect(throws: CollageBuilder.CollageError.wrongShotCount(expected: 2, got: 3)) {
            try await builder.render(layout: layout, shots: [Self.red, Self.green, Self.blue].map { CollageShot(compositeID: a, jpeg: Self.jpeg($0)) })
        }
        let collage = try await builder.render(layout: layout, shots: [CollageShot(compositeID: a, jpeg: Self.jpeg(Self.red)),
                                                                       CollageShot(compositeID: a, jpeg: Self.jpeg(Self.green))])
        let geometry = LayoutGeometry(layout: layout)
        let expected = [Self.green, Self.red, Self.green]
        for index in layout.slots.indices {
            let rect = geometry.photoRects[index]
            #expect(Self.matches(Self.pixel(collage.image, at: CGPoint(x: rect.midX, y: rect.midY)), expected[index]))
        }
        #expect(collage.sourceCompositeIDs == [a])
    }

    @Test func anUnreadableShotFailsInsteadOfShiftingTheOthers() async throws {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let shots = [CollageShot(compositeID: UUID(), jpeg: Self.jpeg(Self.red)),
                     CollageShot(compositeID: UUID(), jpeg: Data("not a jpeg".utf8)),
                     CollageShot(compositeID: UUID(), jpeg: Self.jpeg(Self.blue))]
        await #expect(throws: CollageBuilder.CollageError.unreadableShot(index: 1)) {
            try await Self.builder(h).render(layout: BuiltInLayouts.stripOfThree, shots: shots)
        }
    }

    @Test func theOverlayIsDrawnOnlyOnALayoutTheSameWayUpAsTheCollageLayout() async throws {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.store.changeLayout(to: BuiltInLayouts.heroAndTwo)
        let builder = Self.builder(h)
        let corner = CGPoint(x: 30, y: 30)
        func shots(_ count: Int) -> [CollageShot] {
            (0..<count).map { _ in CollageShot(compositeID: UUID(), jpeg: Self.jpeg(Self.blue)) }
        }

        // No Overlay: nothing is left off, whichever way up.
        let plain = try await builder.render(layout: BuiltInLayouts.stripOfThree, shots: shots(3))
        #expect(!plain.overlayLeftOff)

        try h.store.setOverlay(pngData: Self.overlayPNG(canvas: h.store.collageLayout.canvasSize))
        #expect(CompositeRecipe.overlayFits(BuiltInLayouts.classicFourUp, eventCollageLayout: h.store.collageLayout))
        #expect(!CompositeRecipe.overlayFits(BuiltInLayouts.stripOfThree, eventCollageLayout: h.store.collageLayout))

        let sameWay = try await builder.render(layout: BuiltInLayouts.classicFourUp, shots: shots(4))
        #expect(!sameWay.overlayLeftOff)
        #expect(Self.matches(Self.pixel(sameWay.image, at: corner), Self.magenta))

        let otherWay = try await builder.render(layout: BuiltInLayouts.stripOfThree, shots: shots(3))
        #expect(otherWay.overlayLeftOff)
        #expect(!Self.matches(Self.pixel(otherWay.image, at: corner), Self.magenta))

        let preview = try await builder.preview(layout: BuiltInLayouts.stripOfThree, shots: shots(3), scale: 0.25)
        #expect(preview.overlayLeftOff)
        #expect(preview.image.size == CGSize(width: 300, height: 450))
    }

    // MARK: - Composite

    @Test func oldCompositeJSONDecodesWithNoSourcesAndANewOneRoundTrips() throws {
        let old = """
        {"id":"\(UUID().uuidString)","createdAt":0,"layoutID":"heroAndTwo","layoutName":"Hero and two",
         "fileURL":"file:///tmp/a.jpg","isTest":false}
        """
        let decoded = try JSONDecoder().decode(Composite.self, from: Data(old.utf8))
        #expect(decoded.sourceCompositeIDs.isEmpty)

        let collage = Composite(layoutID: "stripOfThree", layoutName: "Strip of three", fileURL: URL(fileURLWithPath: "/tmp/b.jpg"),
                                sourceCompositeIDs: [UUID(), UUID()])
        let roundTripped = try JSONDecoder().decode(Composite.self, from: JSONEncoder().encode(collage))
        #expect(roundTripped == collage)
        #expect(roundTripped.sourceCompositeIDs == collage.sourceCompositeIDs)
    }

    // MARK: - Save and print

    @Test func savingAddsAGalleryCompositeWithItsSourcesLinksItAndSendsItToPhotos() async throws {
        let h = FlowHarness(configure: { $0.saveToPhotos = true })
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let builder = Self.builder(h)
        let a = UUID(), b = UUID()
        let collage = try await builder.render(layout: BuiltInLayouts.stripOfThree, shots: [
            CollageShot(compositeID: b, jpeg: Self.jpeg(Self.red)),
            CollageShot(compositeID: a, jpeg: Self.jpeg(Self.green)),
            CollageShot(compositeID: b, jpeg: Self.jpeg(Self.blue)),
        ])
        let saved = await builder.save(collage)
        await saved.photosSave?.value
        let composite = try #require(saved.composite)
        #expect(!saved.rescued)
        #expect(composite.sourceCompositeIDs == [b, a])
        #expect(composite.layoutID == BuiltInLayouts.stripOfThree.id)
        #expect(h.store.composites().map(\.id) == [composite.id])
        #expect(h.store.composites().first?.sourceCompositeIDs == [b, a])
        #expect(try Data(contentsOf: composite.fileURL) == collage.jpeg)
        #expect(h.photosIndex.shotDigests(forComposite: composite.id) == [PhotoLibraryIndex.digest(collage.jpeg)])
        #expect(h.saved.all == ["photo"])
        #expect(h.store.lastError == nil)

        let print = builder.queuePrints(of: composite)
        #expect(print.copies == h.store.event.copiesPerSession)
        builder.queuePrints(of: composite, copies: 3)
        #expect(h.queue.items.map(\.composite.id) == [composite.id, composite.id])
        #expect(h.queue.items.last?.copies == 3)
    }

    @Test func withSaveToPhotosOffNothingGoesToPhotos() async throws {
        let h = FlowHarness(configure: { $0.saveToPhotos = false })
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let builder = Self.builder(h)
        let collage = try await builder.render(layout: BuiltInLayouts.stripOfThree,
                                               shots: (0..<3).map { _ in CollageShot(compositeID: UUID(), jpeg: Self.jpeg(Self.red)) })
        let saved = await builder.save(collage)
        #expect(saved.photosSave == nil)
        #expect(saved.composite != nil)
        #expect(h.saved.all.isEmpty)
    }

    @Test func aProtectedEventsCollageIsSealedAndLeavesNoPhotosIndexEntry() async throws {
        let (h, _) = try await ProtectedEventTests.protectedHarness { $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        try await h.store.unlock(password: ProtectedEventTests.password)
        let builder = Self.builder(h)
        let source = UUID()
        let collage = try await builder.render(layout: BuiltInLayouts.stripOfThree,
                                               shots: (0..<3).map { _ in CollageShot(compositeID: source, jpeg: Self.jpeg(Self.green)) })
        let saved = await builder.save(collage)
        let composite = try #require(saved.composite)
        #expect(!saved.rescued)
        #expect(saved.photosSave == nil)
        let files = try FileManager.default.contentsOfDirectory(at: h.store.compositesDirectory, includingPropertiesForKeys: nil)
        #expect(files.map(\.lastPathComponent) == ["\(composite.id.uuidString).\(SealedFile.fileExtension)"])
        #expect(h.photosIndex.shotDigests(forComposite: composite.id).isEmpty)
        #expect(h.saved.all.isEmpty)
        // The unlocked Gallery lists it, and no plaintext Session scratch copy outlives the save.
        #expect(h.store.composites().first { $0.id == composite.id }?.sourceCompositeIDs == [source])
        #expect(composite.fileURL.path.hasPrefix(h.store.sessionScratchURL.path) == false)
        let scratch = (try? FileManager.default.contentsOfDirectory(atPath: h.store.sessionScratchURL.path)) ?? []
        #expect(!scratch.contains { $0.hasPrefix(composite.id.uuidString) })
        #expect(try Data(contentsOf: composite.fileURL) == collage.jpeg)

        let print = builder.queuePrints(of: composite)
        #expect(print.composite.fileURL.pathExtension == SealedFile.fileExtension)
    }

    @Test func aSaveFailureGoesToRecoveryWithItsSources() async throws {
        let h = FlowHarness(configure: { $0.saveToPhotos = true })
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        try Data("blocked".utf8).write(to: h.store.eventDirectory.appendingPathComponent("Composites"))
        let builder = Self.builder(h)
        let a = UUID(), b = UUID()
        let collage = try await builder.render(layout: BuiltInLayouts.stripOfThree, shots: [
            CollageShot(compositeID: a, jpeg: Self.jpeg(Self.red)),
            CollageShot(compositeID: b, jpeg: Self.jpeg(Self.green)),
            CollageShot(compositeID: a, jpeg: Self.jpeg(Self.blue)),
        ])
        let saved = await builder.save(collage)
        await saved.photosSave?.value
        #expect(saved.rescued)
        let rescued = try #require(saved.composite)
        let record = try #require(h.store.recoveryRecords().first)
        guard case .composite(let recovered) = record.payload else { Issue.record("Wrong media type"); return }
        #expect(recovered.id == rescued.id)
        #expect(recovered.sourceCompositeIDs == [a, b])
        #expect(h.store.lastError?.contains("collage") == true)
        // Like a finished Session, the copy still goes to Photos.
        #expect(h.saved.all == ["photo"])
    }
}
