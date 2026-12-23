import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

// A generated Overlay for the Event. Every provider here is `FakeAssistantProvider`
// with stub PNGs drawn in the test: no network, no key.

/// An RGBA copy of a PNG, for reading pixels.
private struct Pixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    init(png: Data) throws {
        let image = try #require(UIImage(data: png)?.cgImage)
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let (w, h) = (width, height)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        self.bytes = bytes
    }

    /// Alpha at (x, y), y down from the top as in UIKit.
    func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[(y * width + x) * 4 + 3] }

    func rgba(_ x: Int, _ y: Int) -> [UInt8] { Array(bytes[(y * width + x) * 4..<(y * width + x) * 4 + 4]) }
}

/// Overlay art the size the image API returns. `opaque` paints every pixel (the worst case for the
/// slot holes); otherwise a band round the edges on a transparent ground, or nothing at all.
private enum OverlayArt {
    static func png(portrait: Bool = false, opaque: Bool = false, empty: Bool = false) -> Data {
        let size = portrait ? CGSize(width: 1024, height: 1536) : CGSize(width: 1536, height: 1024)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            guard !empty else { return }
            UIColor.red.setFill()
            if opaque {
                context.fill(CGRect(origin: .zero, size: size))
            } else {
                context.cgContext.setStrokeColor(UIColor.red.cgColor)
                context.cgContext.setLineWidth(60)
                context.cgContext.stroke(CGRect(origin: .zero, size: size).insetBy(dx: 60, dy: 60))
            }
        }.pngData()!
    }

    static func call(prompt: String = "Sage leaves round the edge", names: String? = nil,
                     id: String = "ovl_\(UUID().uuidString.prefix(8))") -> FakeAssistantProvider.Reply {
        let args: JSONValue = .object(["prompt": .string(prompt), "names": names.map(JSONValue.string) ?? .null])
        return .toolCall(OverlayTool.name, arguments: String(decoding: try! JSONEncoder().encode(args), as: UTF8.self), id: id)
    }
}

/// Hero and two with tilted, bordered slots, like the builder's preview Layout.
private let tiltedLayout: Layout = {
    var layout = BuiltInLayouts.heroAndTwo.copy(named: "Tilted")
    layout.slotStyle = SlotStyle(cornerRadius: 24, borderWidth: 14, shadow: true, tilt: 0)
    layout.slots[1].style = SlotStyle(cornerRadius: 24, borderWidth: 14, shadow: true, tilt: 3)
    layout.slots[2].style = SlotStyle(cornerRadius: 24, borderWidth: 14, shadow: true, tilt: -3)
    return layout
}()

@MainActor
private func makeEventStore() -> EventStore {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("GeneratedOverlayTests-\(UUID().uuidString)")
    return EventStore(rootURL: root, defaults: UserDefaults(suiteName: "GeneratedOverlayTests-\(UUID().uuidString)")!)
}

private func toolResult(_ message: AssistantMessage?) -> String? {
    if case let .toolResult(_, output) = message { return output }
    return nil
}

// MARK: Composing the PNG

@MainActor
struct OverlayComposerTests {
    private func compose(_ layout: Layout, art: Data, caption: String = "Jess & Sam") throws -> Data {
        let image = try #require(UIImage(data: art)?.cgImage)
        return OverlayComposer.png(art: image, layout: layout, caption: caption)
    }

    @Test(arguments: [BuiltInLayouts.heroAndTwo, BuiltInLayouts.stripOfThree, BuiltInLayouts.classicFourUp])
    func theOverlayIsExactlyTheCanvasSize(layout: Layout) throws {
        let png = try compose(layout, art: OverlayArt.png(portrait: layout.isPortrait))
        #expect(OverlayTemplate.pixelSize(of: png) == layout.canvasSize)
        try OverlayTemplate.validate(pngData: png, canvas: layout.canvasSize)
        // Art of the other aspect is still scaled to the canvas, never left at its own size.
        let other = try compose(layout, art: OverlayArt.png(portrait: !layout.isPortrait))
        #expect(OverlayTemplate.pixelSize(of: other) == layout.canvasSize)
    }

    @Test(arguments: [BuiltInLayouts.heroAndTwo, BuiltInLayouts.stripOfThree, BuiltInLayouts.classicFourUp, tiltedLayout])
    func everySlotRectIsFullyTransparent(layout: Layout) throws {
        // Fully opaque art is the worst case: it would cover every photo if the app didn't cut it.
        let pixels = try Pixels(png: compose(layout, art: OverlayArt.png(portrait: layout.isPortrait, opaque: true)))
        let holes = OverlayComposer.holes(in: layout)
        #expect(holes.count == layout.slots.count)
        for (index, hole) in holes.enumerated() {
            // Every pixel the slot's frame touches, border included.
            let frame = hole.frame.integral
            var covered = 0
            for y in Int(frame.minY)..<Int(frame.maxY) {
                for x in Int(frame.minX)..<Int(frame.maxX) where pixels.alpha(x, y) != 0 { covered += 1 }
            }
            #expect(covered == 0, "slot \(index + 1): \(covered) pixels of its rect keep artwork")
            // A tilted slot's photo turns past its rect: sample the rotated frame too.
            guard hole.tilt != 0 else { continue }
            let angle = hole.tilt * .pi / 180
            let (cx, cy) = (Double(hole.frame.midX), Double(hole.frame.midY))
            var rotatedCovered = 0
            for fy in stride(from: 0.0, through: 1.0, by: 0.02) {
                for fx in stride(from: 0.0, through: 1.0, by: 0.02) {
                    let px = Double(hole.frame.minX) + fx * Double(hole.frame.width) - cx
                    let py = Double(hole.frame.minY) + fy * Double(hole.frame.height) - cy
                    let x = Int((cx + px * cos(angle) - py * sin(angle)).rounded(.down))
                    let y = Int((cy + px * sin(angle) + py * cos(angle)).rounded(.down))
                    guard (0..<pixels.width).contains(x), (0..<pixels.height).contains(y) else { continue }
                    if pixels.alpha(x, y) != 0 { rotatedCovered += 1 }
                }
            }
            #expect(rotatedCovered == 0, "slot \(index + 1) tilted \(hole.tilt)°: \(rotatedCovered) samples keep artwork")
        }
        // Outside the slots the artwork is kept: the corner in the trimmed margin is opaque.
        #expect(pixels.alpha(20, 20) == 255)
    }

    @Test func theNamesAreDrawnInTheCaptionBand() throws {
        let layout = BuiltInLayouts.heroAndTwo
        let band = try #require(zip(layout.texts, LayoutGeometry(layout: layout).textRects).first { $0.0.text == nil }?.1)
        func inked(_ png: Data) throws -> Int {
            let pixels = try Pixels(png: png)
            var count = 0
            for y in Int(band.minY)..<Int(band.maxY) {
                for x in Int(band.minX)..<Int(band.maxX) where pixels.alpha(x, y) > 0 { count += 1 }
            }
            return count
        }
        // On empty art, the only ink in the band is the names.
        #expect(try inked(compose(layout, art: OverlayArt.png(empty: true), caption: "Jess & Sam")) > 500)
        var noCaption = layout
        noCaption.texts = []
        #expect(try inked(compose(noCaption, art: OverlayArt.png(empty: true))) == 0)
    }
}

// MARK: The tool

struct OverlayToolTests {
    @Test func argumentsDecodeAndNullNamesMeanTheEventsName() {
        #expect(OverlayTool.decode(#"{"prompt": " Gold border ", "names": null}"#) == .request(prompt: "Gold border", names: nil))
        #expect(OverlayTool.decode(#"{"prompt": "Gold border", "names": " Jess & Sam "}"#) == .request(prompt: "Gold border", names: "Jess & Sam"))
        #expect(OverlayTool.decode(#"{"prompt": "Gold border", "names": "  "}"#) == .request(prompt: "Gold border", names: nil))
    }

    @Test func badArgumentsAreRejectedForTheModelToFix() {
        guard case let .rejected(unknown) = OverlayTool.decode(#"{"prompt": "x", "names": null, "slots": []}"#) else {
            Issue.record("an unknown field was accepted"); return
        }
        #expect(unknown.contains { $0.contains("slots") })
        guard case .rejected = OverlayTool.decode(#"{"prompt": "   ", "names": null}"#) else { Issue.record("an empty prompt was accepted"); return }
        guard case .rejected = OverlayTool.decode(#"{"names": null}"#) else { Issue.record("a missing prompt was accepted"); return }
        guard case .rejected = OverlayTool.decode("not json") else { Issue.record("bad JSON was accepted"); return }
    }

    @Test func theDescriptionGivesTheLayoutsGeometryButNoNames() {
        var layout = BuiltInLayouts.heroAndTwo.copy(named: "Jess's 30th collage")
        layout.slots[0].rect = LayoutRect(x: 0.05, y: 0.06, width: 0.55, height: 0.55)
        let text = OverlayTool.description(target: OverlayTarget(layout: layout, eventName: "Jess's 30th"))
        #expect(text.contains("landscape, 1800 × 1200 px"))
        #expect(text.contains("0.050, 0.060, 0.550, 0.550"))
        #expect(!text.contains("Jess"), "neither the Event's nor the Layout's name goes to the provider")
        #expect(OverlayTool.description(target: nil).contains("don't call it"))
    }
}

// MARK: The designer, the chat and the Event

@MainActor
@Suite struct GeneratedOverlayTests {
    private func makeChat(_ replies: [FakeAssistantProvider.Reply], images: [Data], target: OverlayTarget?,
                          limits: LayoutDesigner.Limits = .standard) -> (DesignChat, FakeAssistantProvider) {
        let fake = FakeAssistantProvider(replies: replies, images: images.map { .success($0) })
        let chat = DesignChat(designer: LayoutDesigner(provider: fake, systemPrompt: "Test prompt", limits: limits), hasKey: true, isOnline: true)
        chat.overlayTarget = target
        return (chat, fake)
    }

    private func say(_ chat: DesignChat, _ text: String) async {
        chat.draft = text
        guard let task = chat.send() else { Issue.record("\"\(text)\" wasn't sent"); return }
        await task.value
    }

    private func target(_ store: EventStore) -> OverlayTarget {
        OverlayTarget(layout: store.collageLayout, eventName: store.event.name)
    }

    @Test func settingItPassesEventStoresOverlayValidationAndPrintsOnACollage() async throws {
        let store = makeEventStore()
        store.event.name = "Jess's 30th"
        let (chat, fake) = makeChat([OverlayArt.call()], images: [OverlayArt.png()], target: target(store))
        await say(chat, "An Overlay with sage leaves")

        let overlay = try #require(chat.pendingOverlay)
        #expect(store.event.overlayFileName == nil, "nothing is written before Use as Overlay")
        #expect(overlay.layout.id == store.collageLayout.id)
        #expect(overlay.request.caption == "Jess's 30th")
        try OverlayTemplate.validate(pngData: overlay.png, canvas: store.collageLayout.canvasSize)

        try chat.useOverlay(in: store)
        #expect(chat.pendingOverlay == nil)
        #expect(store.event.overlayFileName == "overlay.png")
        #expect(store.overlayPixelSize == store.collageLayout.canvasSize)
        #expect(try Data(contentsOf: try #require(store.overlayURL)) == overlay.png)

        // The image request: transparent, the canvas's aspect, the constraints, and no Event name.
        let request = try #require(fake.imagePrompts.last)
        #expect(request.transparent)
        #expect(request.size == .landscape)
        #expect(request.prompt.hasPrefix("Sage leaves round the edge"))
        #expect(request.prompt.contains(OverlayTool.requirementsHeading))
        #expect(request.prompt.contains("No text"))
        for text in [request.prompt] + fake.sent.flatMap({ $0.tools.map(\.description) }) {
            #expect(!text.contains("Jess"), "the Event's name never goes to the provider")
        }

        // A Collage on the Event's Layout: the Overlay's band shows, the photos aren't covered.
        let shot = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200), format: {
            let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true; return f
        }()).image { context in UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 300, height: 200)) }
        let print = CompositeRenderer().render(shots: [shot, shot, shot], layout: store.collageLayout, overlay: store.overlayImage())
        let printPixels = try Pixels(png: try #require(print.pngData()))
        #expect(printPixels.width == Int(store.collageLayout.canvasSize.width))
        for photo in LayoutGeometry(layout: store.collageLayout).photoRects {
            let rgba = printPixels.rgba(Int(photo.midX), Int(photo.midY))
            #expect(rgba[2] > 200 && rgba[0] < 60, "the Shot shows through the slot: \(rgba)")
        }
        // The art's band near the edge prints over the Layout.
        #expect(printPixels.rgba(50, 1000)[0] > 200)
    }

    @Test func aWrongSizeResultIsRefusedWithAMessage() async throws {
        let store = makeEventStore()
        // Made for the landscape Layout, then the Event switched to a portrait one.
        let (chat, _) = makeChat([OverlayArt.call()], images: [OverlayArt.png()], target: target(store))
        await say(chat, "An Overlay")
        #expect(store.changeLayout(to: BuiltInLayouts.stripOfThree) == false)
        #expect(throws: OverlayTemplate.ValidationError.wrongSize(found: CGSize(width: 1800, height: 1200), expected: CGSize(width: 1200, height: 1800))) {
            try chat.useOverlay(in: store)
        }
        do {
            try chat.useOverlay(in: store)
        } catch {
            #expect(error.localizedDescription == "The Overlay must be exactly 1200 × 1800 px for this Layout. This one is 1800 × 1200 px.")
        }
        #expect(store.event.overlayFileName == nil && store.overlayURL == nil, "nothing is written")
        #expect(chat.pendingOverlay != nil, "the Operator can still discard it")
    }

    @Test func anOverlayCutForAnotherLayoutOfTheSameSizeIsRefused() async throws {
        let store = makeEventStore()
        let (chat, _) = makeChat([OverlayArt.call()], images: [OverlayArt.png()], target: target(store))
        await say(chat, "An Overlay")
        store.changeLayout(to: BuiltInLayouts.classicFourUp)
        #expect(throws: DesignChat.OverlayUseError.layoutChanged(BuiltInLayouts.classicFourUp.name)) { try chat.useOverlay(in: store) }
        #expect(store.event.overlayFileName == nil)
    }

    @Test func itReplacesTheEventsOverlayAndTheOldOneIsNotKept() async throws {
        let store = makeEventStore()
        try store.importOverlay(pngData: OverlayTemplate.png(for: store.collageLayout, eventName: "Old"))
        let old = try Data(contentsOf: try #require(store.overlayURL))
        let (chat, _) = makeChat([OverlayArt.call()], images: [OverlayArt.png()], target: target(store))
        await say(chat, "A new Overlay")
        #expect(try Data(contentsOf: try #require(store.overlayURL)) == old, "the old one stays until Use as Overlay")

        try chat.useOverlay(in: store)
        let now = try Data(contentsOf: try #require(store.overlayURL))
        #expect(now != old)
        let folder = try #require(store.overlayURL).deletingLastPathComponent()
        let pngs = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".png") }
        #expect(pngs == ["overlay.png"], "no copy of the old Overlay is kept")
    }

    @Test func discardingLeavesNothingAndANewImageReplacesAWaitingOverlay() async throws {
        let store = makeEventStore()
        let (chat, _) = makeChat([OverlayArt.call(), StubArt.call(.background)],
                                 images: [OverlayArt.png(), StubArt.png(1536, 1024)], target: target(store))
        await say(chat, "An Overlay")
        #expect(chat.pendingOverlay != nil)
        await say(chat, "A background instead")
        #expect(chat.pendingOverlay == nil && chat.pendingImage != nil)

        let (again, _) = makeChat([OverlayArt.call()], images: [OverlayArt.png()], target: target(store))
        await say(again, "An Overlay")
        again.discardOverlay()
        #expect(again.pendingOverlay == nil)
        #expect(again.lines.last?.text == "Overlay discarded.")
        #expect(store.event.overlayFileName == nil && store.overlayURL == nil)
    }

    @Test func theNotesAreTheSameAsABackgrounds() async throws {
        let store = makeEventStore()
        let (chat, _) = makeChat([OverlayArt.call(), OverlayArt.call()], images: [OverlayArt.png(), OverlayArt.png(opaque: true)],
                                 target: target(store))
        await say(chat, "An Overlay")
        let overlay = try #require(chat.pendingOverlay)
        #expect(overlay.notes == [ArtworkCheck.Note(text: "Upscaled from 1536×1024 to 1800×1200 for print.", isWarning: false)])
        let result = try #require(toolResult(chat.designer.conversation.messages.last))
        #expect(result.contains("image 1 of 4"))
        #expect(result.contains("Upscaled from 1536×1024 to 1800×1200 for print."))
        #expect(result.contains("The caption bands show the Event's name."))

        // Opaque art is flagged, judged on the art: the composed PNG always has the slot holes.
        await say(chat, "Another")
        let opaque = try #require(chat.pendingOverlay)
        #expect(!opaque.check.hasTransparency)
        #expect(opaque.notes.last?.isWarning == true)
        #expect(opaque.notes.last?.text.hasPrefix("No transparent pixels") == true)
    }

    @Test func overlaysCountAgainstTheImageCap() async throws {
        let store = makeEventStore()
        var limits = LayoutDesigner.Limits.standard
        limits.maxImages = 2
        let (chat, fake) = makeChat([StubArt.call(.background), OverlayArt.call(), OverlayArt.call()],
                                    images: [StubArt.png(1536, 1024), OverlayArt.png(), OverlayArt.png()], target: target(store), limits: limits)
        await say(chat, "A background")
        await say(chat, "An Overlay")
        #expect(chat.imageCount == 2)
        #expect(!chat.canRegenerate)
        #expect(chat.regenerate() == nil)
        await say(chat, "Another Overlay")
        #expect(fake.imagePrompts.count == 2, "no image is asked past the cap")
        #expect(chat.lines.last?.text == LayoutDesigner.StopReason.imageLimit.message)
    }

    @Test func regenerateAsksAgainForTheSameOverlay() async throws {
        let store = makeEventStore()
        let (chat, fake) = makeChat([OverlayArt.call(names: "Jess & Sam")], images: [OverlayArt.png(), OverlayArt.png(opaque: true)],
                                    target: target(store))
        await say(chat, "An Overlay")
        let first = try #require(chat.pendingOverlay)
        await chat.regenerate()?.value
        let second = try #require(chat.pendingOverlay)
        #expect(second.id != first.id && second.request == first.request)
        #expect(chat.imageCount == 2 && fake.sent.count == 1, "no chat turn")
        #expect(fake.imagePrompts.map(\.prompt) == [OverlayTool.printPrompt(for: first.request), OverlayTool.printPrompt(for: first.request)])
    }

    @Test func withoutAnEventTheToolIsRefused() async throws {
        let (chat, fake) = makeChat([OverlayArt.call(), .text("Sorry, I can't make one here.")], images: [OverlayArt.png()], target: nil)
        await say(chat, "An Overlay")
        #expect(chat.pendingOverlay == nil)
        #expect(fake.imagePrompts.isEmpty)
        let result = fake.sent.last?.conversation.messages.compactMap(toolResult).last
        #expect(result?.contains("no Event") == true)
    }

    @Test func thePortraitLayoutAsksForAPortraitImage() async throws {
        let store = makeEventStore()
        store.changeLayout(to: BuiltInLayouts.stripOfThree)
        let (chat, fake) = makeChat([OverlayArt.call()], images: [OverlayArt.png(portrait: true)], target: target(store))
        await say(chat, "An Overlay")
        #expect(fake.imagePrompts.last?.size == .portrait)
        #expect(fake.imagePrompts.last?.prompt.contains("portrait, 2:3") == true)
        try chat.useOverlay(in: store)
        #expect(store.overlayPixelSize == CGSize(width: 1200, height: 1800))
    }

    @Test func theDemoScriptEndsWithTwoOverlays() async throws {
        let store = makeEventStore()
        store.event.name = "Garden party"
        let chat = DesignChat(designer: LayoutDesigner(provider: FakeAssistantProvider.designDemo(), systemPrompt: "Test prompt"),
                              hasKey: true, isOnline: true)
        chat.overlayTarget = target(store)
        for text in ["A garden party", "Three photos, landscape", "Make the photos bigger", "Add a garden background"] {
            await say(chat, text)
        }
        chat.discardImage()
        await say(chat, "Now an Overlay")
        let sage = try #require(chat.pendingOverlay)
        #expect(sage.check.hasTransparency, "the demo's Overlay art comes from the responder, not a leftover background")
        #expect(sage.request.names == nil)
        try chat.useOverlay(in: store)
        await say(chat, "A gold one with our names")
        let gold = try #require(chat.pendingOverlay)
        #expect(gold.request.names == "Jess & Sam")
        #expect(chat.imageCount == 3)
        try chat.useOverlay(in: store)
        #expect(try Data(contentsOf: try #require(store.overlayURL)) == gold.png)
    }
}
