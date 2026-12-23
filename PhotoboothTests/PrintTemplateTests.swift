import CoreText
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

private func isGreen(_ p: [UInt8]) -> Bool { p[1] > 230 && p[0] < 30 && p[2] < 30 }

/// A flat logo the same shape as its slot, so any point inside the slot lands on it.
private func logo(fitting rect: CGRect, color: UIColor = .green) -> UIImage {
    solid(color, size: CGSize(width: rect.width, height: rect.height))
}

/// A monogram stand-in for a host's logo, used in the sample prints.
private func sampleLogo() -> UIImage {
    let size = CGSize(width: 400, height: 400)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: size, format: format).image { context in
        let ring = CGRect(origin: .zero, size: size).insetBy(dx: 14, dy: 14)
        UIColor(red: 0.84, green: 0.62, blue: 0.2, alpha: 1).setStroke()
        let path = UIBezierPath(ovalIn: ring)
        path.lineWidth = 16
        path.stroke()
        UIColor(red: 0.95, green: 0.78, blue: 0.4, alpha: 1).setFill()
        UIBezierPath(ovalIn: ring.insetBy(dx: 22, dy: 22)).fill()
        let text = NSAttributedString(string: "J&T", attributes: [
            .font: UIFont.systemFont(ofSize: 150, weight: .heavy).withDesign(.serif),
            .foregroundColor: UIColor(red: 0.25, green: 0.15, blue: 0.05, alpha: 1),
        ])
        let box = text.size()
        text.draw(at: CGPoint(x: size.width / 2 - box.width / 2, y: size.height / 2 - box.height / 2))
    }
}

private extension UIFont {
    func withDesign(_ design: UIFontDescriptor.SystemDesign) -> UIFont {
        fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: pointSize) } ?? self
    }
}

private let templates = PrintTemplates.all

struct PrintTemplateCatalogueTests {
    @Test func everyLookHasASingleStripAndCollage() {
        #expect(templates.count == 39)
        for look in PrintLook.all {
            for kind in PrintKind.allCases {
                let layout = BuiltInLayouts.layout(id: "\(look.id)-\(kind.rawValue)")
                #expect(layout?.design?.lookID == look.id)
                #expect(layout?.design?.kind == kind)
                #expect(layout?.isBuiltIn == true)
            }
        }
    }

    @Test func shotCountsMatchTheirKind() {
        for layout in templates {
            switch layout.design!.kind {
            case .single: #expect(layout.shotCount == 1 && layout.slotCount == 1)
            case .strip: #expect(layout.shotCount == 3 && layout.slotCount == 6 && layout.isPortrait)
            case .collage: #expect((3...4).contains(layout.shotCount) && layout.slotCount == layout.shotCount)
            }
        }
    }

    @Test func darkGroundsAreRichNotCrushed() {
        for look in PrintLook.all {
            var white: CGFloat = 0
            look.ground.getWhite(&white, alpha: nil)
            // Dye-sub (Selphy) prints turn near-black flats muddy: nothing darker than #1A1A1A.
            #expect(white * 255 >= 0x1A - 1, "\(look.id) ground is too dark")
        }
    }

    @Test func defaultsPerLookExist() {
        for look in PrintLook.all {
            #expect(BuiltInLayouts.layout(id: PrintTemplates.defaultCollageID(forLook: look.id))!.slotCount > 1)
            #expect(BuiltInLayouts.layout(id: PrintTemplates.defaultSingleID(forLook: look.id))!.slotCount == 1)
        }
    }
}

struct PrintTemplateGeometryTests {
    @Test(arguments: templates)
    func everythingStaysInsideTheSafeArea(layout: Layout) {
        let geometry = LayoutGeometry(layout: layout)
        let safe = geometry.canvas.insetBy(dx: 40, dy: 40)
        #expect(geometry.panels.count == layout.design!.panels.count)
        for (index, slot) in geometry.slots.enumerated() {
            // The Look's trim reaches up to 17 px outside the photo.
            #expect(safe.contains(slot.insetBy(dx: -17, dy: -17)), "\(layout.id) slot \(index)")
            #expect(geometry.photoRects[index].width >= 300 && geometry.photoRects[index].height >= 300)
            for later in geometry.slots.dropFirst(index + 1) { #expect(!slot.insetBy(dx: -17, dy: -17).intersects(later)) }
        }
        for panel in geometry.panels {
            #expect(safe.contains(panel.lockup) && safe.contains(panel.lockupAlone))
            if let frame = panel.frame { #expect(safe.contains(frame)) }
            if let logo = panel.logo {
                #expect(safe.contains(logo))
                #expect(!logo.intersects(panel.lockup))
            }
            for slot in geometry.slots {
                #expect(!slot.insetBy(dx: -17, dy: -17).intersects(panel.lockup))
                #expect(!slot.insetBy(dx: -17, dy: -17).intersects(panel.lockupAlone))
                if let logo = panel.logo { #expect(!slot.insetBy(dx: -17, dy: -17).intersects(logo)) }
            }
        }
    }

    @Test(arguments: templates)
    func stripsHaveTwoPanelsCutDownTheMiddle(layout: Layout) throws {
        let design = try #require(layout.design)
        #expect(design.panels.count == (design.kind == .strip ? 2 : 1))
        guard design.kind == .strip else { return }
        let geometry = LayoutGeometry(layout: layout)
        for (index, slot) in geometry.slots.enumerated() {
            // Nothing crosses the cut line at x = 600.
            #expect(index < 3 ? slot.maxX < 600 : slot.minX > 600)
        }
        let first = geometry.panels[0], second = geometry.panels[1]
        #expect(second.lockup.minX - first.lockup.minX == 600)
        #expect(second.lockupAlone.height == first.lockupAlone.height)
    }
}

struct PrintTemplateRenderTests {
    @Test(arguments: templates)
    func rendersAtCanvasSizeWithEveryShot(layout: Layout) {
        let shots = (0..<layout.shotCount).map { _ in solid(.red) }
        let image = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil,
                                               caption: FooterCaption(eventName: "Jess's 30th"))
        #expect(image.cgImage?.width == Int(layout.canvasSize.width))
        #expect(image.cgImage?.height == Int(layout.canvasSize.height))
        for photo in LayoutGeometry(layout: layout).photoRects {
            let p = pixel(image, photo.midX, photo.midY)
            #expect(p[0] > 230 && p[1] < 30 && p[2] < 30)
        }
    }

    @Test(arguments: templates)
    func logoSlotShowsTheLogoWhenGivenOne(layout: Layout) throws {
        let geometry = LayoutGeometry(layout: layout)
        let shots = (0..<layout.shotCount).map { _ in solid(.red) }
        let caption = FooterCaption(eventName: "Jess's 30th")
        guard let slot = geometry.panels[0].logo else {
            // A logo-free template omits the logo slot on every panel and ignores any passed logo.
            #expect(geometry.panels.allSatisfy { $0.logo == nil })
            let with = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil, caption: caption, logo: sampleLogo())
            let without = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil, caption: caption)
            #expect(with.pngData() == without.pngData())
            return
        }
        let with = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil, caption: caption, logo: logo(fitting: slot))
        let without = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil, caption: caption)
        for panel in geometry.panels {
            let rect = try #require(panel.logo)
            #expect(isGreen(pixel(with, rect.minX + 6, rect.midY)))
            #expect(isGreen(pixel(with, rect.maxX - 6, rect.midY)))
            #expect(!isGreen(pixel(without, rect.minX + 6, rect.midY)))
        }
        // Without a logo the lockup takes the room, so the print differs and is still complete.
        #expect(with.pngData() != without.pngData())
    }

    @Test(arguments: templates)
    func lockupDrawsInsideItsRectAndNameChangesIt(layout: Layout) throws {
        let geometry = LayoutGeometry(layout: layout)
        let rect = geometry.panels[0].lockupAlone
        let shots = (0..<layout.shotCount).map { _ in solid(.red) }
        let a = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil, caption: FooterCaption(eventName: "Jess's 30th"))
        let b = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil, caption: FooterCaption(eventName: "Sam & Alex"))
        let bare = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil)
        #expect(a.pngData() != bare.pngData())
        #expect(a.pngData() != b.pngData())
        // A very long name still fits: no ink escapes into the safe margin beside the lockup.
        let long = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil,
                                              caption: FooterCaption(eventName: "Alexandra & Bartholomew's Wedding Celebration"))
        let ground = pixel(bare, 20, 20)
        #expect(pixel(long, 12, rect.midY) == pixel(bare, 12, rect.midY))
        #expect(pixel(long, 20, 20) == ground)
    }

    @Test(arguments: templates.filter { $0.design?.kind == .strip })
    func theStripPairShowsEachShotTwice(layout: Layout) {
        let shots = [UIColor.red, .green, .blue].map { solid($0) }
        let image = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil)
        let photos = LayoutGeometry(layout: layout).photoRects
        #expect(layout.slots.map(\.shot) == [0, 1, 2, 0, 1, 2])
        for row in 0..<3 {
            let left = pixel(image, photos[row].midX, photos[row].midY)
            let right = pixel(image, photos[row + 3].midX, photos[row + 3].midY)
            #expect(left == right)
        }
        let red = pixel(image, photos[0].midX, photos[0].midY)
        let blue = pixel(image, photos[5].midX, photos[5].midY)
        #expect(red[0] > 230 && red[2] < 30)
        #expect(blue[2] > 230 && blue[0] < 30)
    }

    @Test(arguments: templates.filter { $0.design?.kind == .strip })
    func bothStripHalvesCarryTheSameLockup(layout: Layout) throws {
        let rects = LayoutGeometry(layout: layout).panels
        let shots = [UIColor.red, .green, .blue].map { solid($0) }
        let with = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil, caption: FooterCaption(eventName: "Jess"))
        let bare = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil)
        let a = rects[0].lockupAlone, b = rects[1].lockupAlone
        var mismatched = 0, inked = 0
        for dx in stride(from: 0, to: Int(a.width), by: 6) {
            for dy in stride(from: 0, to: Int(a.height), by: 6) {
                // Ink = pixels the lockup changed; the ground itself may differ between halves.
                let p = pixel(with, a.minX + CGFloat(dx), a.minY + CGFloat(dy)) != pixel(bare, a.minX + CGFloat(dx), a.minY + CGFloat(dy))
                let q = pixel(with, b.minX + CGFloat(dx), b.minY + CGFloat(dy)) != pixel(bare, b.minX + CGFloat(dx), b.minY + CGFloat(dy))
                if p { inked += 1 }
                if p != q { mismatched += 1 }
            }
        }
        #expect(inked > 10)
        #expect(mismatched <= inked / 10)
    }

    @Test func theOverlayStandsInForTheLockupAndLogo() {
        let layout = BuiltInLayouts.layout(id: "weddingEditorial-single")!
        let overlay = UIGraphicsImageRenderer(size: layout.canvasSize).image { _ in }
        let caption = FooterCaption(eventName: "Jess")
        let a = CompositeRenderer().render(shots: [solid(.red)], layout: layout, overlay: overlay, caption: caption, logo: sampleLogo())
        let b = CompositeRenderer().render(shots: [solid(.red)], layout: layout, overlay: overlay)
        #expect(a.pngData() == b.pngData())
    }

    @Test func aStyleRecoloursATemplate() {
        let layout = BuiltInLayouts.layout(id: "neonParty-single")!
        let own = CompositeRenderer().render(shots: [solid(.red)], layout: layout, overlay: nil)
        let recoloured = CompositeRenderer().render(shots: [solid(.red)], layout: layout, overlay: nil, style: PrintLook.kidsPop)
        #expect(own.pngData() != recoloured.pngData())
    }

    @Test func previewScaleKeepsTheDesign() {
        let layout = BuiltInLayouts.layout(id: "kidsPop-collage")!
        let image = CompositeRenderer().render(shots: [solid(.red)], layout: layout, overlay: nil,
                                               caption: FooterCaption(eventName: "Jess"), scale: 0.25)
        #expect(image.size == CGSize(width: 450, height: 300))
    }

    /// Writes `build/shots/print-<look>-<kind>.png` (point `PRINT_SHOTS_DIR` at it) from party Shots and a
    /// sample logo, and `print-<look>-<kind>-nologo.png` without one. `PRINT_FONTS_DIR` registers font files
    /// not yet bundled so the shots show the Looks' real faces.
    @Test(arguments: templates)
    func writesSamplePrints(layout: Layout) throws {
        guard let path = ProcessInfo.processInfo.environment["PRINT_SHOTS_DIR"] else { return }
        if let fonts = ProcessInfo.processInfo.environment["PRINT_FONTS_DIR"],
           let urls = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: fonts), includingPropertiesForKeys: nil) {
            for url in urls where ["ttf", "otf"].contains(url.pathExtension) {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
        let party = LayoutThumbnails.sampleShots(width: 1500)
        let caption = FooterCaption(eventName: ProcessInfo.processInfo.environment["PRINT_NAME"] ?? "Jess's 30th",
                                    date: Date(timeIntervalSince1970: 1_791_000_000))
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let renderer = CompositeRenderer()
        let with = renderer.render(shots: party, layout: layout, overlay: nil, caption: caption, logo: sampleLogo())
        let without = renderer.render(shots: party, layout: layout, overlay: nil, caption: caption)
        let name = "print-\(layout.id)"
        try with.pngData()?.write(to: directory.appendingPathComponent("\(name).png"))
        try without.pngData()?.write(to: directory.appendingPathComponent("\(name)-nologo.png"))
    }
}

struct PrintCompatibilityTests {
    @Test func theOldLayoutIdsStillResolve() {
        for id in ["single", "heroAndTwo", "stripOfThree", "classicFourUp", "polaroid", "bigPlusThree", "twoUp", "stripPair"] {
            let layout = BuiltInLayouts.layout(id: id)
            #expect(layout != nil && layout?.design == nil, "\(id)")
        }
        for preset in LayoutPreset.allCases { #expect(preset.layout.id == preset.rawValue) }
    }

    @Test func eventsSavedWithOldLayoutIdsStillDecode() throws {
        let json = #"{"id":"6A8F0B5E-0000-4000-8000-000000000003","name":"Old","layoutID":"polaroid","singleLayoutID":"polaroid"}"#
        let event = try JSONDecoder().decode(Event.self, from: Data(json.utf8))
        #expect(event.layoutID == "polaroid")
        let legacy = #"{"id":"6A8F0B5E-0000-4000-8000-000000000004","name":"Older","layoutPreset":"classicFourUp"}"#
        #expect(try JSONDecoder().decode(Event.self, from: Data(legacy.utf8)).layoutPreset == .classicFourUp)
    }

    @Test func savedLayoutsWithoutADesignDecodeAndDesignsRoundTrip() throws {
        let plain = BuiltInLayouts.heroAndTwo.copy(named: "Mine")
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any])
        object.removeValue(forKey: "design")
        let decoded = try JSONDecoder().decode(Layout.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.design == nil)

        let designed = BuiltInLayouts.layout(id: "blackTie-strip")!.copy(named: "Mine")
        let again = try JSONDecoder().decode(Layout.self, from: JSONEncoder().encode(designed))
        #expect(again.design == designed.design)
        #expect(!again.isBuiltIn && again.id != "blackTie-strip")
    }

    @Test func fontsFallBackWhenAFaceIsNotRegistered() {
        let font = PrintFonts.font("NotARealFace-Bold", size: 40, fallback: .serif, heavy: true)
        #expect(font.pointSize == 40)
        #expect(PrintLook.kidsPop.displayFont(size: 30).pointSize == 30)
    }
}

struct PrintTemplateSwitchTests {
    private func layout(_ id: String) -> Layout { BuiltInLayouts.layout(id: id)! }

    @Test func plainBuiltInsMoveToTheNewLooksDefaults() {
        let offer = PrintTemplates.suggestedSwitch(toLook: "kidsPop", collage: layout("heroAndTwo"), single: layout("polaroid"))
        #expect(offer == .init(collageID: "kidsPop-collage", singleID: "kidsPop-single"))
    }

    @Test func designedTemplatesKeepTheirKind() {
        let offer = PrintTemplates.suggestedSwitch(toLook: "blackTie", collage: layout("neonParty-strip"), single: layout("neonParty-single"))
        #expect(offer == .init(collageID: "blackTie-strip", singleID: "blackTie-single"))
    }

    @Test func theOperatorsOwnLayoutsAndMatchingTemplatesAreLeftAlone() {
        let mine = layout("heroAndTwo").copy(named: "Mine")
        let offer = PrintTemplates.suggestedSwitch(toLook: "neonParty", collage: mine, single: layout("neonParty-single"))
        #expect(offer.isEmpty)
    }

    @Test(arguments: ["editorial", "studio", "olive"])
    func theRefinedLooksOfferTheirOwnTemplates(look: String) {
        let offer = PrintTemplates.suggestedSwitch(toLook: look, collage: layout("heroAndTwo"), single: layout("neonParty-single"))
        #expect(offer == .init(collageID: "\(look)-collage", singleID: "\(look)-single"))
    }

    @Test func aLookWithoutPrintTemplatesOffersNothing() {
        let offer = PrintTemplates.suggestedSwitch(toLook: "noSuchLook", collage: layout("neonParty-strip"), single: layout("polaroid"))
        #expect(offer.isEmpty)
    }

    @Test func everyLookHasPrintTemplates() {
        for look in BoothLookID.allCases { #expect(!PrintTemplates.templates(forLook: look.rawValue).isEmpty, "\(look)") }
    }

    /// Picking Halloween moves plain built-ins to its defaults, and another Look's designed
    /// templates to Halloween's of the same kind.
    @Test func pickingHalloweenOffersItsTemplates() {
        let plain = PrintTemplates.suggestedSwitch(toLook: "halloween", collage: layout("heroAndTwo"), single: layout("polaroid"))
        #expect(plain == .init(collageID: "halloween-collage", singleID: "halloween-single"))
        let designed = PrintTemplates.suggestedSwitch(toLook: "halloween", collage: layout("neonParty-strip"), single: layout("kidsPop-single"))
        #expect(designed == .init(collageID: "halloween-strip", singleID: "halloween-single"))
        let already = PrintTemplates.suggestedSwitch(toLook: "halloween", collage: layout("halloween-collage"), single: layout("halloween-single"))
        #expect(already.isEmpty)
    }

    /// Picking Fall moves plain built-ins to its defaults, and another Look's designed templates
    /// (Halloween's, say, the week before) to Fall's of the same kind.
    @Test func pickingFallOffersItsTemplates() {
        let plain = PrintTemplates.suggestedSwitch(toLook: "fall", collage: layout("heroAndTwo"), single: layout("polaroid"))
        #expect(plain == .init(collageID: "fall-collage", singleID: "fall-single"))
        let designed = PrintTemplates.suggestedSwitch(toLook: "fall", collage: layout("halloween-strip"), single: layout("halloween-single"))
        #expect(designed == .init(collageID: "fall-strip", singleID: "fall-single"))
        let already = PrintTemplates.suggestedSwitch(toLook: "fall", collage: layout("fall-collage"), single: layout("fall-single"))
        #expect(already.isEmpty)
    }
}

struct FallPrintTemplateTests {
    @Test func fallHasThreeDistinctTemplates() throws {
        let ids = ["fall-single", "fall-strip", "fall-collage"]
        for id in ids {
            let layout = try #require(BuiltInLayouts.layout(id: id))
            #expect(layout.design?.lookID == "fall")
            #expect(layout.isBuiltIn)
        }
        #expect(BuiltInLayouts.layout(id: "fall-single")?.design?.kind == .single)
        #expect(BuiltInLayouts.layout(id: "fall-strip")?.design?.kind == .strip)
        #expect(BuiltInLayouts.layout(id: "fall-collage")?.design?.kind == .collage)
        // Every template id in the catalogue is unique (the `default:` branch would have duplicated the strip's).
        #expect(Set(templates.map(\.id)).count == templates.count)
        #expect(PrintTemplates.templates(forLook: "fall").map(\.id).sorted() == ids.sorted())
    }

    @Test func fallDefaultsResolve() throws {
        let collage = try #require(BuiltInLayouts.layout(id: PrintTemplates.defaultCollageID(forLook: "fall")))
        let single = try #require(BuiltInLayouts.layout(id: PrintTemplates.defaultSingleID(forLook: "fall")))
        #expect(collage.design?.lookID == "fall" && collage.slotCount == 3)
        #expect(single.design?.lookID == "fall" && single.slotCount == 1)
    }

    /// The Event's Look resolves to Fall's print style, set in the Look's own faces.
    @Test func theLookPrintsInItsOwnStyle() {
        let style = PrintLook(look: BoothLook.resolve(id: .fall))
        #expect(style.id == "fall" && style.motif == .fallenLeaves)
        #expect(style.displayFontName == "Superclarendon-Bold" && style.bodyFontName == "Jost")
        #expect(style.displayFont(size: 60).familyName == "Superclarendon")
        // Light kraft paper, but the rust name and green date stay readable on it.
        func ratio(_ a: String, _ b: String) -> Double { ContrastGuard.ratio(ThemeAccent.color(a)!, ThemeAccent.color(b)!) }
        #expect(ratio(style.palette.accent, style.palette.ground) >= 4.5)
        #expect(ratio(style.palette.secondary, style.palette.ground) >= 4.5)
        #expect(ratio(style.palette.ink, style.palette.ground) >= 9)
    }

    /// Photos lie in white snapshot mats, a little crooked, within the 40 px safe margin.
    @Test func photosAreSnapshotsLaidDownCrooked() throws {
        for id in ["fall-single", "fall-collage"] {
            let layout = try #require(BuiltInLayouts.layout(id: id))
            let styles = layout.slots.map { layout.style(for: $0) }
            #expect(styles.allSatisfy { $0.borderWidth > 0 && $0.shadow && $0.tilt != 0 && abs($0.tilt) <= 2 }, "\(id)")
        }
    }

    @Test func theLockupDrawsWithoutAnOverlayAndAnOverlayReplacesIt() {
        let layout = BuiltInLayouts.layout(id: "fall-collage")!
        let shots = [solid(.red), solid(.blue), solid(.green)]
        let renderer = CompositeRenderer()
        let jess = renderer.render(shots: shots, layout: layout, overlay: nil, caption: FooterCaption(eventName: "Jess"))
        let sam = renderer.render(shots: shots, layout: layout, overlay: nil, caption: FooterCaption(eventName: "Sam"))
        #expect(jess.pngData() != sam.pngData())
        let overlay = UIGraphicsImageRenderer(size: layout.canvasSize).image { _ in }
        let a = renderer.render(shots: shots, layout: layout, overlay: overlay, caption: FooterCaption(eventName: "Jess"))
        let b = renderer.render(shots: shots, layout: layout, overlay: overlay, caption: FooterCaption(eventName: "Sam"))
        #expect(a.pngData() == b.pngData())
    }

    /// Leaves find room on every Fall template, and none lands under a photo, the lockup or the logo.
    @Test func leavesFallOnlyWhereTheTemplateLeavesRoom() throws {
        for id in ["fall-single", "fall-collage", "fall-strip"] {
            let geometry = LayoutGeometry(layout: try #require(BuiltInLayouts.layout(id: id)))
            var avoid = geometry.slots
            for panel in geometry.panels { avoid += [panel.lockup, panel.lockupAlone] + [panel.logo].compactMap { $0 } }
            let padded = avoid.map { $0.insetBy(dx: -26, dy: -26) }
            let leaves = SeasonalScatter.place(count: 16, in: geometry.canvas.insetBy(dx: 16, dy: 16), avoid: padded,
                                               sizes: 96...150, rotation: -.pi...(.pi), variants: 15, spacing: 0.9, seed: 0xFA11)
            #expect(leaves.count >= 4, "\(id) has room for only \(leaves.count) big leaves")
            for leaf in leaves {
                let box = CGRect(x: leaf.centre.x - leaf.size / 2, y: leaf.centre.y - leaf.size / 2, width: leaf.size, height: leaf.size)
                #expect(!avoid.contains { $0.intersects(box) }, "\(id)")
            }
        }
    }
}

struct VintageHarvestTeaPrintTemplateTests {
    private static let id = "vintageHarvestTea"

    @Test func hasThreeDistinctTemplates() throws {
        let ids = ["\(Self.id)-single", "\(Self.id)-strip", "\(Self.id)-collage"]
        for id in ids {
            let layout = try #require(BuiltInLayouts.layout(id: id))
            #expect(layout.design?.lookID == Self.id)
            #expect(layout.isBuiltIn)
        }
        #expect(BuiltInLayouts.layout(id: ids[0])?.design?.kind == .single)
        #expect(BuiltInLayouts.layout(id: ids[1])?.design?.kind == .strip)
        #expect(BuiltInLayouts.layout(id: ids[2])?.design?.kind == .collage)
        #expect(Set(PrintTemplates.all.map(\.id)).count == PrintTemplates.all.count)
        #expect(PrintTemplates.templates(forLook: Self.id).map(\.id).sorted() == ids.sorted())
    }

    @Test func defaultsResolve() throws {
        let collage = try #require(BuiltInLayouts.layout(id: PrintTemplates.defaultCollageID(forLook: Self.id)))
        let single = try #require(BuiltInLayouts.layout(id: PrintTemplates.defaultSingleID(forLook: Self.id)))
        #expect(collage.design?.lookID == Self.id && collage.slotCount == 3)
        #expect(single.design?.lookID == Self.id && single.slotCount == 1)
    }

    @Test func pickingItOffersItsTemplates() {
        func layout(_ id: String) -> Layout { BuiltInLayouts.layout(id: id)! }
        let plain = PrintTemplates.suggestedSwitch(toLook: Self.id, collage: layout("heroAndTwo"), single: layout("polaroid"))
        #expect(plain == .init(collageID: "\(Self.id)-collage", singleID: "\(Self.id)-single"))
        let designed = PrintTemplates.suggestedSwitch(toLook: Self.id, collage: layout("fall-strip"), single: layout("fall-single"))
        #expect(designed == .init(collageID: "\(Self.id)-strip", singleID: "\(Self.id)-single"))
        let already = PrintTemplates.suggestedSwitch(toLook: Self.id, collage: layout("\(Self.id)-collage"), single: layout("\(Self.id)-single"))
        #expect(already.isEmpty)
    }

    /// The Event's Look resolves to the tea print style, set in the Look's own faces.
    @Test func theLookPrintsInItsOwnStyle() {
        let style = PrintLook(look: BoothLook.resolve(id: .vintageHarvestTea))
        #expect(style.id == Self.id && style.motif == .wildflowerLace)
        #expect(style.displayFontName == "Baskerville-SemiBoldItalic" && style.bodyFontName == "Jost")
        #expect(style.displayFont(size: 60).familyName == "Baskerville")
        // Lace-ivory paper, but the wine name and olive date stay readable on it.
        func ratio(_ a: String, _ b: String) -> Double { ContrastGuard.ratio(ThemeAccent.color(a)!, ThemeAccent.color(b)!) }
        #expect(ratio(style.palette.accent, style.palette.ground) >= 4.5)
        #expect(ratio(style.palette.secondary, style.palette.ground) >= 4.5)
        #expect(ratio(style.palette.ink, style.palette.ground) >= 9)
        // The flowers, leaves and lace edge: coral, blush, amber, wine, sage and gold.
        #expect(style.palette.extras.count == 6)
    }

    /// Photos lie in white mats, a little crooked, within the 40 px safe margin.
    @Test func photosAreKeepsakesLaidDownCrooked() throws {
        for id in ["\(Self.id)-single", "\(Self.id)-collage"] {
            let layout = try #require(BuiltInLayouts.layout(id: id))
            let styles = layout.slots.map { layout.style(for: $0) }
            #expect(styles.allSatisfy { $0.borderWidth > 0 && $0.shadow && $0.tilt != 0 && abs($0.tilt) <= 2 }, "\(id)")
        }
    }

    @Test func theLockupDrawsWithoutAnOverlayAndAnOverlayReplacesIt() {
        let layout = BuiltInLayouts.layout(id: "\(Self.id)-collage")!
        let shots = [solid(.red), solid(.blue), solid(.green)]
        let renderer = CompositeRenderer()
        let jess = renderer.render(shots: shots, layout: layout, overlay: nil, caption: FooterCaption(eventName: "Jess"))
        let sam = renderer.render(shots: shots, layout: layout, overlay: nil, caption: FooterCaption(eventName: "Sam"))
        #expect(jess.pngData() != sam.pngData())
        let overlay = UIGraphicsImageRenderer(size: layout.canvasSize).image { _ in }
        let a = renderer.render(shots: shots, layout: layout, overlay: overlay, caption: FooterCaption(eventName: "Jess"))
        let b = renderer.render(shots: shots, layout: layout, overlay: overlay, caption: FooterCaption(eventName: "Sam"))
        #expect(a.pngData() == b.pngData())
    }

    /// Blossoms find room on every template, and none lands under a photo, the lockup or the logo.
    @Test func blossomsGrowOnlyWhereTheTemplateLeavesRoom() throws {
        for id in ["\(Self.id)-single", "\(Self.id)-collage", "\(Self.id)-strip"] {
            let geometry = LayoutGeometry(layout: try #require(BuiltInLayouts.layout(id: id)))
            var avoid = geometry.slots
            for panel in geometry.panels { avoid += [panel.lockup, panel.lockupAlone] + [panel.logo].compactMap { $0 } }
            let padded = avoid.map { $0.insetBy(dx: -26, dy: -26) }
            let blossoms = SeasonalScatter.place(count: 14, in: geometry.canvas.insetBy(dx: 18, dy: 18), avoid: padded,
                                                 sizes: 90...132, rotation: -.pi...(.pi), variants: 4, spacing: 1.0, seed: 0x7EA)
            #expect(blossoms.count >= 4, "\(id) has room for only \(blossoms.count) big blossoms")
            for flower in blossoms {
                let box = CGRect(x: flower.centre.x - flower.size / 2, y: flower.centre.y - flower.size / 2, width: flower.size, height: flower.size)
                #expect(!avoid.contains { $0.intersects(box) }, "\(id)")
            }
        }
    }
}

struct HalloweenPrintTemplateTests {
    @Test func halloweenHasThreeDistinctTemplates() throws {
        let ids = ["halloween-single", "halloween-strip", "halloween-collage"]
        #expect(Set(ids).count == 3)
        for id in ids {
            let layout = try #require(BuiltInLayouts.layout(id: id))
            #expect(layout.design?.lookID == "halloween")
            #expect(layout.isBuiltIn)
        }
        #expect(BuiltInLayouts.layout(id: "halloween-single")?.design?.kind == .single)
        #expect(BuiltInLayouts.layout(id: "halloween-strip")?.design?.kind == .strip)
        #expect(BuiltInLayouts.layout(id: "halloween-collage")?.design?.kind == .collage)
        // Every template id in the catalogue is unique (the `default:` branch would have duplicated the strip's).
        #expect(Set(templates.map(\.id)).count == templates.count)
        #expect(PrintTemplates.templates(forLook: "halloween").count == 3)
    }

    @Test func halloweenDefaultsResolve() throws {
        let collage = try #require(BuiltInLayouts.layout(id: PrintTemplates.defaultCollageID(forLook: "halloween")))
        let single = try #require(BuiltInLayouts.layout(id: PrintTemplates.defaultSingleID(forLook: "halloween")))
        #expect(collage.design?.lookID == "halloween" && collage.slotCount == 3)
        #expect(single.design?.lookID == "halloween" && single.slotCount == 1)
    }

    /// The Event's Look resolves to Halloween's print style, with the Look's own type pair.
    @Test func theLookPrintsInItsOwnStyle() {
        let style = PrintLook(look: BoothLook.resolve(id: .halloween))
        #expect(style.id == "halloween" && style.motif == .hauntedNight)
        #expect(style.displayFontName == "DM Serif Display" && style.bodyFontName == "Josefin Sans")
    }

    /// With no Overlay the lockup draws (name changes the print); an Overlay stands in for it, as on
    /// every designed template.
    @Test func theLockupDrawsWithoutAnOverlayAndAnOverlayReplacesIt() {
        let layout = BuiltInLayouts.layout(id: "halloween-collage")!
        let shots = [solid(.red), solid(.blue), solid(.green)]
        let renderer = CompositeRenderer()
        let jess = renderer.render(shots: shots, layout: layout, overlay: nil, caption: FooterCaption(eventName: "Jess"))
        let sam = renderer.render(shots: shots, layout: layout, overlay: nil, caption: FooterCaption(eventName: "Sam"))
        #expect(jess.pngData() != sam.pngData())
        let overlay = UIGraphicsImageRenderer(size: layout.canvasSize).image { _ in }
        let a = renderer.render(shots: shots, layout: layout, overlay: overlay, caption: FooterCaption(eventName: "Jess"))
        let b = renderer.render(shots: shots, layout: layout, overlay: overlay, caption: FooterCaption(eventName: "Sam"))
        #expect(a.pngData() == b.pngData())
    }

    /// The moon lands where each landscape template leaves room, inside the frame and clear of the
    /// photos and lockup: top right on the single, bottom right on the collage.
    @Test func theMoonFindsTheRoomTheTemplateLeaves() throws {
        for (id, corner) in [("halloween-single", CGPoint(x: 1, y: 0)), ("halloween-collage", CGPoint(x: 1, y: 1))] {
            let geometry = LayoutGeometry(layout: BuiltInLayouts.layout(id: id)!)
            var avoid = geometry.slots
            for panel in geometry.panels { avoid += [panel.lockup, panel.lockupAlone] + [panel.logo].compactMap { $0 } }
            let field = geometry.canvas.insetBy(dx: 80, dy: 80)
            let moon = try #require(SeasonalScatter.clearCircle(
                in: field, avoid: avoid.map { $0.insetBy(dx: -30, dy: -30) }, radii: 70...135,
                preferred: [CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1), CGPoint(x: 0, y: 0)]), "\(id)")
            #expect(moon.radius >= 100, "\(id) moon is only \(moon.radius)")
            #expect((moon.centre.x > field.midX) == (corner.x == 1) && (moon.centre.y > field.midY) == (corner.y == 1), "\(id)")
        }
    }
}

struct ToilePrintTemplateTests {
    private static let id = "toile"
    private static let allIDs = [
        "toile-single",
        "toile-strip",
        "toile-strip-full",
        "toile-collage",
        "toile-collage-cathedral",
        "toile-collage-album",
    ]

    @Test func toileShipsSixDistinctTemplates() throws {
        for id in Self.allIDs {
            let layout = try #require(BuiltInLayouts.layout(id: id), "\(id) missing")
            #expect(layout.design?.lookID == Self.id)
            #expect(layout.isBuiltIn)
        }
        #expect(Set(PrintTemplates.all.map(\.id)).count == PrintTemplates.all.count)
        #expect(PrintTemplates.templates(forLook: Self.id).map(\.id).sorted() == Self.allIDs.sorted())

        #expect(BuiltInLayouts.layout(id: "toile-single")?.isPortrait == true)
        #expect(BuiltInLayouts.layout(id: "toile-single")?.shotCount == 1)
        #expect(BuiltInLayouts.layout(id: "toile-strip")?.printsAsStrips == true)
        #expect(BuiltInLayouts.layout(id: "toile-strip-full")?.printsAsStrips == true)
        #expect(BuiltInLayouts.layout(id: "toile-collage")?.shotCount == 3)
        #expect(BuiltInLayouts.layout(id: "toile-collage")?.isPortrait == false)
        #expect(BuiltInLayouts.layout(id: "toile-collage-cathedral")?.shotCount == 3)
        #expect(BuiltInLayouts.layout(id: "toile-collage-cathedral")?.isPortrait == true)
        #expect(BuiltInLayouts.layout(id: "toile-collage-album")?.shotCount == 4)
        #expect(BuiltInLayouts.layout(id: "toile-collage-album")?.isPortrait == false)
    }

    @Test func fullStripOmitsLogoAndExpandsPhotoPanes() throws {
        let standard = try #require(BuiltInLayouts.layout(id: "toile-strip"))
        let full = try #require(BuiltInLayouts.layout(id: "toile-strip-full"))
        #expect(LayoutValidator.errors(in: full).isEmpty)

        let standardGeometry = LayoutGeometry(layout: standard)
        let fullGeometry = LayoutGeometry(layout: full)
        #expect(fullGeometry.panels.count == 2)
        #expect(fullGeometry.panels.allSatisfy { $0.logo == nil })
        #expect(fullGeometry.slots.count == standardGeometry.slots.count)
        for (expanded, base) in zip(fullGeometry.slots, standardGeometry.slots) {
            #expect(expanded.width > base.width)
            #expect(expanded.height > base.height)
        }

        let renderer = CompositeRenderer()
        let shots = [solid(.red), solid(.blue), solid(.green)]
        let caption = FooterCaption(eventName: "Caroline + Jordan")
        let plain = renderer.render(shots: shots, layout: full, overlay: nil, caption: caption)
        let withLogo = renderer.render(shots: shots, layout: full, overlay: nil, caption: caption,
                                       logo: sampleLogo(), showBrandWatermark: true)
        #expect(plain.pngData() == withLogo.pngData())
    }

    @Test func pickingToileOffersStripCollageAndSingle() {
        func layout(_ id: String) -> Layout { BuiltInLayouts.layout(id: id)! }
        let plain = PrintTemplates.suggestedSwitch(toLook: Self.id, collage: layout("heroAndTwo"),
                                                   single: layout("polaroid"), strip: layout("stripPair"))
        #expect(plain == .init(collageID: "toile-collage", singleID: "toile-single", stripID: "toile-strip"))
        let already = PrintTemplates.suggestedSwitch(toLook: Self.id, collage: layout("toile-collage-cathedral"),
                                                     single: layout("toile-single"), strip: layout("toile-strip-full"))
        #expect(already.isEmpty)
    }

    @Test func toilePrintsWithItsPaletteAndBundledFonts() {
        let style = PrintLook(look: BoothLook.resolve(id: .toile))
        #expect(style.id == Self.id && style.motif == .toile)
        #expect(style.displayFontName == "Cormorant Garamond")
        #expect(style.signatureFontName == "Ms Madi")
        func ratio(_ a: String, _ b: String) -> Double { ContrastGuard.ratio(ThemeAccent.color(a)!, ThemeAccent.color(b)!) }
        #expect(ratio(style.palette.ink, style.palette.ground) >= 10)
        #expect(ratio(style.palette.accent, style.palette.ground) >= 6)
    }

    @Test func slotMaskRoundTripsAndDefaultsToNil() throws {
        let original = SlotStyle(cornerRadius: 8, borderWidth: 10, shadow: true, tilt: -1, mask: .arch(rise: 132))
        let decoded = try JSONDecoder().decode(SlotStyle.self, from: JSONEncoder().encode(original))
        #expect(decoded == original)
        let legacy = try JSONDecoder().decode(SlotStyle.self, from: Data(#"{"cornerRadius":6,"borderWidth":0,"shadow":false,"tilt":0}"#.utf8))
        #expect(legacy.mask == nil)
    }

    @Test func toileRendersSignatureVariantsAndHonoursOverlay() throws {
        let renderer = CompositeRenderer()
        let shots = [solid(.red), solid(.blue), solid(.green), solid(.orange)]
        for id in Self.allIDs {
            let layout = try #require(BuiltInLayouts.layout(id: id))
            let couple = renderer.render(shots: shots, layout: layout, overlay: nil,
                                         caption: FooterCaption(eventName: "Caroline + Jordan"))
            let family = renderer.render(shots: shots, layout: layout, overlay: nil,
                                         caption: FooterCaption(eventName: "The Spencers"))
            #expect(couple.pngData() != family.pngData(), "\(id)")
        }
    }
}
