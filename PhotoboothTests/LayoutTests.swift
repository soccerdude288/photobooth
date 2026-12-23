import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

private func solid(_ color: UIColor, size: CGSize = CGSize(width: 300, height: 200), opaque: Bool = true) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = opaque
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

private func isRed(_ p: [UInt8]) -> Bool { p[0] > 230 && p[1] < 30 && p[2] < 30 }

/// A one-slot landscape Layout on a plain white background for renderer tests.
private func testLayout(slot: CGRect = CGRect(x: 400, y: 300, width: 600, height: 400), style: SlotStyle = SlotStyle()) -> Layout {
    let canvas = CGSize(width: 1800, height: 1200)
    return Layout(id: "t", name: "t", background: LayoutBackground(colorHex: "#FFFFFF"), slotStyle: style,
                  slots: [LayoutSlot(rect: LayoutGeometry.normalized(slot, canvas: canvas), shot: 0)])
}

struct FullBleedLogoTests {
    @Test(arguments: [BuiltInLayouts.fullBleedLogo, BuiltInLayouts.fullBleedLogoPortrait])
    func thePhotoReachesThePageEdgeAndTheLogoSitsInTheCorner(layout: Layout) throws {
        let logo = solid(.blue, size: CGSize(width: 200, height: 200))
        let image = CompositeRenderer().render(shots: [solid(.red)], layout: layout, overlay: nil,
                                               caption: FooterCaption(eventName: "Jess"), logo: logo)
        let size = layout.canvasSize
        // Edge to edge: no 40 px margin.
        for (x, y) in [(1.0, 1.0), (size.width - 2, 1.0), (1.0, size.height - 2)] { #expect(isRed(pixel(image, x, y))) }
        // The logo is aspect-fit to the bottom-right of its spot, inside the safe area.
        let spot = try #require(LayoutGeometry(layout: layout).logoRect)
        #expect(spot.maxX <= size.width - 40 && spot.maxY <= size.height - 40)
        let blue = pixel(image, spot.maxX - 20, spot.maxY - 20)
        #expect(blue[2] > 200 && blue[0] < 60)
        // No name or date anywhere: the Layout has no captions.
        #expect(layout.texts.isEmpty && layout.design == nil)
        if let path = ProcessInfo.processInfo.environment["LAYOUT_SHOTS_DIR"] {
            // Through the same import an Operator's upload takes (trimmed, capped at 1200 px).
            let mark = ProcessInfo.processInfo.environment["LAYOUT_SAMPLE_LOGO"]
                .flatMap { FileManager.default.contents(atPath: $0) }.flatMap(HostLogoImport.pngData(from:)).flatMap(UIImage.init(data:))
                ?? UIGraphicsImageRenderer(size: CGSize(width: 300, height: 180)).image { _ in
                ("A&M" as NSString).draw(at: CGPoint(x: 10, y: 20), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 120, weight: .heavy), .foregroundColor: UIColor.white])
            }
            let sample = CompositeRenderer().render(shots: LayoutThumbnails.sampleShots(), layout: layout, overlay: nil,
                                                    caption: FooterCaption(eventName: "Alex & Morgan"), logo: mark)
            try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            try? sample.pngData()?.write(to: URL(fileURLWithPath: path).appendingPathComponent("logo-\(layout.id).png"))
        }
    }

    @Test func withoutALogoOrWithAnOverlayItIsJustThePhoto() throws {
        let layout = BuiltInLayouts.fullBleedLogo
        let spot = try #require(LayoutGeometry(layout: layout).logoRect)
        let bare = CompositeRenderer().render(shots: [solid(.red)], layout: layout, overlay: nil, logo: nil)
        #expect(isRed(pixel(bare, spot.maxX - 20, spot.maxY - 20)))
        let clear = solid(.clear, size: layout.canvasSize, opaque: false)
        let overlaid = CompositeRenderer().render(shots: [solid(.red)], layout: layout, overlay: clear,
                                                  logo: solid(.blue))
        #expect(isRed(pixel(overlaid, spot.maxX - 20, spot.maxY - 20)))
    }
}

struct PlainLayoutTests {
    @Test(arguments: [BuiltInLayouts.fullBleed, BuiltInLayouts.fullBleedPortrait])
    func aFullPhotoIsJustThePhotoEvenWithALogo(layout: Layout) {
        let image = CompositeRenderer().render(shots: [solid(.red)], layout: layout, overlay: nil,
                                               caption: FooterCaption(eventName: "Jess"), logo: solid(.blue))
        let size = layout.canvasSize
        for (x, y) in [(1.0, 1.0), (size.width - 2, 1.0), (1.0, size.height - 2), (size.width - 60, size.height - 60)] {
            #expect(isRed(pixel(image, x, y)))
        }
        #expect(layout.texts.isEmpty && layout.logo == nil && layout.design == nil && layout.slotCount == 1)
    }

    @Test func thePlainStripPairIsAStripWithOnlyPhotos() {
        let layout = BuiltInLayouts.plainStripPair
        #expect(layout.printsAsStrips && layout.isPortrait)
        #expect(layout.texts.isEmpty && layout.logo == nil && layout.design == nil)
        #expect(layout.shotCount == 3 && layout.slots.count == 6)
        #expect(BuiltInLayouts.layout(id: "plainStripPair") == layout)
    }
}

struct HostLogoImportTests {
    @Test func aClearMarginIsTrimmedOffOnImport() throws {
        // A 40×20 mark in the middle of a 200×100 transparent canvas.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let padded = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 100), format: format).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 120, y: 30, width: 40, height: 20))
        }
        let data = try #require(padded.pngData())
        let png = try #require(HostLogoImport.pngData(from: data))
        let logo = try #require(UIImage(data: png))
        #expect(logo.size == CGSize(width: 40, height: 20))
        #expect(pixel(logo, 0, 0)[2] > 200)
    }

    @Test func anOpaqueImageIsKeptWhole() throws {
        let data = try #require(solid(.white).pngData())
        let png = try #require(HostLogoImport.pngData(from: data))
        #expect(UIImage(data: png)?.size == CGSize(width: 300, height: 200))
    }
}

struct BuiltInLayoutTests {
    @Test func catalogueIsCompleteAndStable() {
        #expect(BuiltInLayouts.all.prefix(12).map(\.id) == ["editorialPortrait", "studioDiptych", "oliveTriptych", "galleryFour",
                                                            "single", "heroAndTwo", "stripOfThree", "classicFourUp",
                                                            "polaroid", "bigPlusThree", "twoUp", "stripPair"])
        #expect(Set(BuiltInLayouts.all.map(\.id)).count == 17 + 4 + 39)
        #expect(BuiltInLayouts.all.allSatisfy { $0.isBuiltIn })
        for preset in LayoutPreset.allCases { #expect(BuiltInLayouts.layout(id: preset.rawValue)?.id == preset.rawValue) }
    }

    @Test(arguments: BuiltInLayouts.all)
    func slotsStayInsideTheSafeAreaAndDoNotOverlap(layout: Layout) {
        let geometry = LayoutGeometry(layout: layout)
        let safe = geometry.canvas.insetBy(dx: 40, dy: 40)
        #expect(layout.slotCount >= 1)
        #expect(layout.shotCount <= Layout.maxShots)
        for (i, slot) in geometry.slots.enumerated() {
            #expect(safe.contains(slot) || (layout.slots[i].bleeds && geometry.canvas.contains(slot)))
            #expect(geometry.photoRects[i].width >= 300 && geometry.photoRects[i].height >= 300)
            for later in geometry.slots.dropFirst(i + 1) { #expect(!slot.intersects(later)) }
        }
        for text in geometry.textRects {
            #expect(safe.contains(text))
            for slot in geometry.slots where layout.id != "polaroid" { #expect(!slot.intersects(text)) }
        }
    }

    @Test(arguments: BuiltInLayouts.all)
    func rendersAtCanvasSize(layout: Layout) {
        let shots = (0..<layout.shotCount).map { _ in solid(.red) }
        let image = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil,
                                               caption: FooterCaption(eventName: "Jess"))
        #expect(image.cgImage?.width == Int(layout.canvasSize.width))
        #expect(image.cgImage?.height == Int(layout.canvasSize.height))
        // Every photo slot shows its Shot.
        let geometry = LayoutGeometry(layout: layout)
        for photo in geometry.photoRects { #expect(isRed(pixel(image, photo.midX, photo.midY))) }
        if let path = ProcessInfo.processInfo.environment["LAYOUT_SHOTS_DIR"] {
            let party = LayoutThumbnails.sampleShots()
            let sample = CompositeRenderer().render(shots: party, layout: layout, overlay: nil,
                                                    caption: FooterCaption(eventName: "Alex & Morgan"))
            try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            try? sample.pngData()?.write(to: URL(fileURLWithPath: path).appendingPathComponent("layout-\(layout.id).png"))
        }
    }

    @Test func shotCountsFollowTheSlots() {
        #expect(BuiltInLayouts.polaroid.shotCount == 1)
        #expect(BuiltInLayouts.single.shotCount == 1)
        #expect(BuiltInLayouts.heroAndTwo.shotCount == 3)
        #expect(BuiltInLayouts.bigPlusThree.shotCount == 4)
        #expect(BuiltInLayouts.twoUp.shotCount == 2)
        #expect(BuiltInLayouts.stripPair.slotCount == 6)
        #expect(BuiltInLayouts.stripPair.shotCount == 3)
        #expect(BuiltInLayouts.classicFourUp.shotCount == 4)
    }

    @Test func stripPairShowsEachShotTwice() {
        let layout = BuiltInLayouts.stripPair
        let shots = [UIColor.red, .green, .blue].map { solid($0) }
        let image = CompositeRenderer().render(shots: shots, layout: layout, overlay: nil)
        let photos = LayoutGeometry(layout: layout).photoRects
        for row in 0..<3 {
            let left = pixel(image, photos[row].midX, photos[row].midY)
            let right = pixel(image, photos[row + 3].midX, photos[row + 3].midY)
            #expect(left == right)
        }
    }
}

struct LayoutRendererFeatureTests {
    @Test func slotIsPlacedWhereTheLayoutSays() {
        let image = CompositeRenderer().render(shots: [solid(.red)], layout: testLayout(), overlay: nil)
        #expect(isRed(pixel(image, 700, 500)))
        #expect(isRed(pixel(image, 401, 301)))
        #expect(!isRed(pixel(image, 395, 500)))
        #expect(!isRed(pixel(image, 1005, 500)))
    }

    @Test func offCanvasSlotIsClampedIntoTheSafeArea() {
        var layout = testLayout()
        layout.slots[0].rect = LayoutRect(x: -0.2, y: 0.9, width: 0.9, height: 0.5)
        let geometry = LayoutGeometry(layout: layout)
        #expect(geometry.canvas.insetBy(dx: 40, dy: 40).contains(geometry.slots[0]))
        #expect(geometry.slots[0].maxY == 1160)
        #expect(geometry.slots[0].minX == 40)
    }

    @Test func borderIsWhiteAndPhotoSitsInsideIt() {
        var layout = testLayout(style: SlotStyle(borderWidth: 50, bottomBorderWidth: 120))
        layout.background.colorHex = "#000000"
        let image = CompositeRenderer().render(shots: [solid(.red)], layout: layout, overlay: nil)
        #expect(pixel(image, 420, 500)[0] > 240 && pixel(image, 420, 500)[1] > 240)  // left border, white
        #expect(isRed(pixel(image, 460, 500)))                                       // photo
        #expect(pixel(image, 700, 640)[1] > 240)                                      // thick bottom border
        #expect(isRed(pixel(image, 700, 570)))
        #expect(LayoutGeometry(layout: layout).photoRects[0] == CGRect(x: 450, y: 350, width: 500, height: 230))
    }

    @Test func tiltRotatesTheSlotAboutItsCentre() {
        var layout = testLayout(style: SlotStyle(tilt: 8))
        layout.background.colorHex = "#000000"
        let image = CompositeRenderer().render(shots: [solid(.red)], layout: layout, overlay: nil)
        #expect(isRed(pixel(image, 700, 500)))
        // The unrotated top-left corner is left outside the tilted photo; a point past the rotated corner is covered.
        #expect(!isRed(pixel(image, 402, 302)) || !isRed(pixel(image, 998, 698)))
        let untilted = CompositeRenderer().render(shots: [solid(.red)], layout: testLayout(), overlay: nil)
        #expect(image.pngData() != untilted.pngData())
    }

    @Test func cornerRadiusClipsTheCorner() {
        var layout = testLayout(style: SlotStyle(cornerRadius: 100))
        layout.background.colorHex = "#000000"
        let image = CompositeRenderer().render(shots: [solid(.red)], layout: layout, overlay: nil)
        #expect(!isRed(pixel(image, 402, 302)))
        #expect(isRed(pixel(image, 700, 302)))
    }

    @Test func backgroundColourAndImage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LayoutImg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try solid(.blue, size: CGSize(width: 90, height: 60)).pngData()!.write(to: root.appendingPathComponent("bg.png"))
        var layout = testLayout()
        layout.background.colorHex = "#00FF00"
        let plain = CompositeRenderer().render(shots: [], layout: layout, overlay: nil)
        #expect(pixel(plain, 10, 10)[1] > 240 && pixel(plain, 10, 10)[0] < 20)
        layout.background.imageFileName = "bg.png"
        let withImage = CompositeRenderer().render(shots: [], layout: layout, overlay: nil, images: LayoutImages(directory: root))
        for point in [CGPoint(x: 5, y: 5), CGPoint(x: 1795, y: 1195), CGPoint(x: 900, y: 600)] {
            let p = pixel(withImage, point.x, point.y)
            #expect(p[2] > 240 && p[0] < 20)
        }
    }

    @Test func customTextAndStickerAreDrawn() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LayoutImg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let sticker = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100)).image { context in
            UIColor.red.setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 100, height: 100)).fill()
        }
        try sticker.pngData()!.write(to: root.appendingPathComponent("s.png"))
        var layout = testLayout()
        layout.stickers = [LayoutSticker(imageFileName: "s.png", rect: LayoutGeometry.normalized(CGRect(x: 1300, y: 100, width: 300, height: 300), canvas: layout.canvasSize))]
        layout.texts = [LayoutText(text: "Hello", showDate: false,
                                   rect: LayoutGeometry.normalized(CGRect(x: 300, y: 800, width: 1200, height: 200), canvas: layout.canvasSize),
                                   size: 120)]
        let base = CompositeRenderer().render(shots: [], layout: testLayout(), overlay: nil)
        let image = CompositeRenderer().render(shots: [], layout: layout, overlay: nil, images: LayoutImages(directory: root))
        #expect(isRed(pixel(image, 1450, 250)))                      // sticker centre
        #expect(pixel(image, 1305, 105)[0] > 240 && pixel(image, 1305, 105)[1] > 240) // transparent corner shows background
        #expect(base.pngData() != image.pngData())
        // Custom text draws with no caption and nothing outside its rect.
        let textOnly = layout.stickers.isEmpty ? image : CompositeRenderer().render(shots: [], layout: { var l = layout; l.stickers = []; return l }(), overlay: nil)
        var dark = 0
        for x in stride(from: 300, to: 1500, by: 4) {
            for y in stride(from: 800, to: 1000, by: 4) where pixel(textOnly, CGFloat(x), CGFloat(y))[0] < 100 { dark += 1 }
        }
        #expect(dark > 20)
        #expect(pixel(textOnly, 100, 900)[0] > 240)
    }

    @Test func overlayHidesEventNameTextButNotCustomText() {
        var layout = testLayout()
        layout.texts = [LayoutText(text: nil, rect: LayoutRect(x: 0.1, y: 0.8, width: 0.8, height: 0.15), size: 100)]
        let overlay = UIGraphicsImageRenderer(size: layout.canvasSize).image { _ in }
        let a = CompositeRenderer().render(shots: [], layout: layout, overlay: overlay, caption: FooterCaption(eventName: "Jess"))
        layout.texts = []
        let b = CompositeRenderer().render(shots: [], layout: layout, overlay: overlay)
        #expect(a.pngData() == b.pngData())
    }

    @Test func previewScaleShrinksTheImage() {
        let image = CompositeRenderer().render(shots: [solid(.red)], layout: testLayout(), overlay: nil, scale: 0.5)
        #expect(image.size == CGSize(width: 900, height: 600))
        #expect(isRed(pixel(image, 350, 250)))
    }
}

struct SnapEngineTests {
    let engine = SnapEngine(canvas: CGSize(width: 1800, height: 1200))

    @Test func moveSnapsToGrid() {
        let result = engine.snapMove(CGRect(x: 100, y: 100, width: 300, height: 200), by: CGSize(width: 8, height: -7), others: [])
        #expect(result.rect.minX == 100 && result.rect.minY == 100)
    }

    @Test func moveSnapsToAnotherSlotsEdgeAndShowsAGuide() {
        let other = CGRect(x: 1013, y: 500, width: 300, height: 200)
        let result = engine.snapMove(CGRect(x: 620, y: 90, width: 393, height: 250), by: .zero, others: [other])
        #expect(result.rect.maxX == 1013)
        #expect(result.guides.xs.contains(1013))
    }

    @Test func moveIsClampedToTheSafeArea() {
        let result = engine.snapMove(CGRect(x: 100, y: 100, width: 300, height: 200), by: CGSize(width: -500, height: 5000), others: [])
        #expect(result.rect.minX == 40)
        #expect(result.rect.maxY == 1160)
    }

    @Test func snapsToTheSafeAreaEdge() {
        let result = engine.snapMove(CGRect(x: 42, y: 300, width: 300, height: 200), by: .zero, others: [])
        #expect(result.rect.minX == 40)
        #expect(result.guides.xs.contains(40))
    }

    @Test func snapsToCanvasCentre() {
        let result = engine.snapMove(CGRect(x: 760, y: 300, width: 300, height: 200), by: .zero, others: [])
        #expect(result.rect.midX == 900)
    }

    @Test func resizeKeepsTheOppositeCornerAndHonoursMinimumSize() {
        let rect = CGRect(x: 200, y: 200, width: 400, height: 300)
        let bigger = engine.snapResize(rect, corner: .bottomRight, by: CGSize(width: 202, height: 101), lockAspect: false, others: [])
        #expect(bigger.rect.origin == rect.origin)
        #expect(bigger.rect.maxX == 800 && bigger.rect.maxY == 600)
        let tiny = engine.snapResize(rect, corner: .bottomRight, by: CGSize(width: -380, height: -280), lockAspect: false, others: [])
        #expect(tiny.rect.width >= 120 && tiny.rect.height >= 120)
        let fromTopLeft = engine.snapResize(rect, corner: .topLeft, by: CGSize(width: -100, height: -100), lockAspect: false, others: [])
        #expect(fromTopLeft.rect.maxX == 600 && fromTopLeft.rect.maxY == 500)
    }

    @Test func lockedAspectResizeKeepsTheRatioAndStaysInside() {
        let rect = CGRect(x: 200, y: 200, width: 400, height: 200)
        let result = engine.snapResize(rect, corner: .bottomRight, by: CGSize(width: 5000, height: 0), lockAspect: true, others: [])
        #expect(abs(result.rect.width / result.rect.height - 2) < 0.02)
        #expect(engine.safeArea.contains(result.rect))
    }
}

@MainActor
struct LayoutEditorTests {
    private func editor(_ layout: Layout = BuiltInLayouts.heroAndTwo.copy(named: "Mine")) -> LayoutEditor { LayoutEditor(layout: layout) }

    @Test func addsUpToFourShotsAndSelectsTheNewSlot() {
        let e = editor(BuiltInLayouts.polaroid.copy())
        #expect(e.addSlot() && e.addSlot() && e.addSlot())
        #expect(e.layout.slotCount == 4 && e.layout.shotCount == 4)
        #expect(!e.addSlot())
        #expect(e.layout.slotCount == 4)
        if case .slot = e.selection {} else { Issue.record("new slot should be selected") }
        let safe = e.snap.safeArea
        for slot in e.layout.slots { #expect(safe.contains(e.rect(of: .slot(slot.id))!)) }
    }

    @Test func removingASlotRenumbersShotsAndKeepsOne() {
        let e = editor()
        e.selection = .slot(e.layout.slots[0].id)
        e.removeSelection()
        #expect(e.layout.slots.map(\.shot) == [0, 1])
        let single = editor(BuiltInLayouts.polaroid.copy())
        single.selection = .slot(single.layout.slots[0].id)
        #expect(!single.canRemoveSelection)
        single.removeSelection()
        #expect(single.layout.slotCount == 1)
    }

    @Test func undoRestoresEachEditAndIsBounded() {
        let e = editor()
        #expect(!e.canUndo && !e.hasChanges)
        e.addText()
        #expect(e.layout.texts.count == 2 && e.hasChanges)
        e.undo()
        #expect(e.layout.texts.count == 1 && !e.hasChanges)
        for _ in 0..<50 { e.addText() }
        #expect(e.undoStack.count == LayoutEditor.undoDepth)
    }

    @Test func slidersCoalesceIntoOneUndoStep() {
        let e = editor()
        for value in stride(from: 0.0, through: 40.0, by: 5.0) { e.mutate("radius") { $0.slotStyle.cornerRadius = value } }
        #expect(e.undoStack.count == 1)
        e.undo()
        #expect(e.layout.slotStyle.cornerRadius == 0)
    }

    @Test func tiltIsLimitedToEightDegrees() {
        let e = editor()
        let id = e.layout.slots[0].id
        e.setRotation(30, of: .slot(id))
        #expect(e.rotation(of: .slot(id)) == 8)
        e.setRotation(-30, of: .slot(id))
        #expect(e.rotation(of: .slot(id)) == -8)
    }

    @Test func orientationChangeKeepsEverythingInsideTheNewCanvas() {
        let e = editor()
        e.setPortrait(true)
        #expect(e.layout.isPortrait && e.layout.canvasSize == CGSize(width: 1200, height: 1800))
        let safe = e.snap.safeArea
        for element in e.elements { #expect(safe.contains(e.rect(of: element)!)) }
        e.undo()
        #expect(!e.layout.isPortrait)
    }

    @Test func stickerKeepsItsAspect() {
        let e = editor()
        e.addSticker(imageFileName: "x.png", imageSize: CGSize(width: 400, height: 100))
        let rect = e.rect(of: e.selection!)!
        #expect(abs(rect.width / rect.height - 4) < 0.05)
    }

    @Test func applyingATemplateKeepsIdAndName() {
        let e = editor()
        let id = e.layout.id
        e.applyTemplate(BuiltInLayouts.stripPair)
        #expect(e.layout.id == id && e.layout.name == "Mine" && e.layout.slotCount == 6 && !e.layout.isBuiltIn)
    }
}

@MainActor
struct LayoutBuilderShellTests {
    @Test func shellFollowsTheSizeClasses() {
        // iPad full screen: regular both ways keeps the canvas + inspector split.
        #expect(LayoutBuilderView.shell(horizontal: .regular, vertical: .regular) == .regular)
        #expect(LayoutBuilderView.shell(horizontal: nil, vertical: nil) == .regular)
        // iPhone 17 landscape (compact × compact) and Pro Max landscape (regular width, compact height).
        #expect(LayoutBuilderView.shell(horizontal: .compact, vertical: .compact) == .compact)
        #expect(LayoutBuilderView.shell(horizontal: .regular, vertical: .compact) == .compact)
        // An iPhone in portrait, where Operator Mode turns upright: canvas above the inspector.
        #expect(LayoutBuilderView.shell(horizontal: .compact, vertical: .regular) == .portrait)
    }

    @Test func canvasSummarisesTheSelection() {
        let e = LayoutEditor(layout: BuiltInLayouts.heroAndTwo.copy(named: "Mine"))
        #expect(LayoutCanvasView.selectionSummary(e) == "Nothing selected")
        e.selection = .slot(e.layout.slots[0].id)
        #expect(LayoutCanvasView.selectionSummary(e) == "Photo selected, 1140 by 760 at 40, 40")
        e.setRect(CGRect(x: 100, y: 100, width: 600, height: 400), of: e.selection!)
        #expect(LayoutCanvasView.selectionSummary(e) == "Photo selected, 600 by 400 at 100, 100")
        e.selection = .text(e.layout.texts[0].id)
        #expect(LayoutCanvasView.selectionSummary(e).hasPrefix("Caption selected"))
    }
}

@MainActor
struct LayoutStoreTests {
    private func store() -> (LayoutStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LayoutStore-\(UUID().uuidString)")
        return (LayoutStore(rootURL: root), root)
    }

    @Test func savesReloadsDuplicatesAndDeletes() throws {
        let (store, root) = store()
        #expect(store.all.count == BuiltInLayouts.all.count)
        var layout = BuiltInLayouts.twoUp.copy(named: "Gala")
        layout.slotStyle.borderWidth = 20
        try store.save(layout)
        #expect(store.saved.map(\.name) == ["Gala"])
        #expect(store.layout(id: layout.id)?.slotStyle.borderWidth == 20)
        #expect(LayoutStore(rootURL: root).saved == store.saved)
        let copy = try store.duplicate(layout)
        #expect(store.saved.count == 2 && copy.id != layout.id && copy.name == "Gala copy")
        store.delete(id: layout.id)
        #expect(store.saved.map(\.id) == [copy.id])
        #expect(LayoutStore(rootURL: root).saved.count == 1)
    }

    @Test func savingABuiltInMakesACopyInstead() throws {
        let (store, _) = store()
        try store.save(BuiltInLayouts.polaroid)
        #expect(store.saved.count == 1 && store.saved[0].id != "polaroid" && !store.saved[0].isBuiltIn)
        #expect(BuiltInLayouts.layout(id: "polaroid")?.isBuiltIn == true)
    }

    @Test func resolveFallsBackWhenDeleted() {
        let (store, _) = store()
        #expect(store.resolve(id: "gone", fallbackID: "polaroid").id == "polaroid")
        #expect(store.resolve(id: "twoUp", fallbackID: "polaroid").id == "twoUp")
    }

    @Test func importsImagesAndCleansUpUnusedOnes() throws {
        let (store, _) = store()
        let png = solid(.red, size: CGSize(width: 3000, height: 1000), opaque: false).pngData()!
        let sticker = try store.importImage(data: png, kind: .sticker)
        #expect(sticker.hasSuffix(".png"))
        #expect(store.imageSize(named: sticker) == CGSize(width: 1200, height: 400))
        let background = try store.importImage(data: png, kind: .background)
        #expect(background.hasSuffix(".jpg"))
        #expect(store.imageSize(named: background)?.width == 2400)
        #expect(throws: LayoutStore.StoreError.self) { try store.importImage(data: Data([1, 2]), kind: .sticker) }
        var layout = BuiltInLayouts.twoUp.copy(named: "Img")
        layout.stickers = [LayoutSticker(imageFileName: sticker, rect: LayoutRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2))]
        try store.save(layout)
        #expect(store.imageSize(named: sticker) != nil)
        #expect(store.imageSize(named: background) == nil)   // unreferenced, removed on save
        store.delete(id: layout.id)
        #expect(store.imageSize(named: sticker) == nil)
    }

    // MARK: Editing sessions

    private func imageExists(_ store: LayoutStore, _ name: String) -> Bool {
        FileManager.default.fileExists(atPath: store.imagesDirectory.appendingPathComponent(name).path)
    }

    /// The builder imports a background, then Design with AI (open on top of it) keeps a sticker and
    /// saves its own Layout to Mine. Neither unsaved image is deleted by that save.
    @Test func aSaveFromDesignWithAIKeepsTheBuildersUnsavedImages() async throws {
        let (store, _) = store()
        let session = store.beginEditing()
        let editor = LayoutEditor(layout: BuiltInLayouts.twoUp.copy(named: "Builder"))
        let background = try store.importImage(data: StubArt.png(600, 400), kind: .background)
        editor.mutate { $0.background.imageFileName = background }

        let fake = FakeAssistantProvider(replies: [LayoutArgs.call(LayoutArgs.grid(1, portrait: false)), StubArt.call(.sticker)],
                                         images: [.success(StubArt.png(1024, 1024, cutOut: true))])
        let chat = DesignChat(designer: LayoutDesigner(provider: fake, systemPrompt: "Test prompt"), hasKey: true, isOnline: true)
        chat.draft = "One photo"
        await chat.send()?.value
        chat.draft = "A sticker"
        await chat.send()?.value
        try chat.useImage(in: store)
        let sticker = try #require(chat.designer.artwork.first)
        // The Operator keeps the sticker but saves a Layout without it (Save to Mine is a plain save).
        var generated = try #require(chat.layout)
        generated.stickers = []
        try store.save(generated)
        chat.markSaved(generated)
        chat.forgetMissingArtwork(in: store)

        #expect(imageExists(store, background), "the builder's unsaved background")
        #expect(imageExists(store, sticker), "the chat's kept sticker")
        #expect(chat.designer.artwork == [sticker])
        // Saving the builder keeps its background once the builder closes; the unused sticker goes.
        try store.save(editor.layout)
        session.end()
        #expect(imageExists(store, background))
        #expect(!imageExists(store, sticker), "no saved Layout uses it once the builder closes")
    }

    /// Images kept in an editor that closes without saving are deleted when it closes, whether it is
    /// ended or just released (the builder going away), and at the next launch if it never closed.
    @Test func leftoversOfAClosedUnsavedEditorAreCleanedUp() throws {
        let (store, root) = store()
        var session: LayoutStore.EditingSession? = store.beginEditing()
        let other = store.beginEditing()
        let first = try store.importImage(data: StubArt.png(600, 400), kind: .background)
        let second = try store.importImage(data: StubArt.png(300, 300, cutOut: true), kind: .sticker)
        try store.save(BuiltInLayouts.twoUp.copy(named: "Unrelated"))
        #expect(imageExists(store, first) && imageExists(store, second))

        other.end()
        #expect(imageExists(store, first) && imageExists(store, second), "another editor is still open")
        #expect(session != nil)
        session = nil
        #expect(!imageExists(store, first) && !imageExists(store, second))

        // Imports after the session ended aren't held; one left behind by a killed app goes at launch.
        let orphan = try store.importImage(data: StubArt.png(600, 400), kind: .background)
        #expect(imageExists(store, orphan))
        _ = LayoutStore(rootURL: root)
        #expect(!imageExists(store, orphan))
    }
}

@MainActor
struct LayoutCompatibilityTests {
    @Test func oldEventJSONKeepsItsPreset() throws {
        let json = #"{"id":"6A8F0B5E-0000-4000-8000-000000000001","name":"Old","layoutPreset":"stripOfThree"}"#
        let event = try JSONDecoder().decode(Event.self, from: Data(json.utf8))
        #expect(event.layoutID == "stripOfThree" && event.layoutPreset == .stripOfThree)
        #expect(event.singleLayoutID == BuiltInLayouts.defaultSingleID)
        let again = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(again.layoutID == "stripOfThree")
    }

    @Test func oldCompositeMetadataStillDecodes() throws {
        let json = #"{"id":"6A8F0B5E-0000-4000-8000-000000000002","createdAt":0,"layoutPreset":"classicFourUp","fileURL":"file:///x.jpg","isTest":false}"#
        let composite = try JSONDecoder().decode(Composite.self, from: Data(json.utf8))
        #expect(composite.layoutID == "classicFourUp" && composite.layoutName == "Classic four-up")
        let round = try JSONDecoder().decode(Composite.self, from: JSONEncoder().encode(composite))
        #expect(round == composite)
    }

    @Test func deletedLayoutsFallBackToBuiltIns() throws {
        let h = FlowHarness { $0.layoutID = "deleted"; $0.singleLayoutID = "deleted" }
        #expect(h.store.collageLayout.id == "heroAndTwo")
        #expect(h.store.singleLayout.id == "polaroid")
    }

    @Test func singleLayoutMustHaveOneSlot() {
        let h = FlowHarness { $0.singleLayoutID = "heroAndTwo" }
        #expect(h.store.singleLayout.id == "polaroid")
    }

    @Test func overlayFollowsTheChosenLayoutsCanvas() throws {
        let h = FlowHarness { $0.layoutID = "bigPlusThree" }
        let data = OverlayTemplate.png(for: h.store.collageLayout, eventName: "Jess")
        try h.store.importOverlay(pngData: data)
        let removed = h.store.changeLayout(to: BuiltInLayouts.twoUp)
        #expect(removed && h.store.event.overlayFileName == nil)
    }

    @Test(arguments: BuiltInLayouts.all)
    func overlayTemplateHasTransparentSlots(layout: Layout) throws {
        let template = try #require(UIImage(data: OverlayTemplate.png(for: layout, eventName: "Jess")))
        #expect(template.cgImage?.width == Int(layout.canvasSize.width))
        let geometry = LayoutGeometry(layout: layout)
        for slot in geometry.slots { #expect(pixel(template, slot.midX, slot.midY)[3] == 0) }
        for band in geometry.textRects { #expect(pixel(template, band.minX + 10, band.minY + 10)[3] == 255) }
    }
}

@MainActor
struct LayoutFlowTests {
    @Test(arguments: [("heroAndTwo", 3), ("bigPlusThree", 4), ("twoUp", 2), ("stripPair", 3), ("classicFourUp", 4)])
    func collageTakesAsManyShotsAsTheLayoutNeeds(id: String, shots: Int) async throws {
        let h = FlowHarness { $0.layoutID = id }
        h.flow.startPhoto()
        #expect(h.flow.shotCount == shots)
        let done = await h.clock.advance(until: { h.flow.screen == .attract && h.flow.currentComposite != nil }, limit: .seconds(80))
        #expect(done)
        #expect(h.camera.shotsTaken == shots)
        let composite = try #require(h.flow.currentComposite)
        #expect(composite.layoutID == id)
        #expect(h.flow.compositeImage?.size == BuiltInLayouts.layout(id: id)!.canvasSize)
    }

    @Test func singleUsesTheChosenOneSlotLayout() async throws {
        let h = FlowHarness { $0.singleLayoutID = "single" }
        h.flow.offerPhotoChoice()
        h.flow.choosePhoto(.single)
        let done = await h.clock.advance(until: { h.flow.screen == .attract && h.flow.currentComposite != nil }, limit: .seconds(60))
        #expect(done && h.flow.shots.count == 1)
        #expect(h.flow.currentComposite?.layoutID == "single")
    }
}
