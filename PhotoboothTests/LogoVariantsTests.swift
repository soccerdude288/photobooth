import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

private func solid(_ color: UIColor, size: CGSize = CGSize(width: 300, height: 200)) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    return UIGraphicsImageRenderer(size: size, format: format).image { context in
        color.setFill()
        context.fill(CGRect(origin: .zero, size: size))
    }
}

private func pixel(_ image: UIImage, _ x: CGFloat, _ y: CGFloat) -> [UInt8] {
    let one = image.cgImage!.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!
    var bytes = [UInt8](repeating: 0, count: 4)
    bytes.withUnsafeMutableBytes { buffer in
        CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            .draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return bytes
}

/// Every pixel, RGBA, for comparing two images exactly.
private func pixels(_ image: UIImage) -> [UInt8] {
    let cg = image.cgImage!
    var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        CGContext(data: buffer.baseAddress, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            .draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
    }
    return bytes
}

private let ivory = LogoTreatment(colour: .ivory)
private let plate = LogoTreatment(clean: .init(removeBackground: true, trim: true), colour: .black, backing: .plate(.light))

struct LogoVariantsModelTests {
    @Test func aPlaceOverrideWinsOverTheDefault() {
        var variants = LogoVariants(defaultTreatment: ivory)
        variants.set(plate, for: .paper)
        #expect(variants.treatment(for: .paper) == plate)
        #expect(variants.isOverridden(.paper))
        for place in [LogoPlace.corner, .start, .thankYou] {
            #expect(variants.treatment(for: place) == ivory)
            #expect(!variants.isOverridden(place))
        }
    }

    @Test func clearingAnOverrideFallsBackToTheDefault() {
        var variants = LogoVariants(defaultTreatment: ivory)
        variants.set(plate, for: .corner)
        variants.set(nil, for: .corner)
        #expect(variants.treatment(for: .corner) == ivory)
        #expect(!variants.isOverridden(.corner))
        // A later change to the default reaches the cleared place.
        variants.defaultTreatment = .original
        #expect(variants.treatment(for: .corner) == .original)
    }

    @Test func anOldEventDecodesWithEveryPlaceOriginal() throws {
        let json = #"{"id":"6F1C2B9E-6C1F-4C1E-9C55-2B0E1F0A1B2C","name":"Jess's 30th","themeID":"weddingEditorial"}"#
        let event = try JSONDecoder().decode(Event.self, from: Data(json.utf8))
        #expect(event.name == "Jess's 30th")
        #expect(event.logoVariants == .original)
        for place in LogoPlace.allCases { #expect(event.logoVariants.treatment(for: place).isOriginal) }
    }

    @Test func variantsSurviveARoundTrip() throws {
        var event = Event(name: "Caroline & Jordan")
        event.logoVariants = LogoVariants(defaultTreatment: ivory)
        event.logoVariants.set(LogoTreatment(colour: .custom("#5A2D82"), backing: .halo), for: .paper)
        event.logoVariants.set(LogoTreatment(backing: .disc(.dark)), for: .thankYou)
        let decoded = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(decoded.logoVariants == event.logoVariants)
    }

    @Test func unknownPartsANewerBuildSavedReadAsNoChange() throws {
        let json = #"""
        {"default": {"colour": {"sparkle": {}}, "backing": {"shadow": {}}},
         "overrides": {"paper": {"clean": {"trim": true}}, "ceiling": {"colour": {"white": {}}}}}
        """#
        let variants = try JSONDecoder().decode(LogoVariants.self, from: Data(json.utf8))
        #expect(variants.defaultTreatment == LogoTreatment(backing: .shadow))
        #expect(variants.treatment(for: .paper) == LogoTreatment(clean: .init(trim: true)))
        #expect(variants.overrides.count == 1)
    }

    @Test func theCacheKeyIsStableAndFollowsOnlyThePaletteItUses() {
        let a = LogoPalette(ink: "#111111", accent: "#AA0000")
        let b = LogoPalette(ink: "#EEEEEE", accent: "#AA0000")
        #expect(LogoVariantRenderer.cacheKey(ivory, palette: a) == LogoVariantRenderer.cacheKey(ivory, palette: b))
        #expect(LogoVariantRenderer.cacheKey(LogoTreatment(colour: .ink), palette: a)
                != LogoVariantRenderer.cacheKey(LogoTreatment(colour: .ink), palette: b))
        #expect(LogoVariantRenderer.cacheKey(ivory, palette: a) != LogoVariantRenderer.cacheKey(plate, palette: a))
        #expect(LogoVariantRenderer.cacheKey(ivory, palette: a).count == 16)
    }
}

@MainActor
struct LogoVariantsStoreTests {
    private static func makeStore() -> EventStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LogoVariants-\(UUID().uuidString)")
        return EventStore(rootURL: root, defaults: UserDefaults(suiteName: "LogoVariants-\(UUID().uuidString)")!)
    }

    private static func logoFiles(_ store: EventStore) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: store.eventDirectory.path)) ?? [])
            .filter { $0.hasPrefix("logo") }.sorted()
    }

    @Test func anOldLogoPngIsMovedToTheOriginalWithItsPixels() throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let old = solid(.purple, size: CGSize(width: 40, height: 30))
        try FileManager.default.createDirectory(at: store.eventDirectory, withIntermediateDirectories: true)
        let png = try #require(old.pngData())
        try png.write(to: store.eventDirectory.appendingPathComponent("logo.png"))

        let url = try #require(store.logoURL)
        #expect(url.lastPathComponent == "logo-original.png")
        #expect(Self.logoFiles(store) == ["logo-original.png"])
        #expect(try Data(contentsOf: url) == png)
        for place in LogoPlace.allCases {
            let image = try #require(store.logoImage(for: place))
            #expect(pixels(image) == pixels(try #require(UIImage(data: png))))
        }
    }

    @Test func eachPlaceGetsItsTreatmentAndVariantsAreCached() throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let png = try #require(solid(.orange, size: CGSize(width: 40, height: 30)).pngData())
        try store.setLogo(pngData: png)
        // All original: nothing beyond the original is written.
        _ = store.logoImage(for: .corner)
        #expect(Self.logoFiles(store) == ["logo-original.png"])

        store.event.logoVariants = LogoVariants(defaultTreatment: ivory)
        store.event.logoVariants.set(.original, for: .paper)
        let corner = try #require(store.logoImage(for: .corner))
        let paper = try #require(store.logoImage(for: .paper))
        let key = LogoVariantRenderer.cacheKey(ivory, palette: LogoPalette(look: store.event.look))
        #expect(Self.logoFiles(store) == ["logo-\(key).png", "logo-original.png"].sorted())
        // The ivory corner differs from the original paper.
        #expect(pixels(corner) != pixels(paper))

        // A missing cache file is rebuilt.
        try FileManager.default.removeItem(at: store.eventDirectory.appendingPathComponent("logo-\(key).png"))
        #expect(store.logoImage(for: .start) != nil)
        #expect(Self.logoFiles(store).contains("logo-\(key).png"))
    }

    @Test func removingTheLogoLeavesNoLogoFiles() throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        try store.setLogo(pngData: try #require(solid(.blue).pngData()))
        store.event.logoVariants = LogoVariants(defaultTreatment: ivory)
        store.event.logoVariants.set(plate, for: .corner)
        for place in LogoPlace.allCases { _ = store.logoImage(for: place) }
        // A stray legacy file goes too.
        try Data().write(to: store.eventDirectory.appendingPathComponent("logo.png"))
        #expect(Self.logoFiles(store).count == 4)

        store.removeLogo()
        #expect(Self.logoFiles(store).isEmpty)
        #expect(store.logoURL == nil)
        for place in LogoPlace.allCases { #expect(store.logoImage(for: place) == nil) }
    }

    @Test func replacingTheLogoDropsTheOldVariants() throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        try store.setLogo(pngData: try #require(solid(.blue).pngData()))
        store.event.logoVariants = LogoVariants(defaultTreatment: ivory)
        _ = store.logoImage(for: .corner)
        #expect(Self.logoFiles(store).count == 2)
        let green = try #require(solid(.green, size: CGSize(width: 20, height: 20)).pngData())
        try store.setLogo(pngData: green)
        #expect(Self.logoFiles(store) == ["logo-original.png"])
        let image = try #require(store.logoImage(for: .corner))
        #expect(image.size == CGSize(width: 20, height: 20))
    }
}

struct LogoVariantsCompositeTests {
    /// A designed template with a corner logo spot added, so one print has both places.
    private static func layoutWithBothPlaces() throws -> (Layout, corner: CGRect, paper: CGRect) {
        var layout = try #require(PrintTemplates.all.first { LayoutGeometry(layout: $0).panels.first?.logo != nil })
        let canvas = layout.canvasSize
        let geometry0 = LayoutGeometry(layout: layout)
        // The corner spot sits over the first photo, clear of the paper panel's logo slot.
        let photo = try #require(geometry0.photoRects.first)
        let spot = CGRect(x: photo.minX + 20, y: photo.minY + 20, width: 120, height: 120)
        layout.logo = LayoutGeometry.normalized(spot, canvas: canvas)
        let geometry = LayoutGeometry(layout: layout)
        return (layout, try #require(geometry.logoRect), try #require(geometry.panels.first?.logo))
    }

    @Test func differentCornerAndPaperVariantsEachDrawInTheirPlace() throws {
        let (layout, corner, paper) = try Self.layoutWithBothPlaces()
        #expect(!corner.intersects(paper))
        let shots = (0..<layout.shotCount).map { _ in solid(.red) }
        let blue = solid(.blue, size: corner.size)
        let green = solid(.green, size: paper.size)
        let recipe = CompositeRecipe(layout: layout, overlay: nil, caption: FooterCaption(eventName: "Jess"),
                                     images: .none, logo: blue, paperLogo: green)
        let image = recipe.render(shots: shots)
        let inCorner = pixel(image, corner.maxX - 10, corner.maxY - 10)
        #expect(inCorner[2] > 200 && inCorner[0] < 60 && inCorner[1] < 60)
        let onPaper = pixel(image, paper.minX + 6, paper.midY)
        #expect(onPaper[1] > 200 && onPaper[0] < 60 && onPaper[2] < 60)

        // One logo for both, as before, still reaches both places.
        let same = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil, caption: FooterCaption(eventName: "Jess"),
                                              logo: solid(.blue, size: paper.size))
        let paperSame = pixel(same, paper.minX + 6, paper.midY)
        #expect(paperSame[2] > 200 && paperSame[1] < 60)
    }
}
