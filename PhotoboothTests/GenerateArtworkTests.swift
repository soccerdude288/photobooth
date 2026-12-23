import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

// Generated artwork. Every provider here is `FakeAssistantProvider` with stub PNGs
// drawn in the test: no network, no key.

/// Stub images, drawn at scale 1 so their pixel size is exact.
enum StubArt {
    /// A PNG of `width`×`height`. `cutOut` draws a filled oval on a transparent ground; otherwise the
    /// whole image is `color`. `alphaChannel` keeps an alpha channel even when every pixel is opaque.
    static func png(_ width: Int, _ height: Int, color: UIColor = .red, cutOut: Bool = false, alphaChannel: Bool = false) -> Data {
        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = !cutOut && !alphaChannel
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            color.setFill()
            if cutOut {
                UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: size.width * 0.1, dy: size.height * 0.1)).fill()
            } else {
                context.fill(CGRect(origin: .zero, size: size))
            }
        }.pngData()!
    }

    static func call(_ kind: ArtworkKind, prompt: String = "Sage leaves and cream roses", transparent: Bool = false,
                     id: String = "img_\(UUID().uuidString.prefix(8))") -> FakeAssistantProvider.Reply {
        let args: JSONValue = .object(["kind": .string(kind.rawValue), "prompt": .string(prompt), "transparent": .bool(transparent)])
        return .toolCall(ImageTool.name, arguments: String(decoding: try! JSONEncoder().encode(args), as: UTF8.self), id: id)
    }
}

/// A throwaway kiosk root for a `LayoutStore`.
@MainActor
private func makeStore() -> (LayoutStore, URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("GenerateArtworkTests-\(UUID().uuidString)")
    return (LayoutStore(rootURL: root), root)
}

@MainActor
private func storedImages(_ store: LayoutStore) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: store.imagesDirectory.path)) ?? []).sorted()
}

private func pixel(_ image: UIImage, at point: CGPoint) -> [UInt8] {
    let onePixel = image.cgImage!.cropping(to: CGRect(origin: point, size: CGSize(width: 1, height: 1)))!
    var bytes = [UInt8](repeating: 0, count: 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(onePixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return bytes
}

// MARK: The tool and the prompt the app sends

@MainActor
@Suite struct GenerateImageToolTests {
    @Test func aBackgroundIsAskedInTheCanvasAspectWithThePrintConstraints() async throws {
        let fake = FakeAssistantProvider(replies: [LayoutArgs.call(LayoutArgs.grid(2, portrait: true)),
                                                   StubArt.call(.background, prompt: "Watercolour garden")],
                                         images: [.success(StubArt.png(1024, 1536))])
        let designer = LayoutDesigner(provider: fake, systemPrompt: "Test prompt")
        _ = try await designer.send("Two photos, portrait")
        let reply = try await designer.send("Add a garden background")

        guard case let .image(image) = reply.outcome else { Issue.record("expected an image, got \(reply.outcome)"); return }
        #expect(image.request.kind == .background && image.request.isPortrait)
        #expect(fake.sent.last?.tools.map(\.name) == [LayoutTool.name, ImageTool.name, OverlayTool.name])
        #expect(fake.imagePrompts.count == 1)
        let sent = try #require(fake.imagePrompts.first)
        #expect(sent.size == .portrait)
        #expect(!sent.transparent)
        #expect(sent.prompt.hasPrefix("Watercolour garden"))
        #expect(sent.prompt.contains("No text, letters, numbers"))
        #expect(sent.prompt.contains("portrait, 2:3"))
        #expect(sent.prompt.contains("1200×1800 px"))
        #expect(sent.prompt.contains("trims about \(Int(LayoutPreset.safeAreaInset)) px"))
        // The model is told what happened, and every call is answered.
        guard case let .toolResult(_, output)? = designer.conversation.messages.last else { Issue.record("no tool result"); return }
        #expect(output.hasPrefix("Generated a 1024×1536 background (image 1 of 4"))
        #expect(output.contains("Upscaled from 1024×1536 to 1200×1800"))
        #expect(designer.imageCount == 1)
    }

    @Test func aStickerIsSquareAndAlwaysTransparent() async throws {
        let fake = FakeAssistantProvider(replies: [StubArt.call(.sticker, prompt: "A gold balloon", transparent: false)],
                                         images: [.success(StubArt.png(1024, 1024, cutOut: true))])
        let designer = LayoutDesigner(provider: fake, systemPrompt: "Test prompt")
        let reply = try await designer.send("A balloon sticker")
        guard case let .image(image) = reply.outcome else { Issue.record("expected an image, got \(reply.outcome)"); return }
        #expect(image.request.transparent)
        let sent = try #require(fake.imagePrompts.first)
        #expect(sent.size == .square && sent.transparent)
        #expect(sent.prompt.contains("fully transparent background"))
        #expect(image.check.notes.isEmpty)
    }

    @Test func badArgumentsAreSentBackForARepair() async throws {
        let bad = FakeAssistantProvider.Reply.toolCall(ImageTool.name, arguments: #"{"kind": "poster", "prompt": " ", "transparent": false}"#)
        let fake = FakeAssistantProvider(replies: [bad, StubArt.call(.background)], images: [.success(StubArt.png(1536, 1024))])
        let designer = LayoutDesigner(provider: fake, systemPrompt: "Test prompt")
        let reply = try await designer.send("A background")
        guard case .image = reply.outcome else { Issue.record("expected an image after the repair, got \(reply.outcome)"); return }
        #expect(fake.sent.count == 2)
        guard case let .toolResult(_, output)? = fake.sent[1].conversation.messages.last else { Issue.record("no repair"); return }
        #expect(output.contains("kind is \"poster\""))
        #expect(fake.imagePrompts.count == 1)
    }

    @Test func anEmptyPromptIsRejected() {
        #expect(ImageTool.decode(#"{"kind": "sticker", "prompt": "  ", "transparent": true}"#)
            == .rejected(["prompt is empty; describe the picture to draw."]))
    }

    @Test func aReplyThatIsNotAnImageIsABadResponse() async {
        let fake = FakeAssistantProvider(replies: [StubArt.call(.background)], images: [.success(Data("not a png".utf8))])
        let designer = LayoutDesigner(provider: fake, systemPrompt: "Test prompt")
        await #expect(throws: AssistantError.badResponse) { try await designer.send("A background") }
        #expect(designer.conversation.messages.isEmpty, "the request is rolled back")
    }
}

// MARK: Resolution and transparency notes

@Suite struct ArtworkCheckTests {
    private func check(_ data: Data, _ kind: ArtworkKind, portrait: Bool = false) throws -> ArtworkCheck {
        try #require(ArtworkCheck(data: data, kind: kind, isPortrait: portrait))
    }

    @Test func aLandscapeBackgroundFromTheImageAPIIsUpscaledWithoutAWarning() throws {
        let c = try check(StubArt.png(1536, 1024), .background)
        #expect(c.targetWidth == 1800 && c.targetHeight == 1200)
        #expect(abs(c.pixelFraction - (1536.0 * 1024) / (1800 * 1200)) < 0.0001)
        #expect(c.isUpscaled && !c.isLowResolution)
        #expect(c.notes == [ArtworkCheck.Note(text: "Upscaled from 1536×1024 to 1800×1200 for print.", isWarning: false)])
    }

    @Test func aPortraitBackgroundSaysUpscaledFrom1024By1536() throws {
        let c = try check(StubArt.png(1024, 1536), .background, portrait: true)
        #expect(c.targetWidth == 1200 && c.targetHeight == 1800)
        #expect(c.notes.map(\.text) == ["Upscaled from 1024×1536 to 1200×1800 for print."])
    }

    @Test func underSixtyPercentOfThePixelsIsAWarning() throws {
        let c = try check(StubArt.png(1024, 1024), .background)
        #expect(c.isLowResolution)
        #expect(c.notes.count == 2)
        #expect(c.notes[1] == ArtworkCheck.Note(text: "Low resolution: 49% of the pixels a sharp print needs, so it may print soft.", isWarning: true))
        // The threshold sits at 60%.
        #expect(!ArtworkCheck(kind: .background, pixelWidth: 1394, pixelHeight: 930, targetWidth: 1800, targetHeight: 1200, hasTransparency: false).isLowResolution)
        #expect(ArtworkCheck(kind: .background, pixelWidth: 1392, pixelHeight: 928, targetWidth: 1800, targetHeight: 1200, hasTransparency: false).isLowResolution)
    }

    @Test func aFullSizeBackgroundHasNoNotes() throws {
        #expect(try check(StubArt.png(1800, 1200), .background).notes.isEmpty)
        #expect(try check(StubArt.png(2400, 1600), .background).notes.isEmpty)
    }

    @Test func aStickerIsJudgedAgainstItsPlacedRect() throws {
        let rect = ArtworkPlacement.stickerRect(pixelWidth: 1024, pixelHeight: 1024, isPortrait: false)
        let big = try check(StubArt.png(1024, 1024, cutOut: true), .sticker)
        #expect(big.targetWidth == Int((rect.width * 1800).rounded()) && big.targetHeight == 360)
        #expect(big.notes.isEmpty)
        let small = try check(StubArt.png(200, 200, cutOut: true), .sticker)
        #expect(small.isUpscaled && small.isLowResolution)
        #expect(small.notes.first?.text == "Upscaled from 200×200 to 360×360 for print.")
    }

    @Test func aStickerWithNoTransparentPixelsIsFlagged() throws {
        let opaque = try check(StubArt.png(1024, 1024), .sticker)
        #expect(opaque.isOpaqueSticker)
        #expect(opaque.notes == [ArtworkCheck.Note(text: "No transparent pixels: this sticker will print as a solid rectangle.", isWarning: true)])
        // An alpha channel that is opaque everywhere is still opaque.
        #expect(try check(StubArt.png(1024, 1024, alphaChannel: true), .sticker).isOpaqueSticker)
        #expect(!(try check(StubArt.png(1024, 1024, cutOut: true), .sticker).isOpaqueSticker))
        // A background need not be transparent.
        #expect(!(try check(StubArt.png(1800, 1200), .background).isOpaqueSticker))
    }

    @Test func aPlacedStickerIsInsideTheSafeArea() {
        for portrait in [false, true] {
            for (w, h) in [(1024, 1024), (1536, 1024), (1024, 1536)] {
                var layout = Layout(id: "t", name: "t", isPortrait: portrait)
                layout.stickers = [LayoutSticker(imageFileName: "s.png", rect: ArtworkPlacement.stickerRect(pixelWidth: w, pixelHeight: h, isPortrait: portrait))]
                #expect(!LayoutValidator.validate(layout).contains { $0.item == .sticker(0) }, "\(w)×\(h) portrait \(portrait)")
            }
        }
    }
}

// MARK: Approval, the cap and keeping it offline

@MainActor
@Suite struct GenerateArtworkTests {
    private func makeChat(_ replies: [FakeAssistantProvider.Reply], images: [Data]) -> (DesignChat, FakeAssistantProvider) {
        let fake = FakeAssistantProvider(replies: replies, images: images.map { .success($0) })
        return (DesignChat(designer: LayoutDesigner(provider: fake, systemPrompt: "Test prompt"), hasKey: true, isOnline: true), fake)
    }

    private func say(_ chat: DesignChat, _ text: String) async {
        chat.draft = text
        guard let task = chat.send() else { Issue.record("\"\(text)\" wasn't sent"); return }
        await task.value
    }

    @Test func aBackgroundIsKeptOnlyAfterUseThisAndStaysInLaterLayouts() async throws {
        let (store, _) = makeStore()
        let (chat, _) = makeChat([LayoutArgs.call(LayoutArgs.grid(3, portrait: false)), StubArt.call(.background),
                                  LayoutArgs.call(LayoutArgs.grid(2, portrait: false))],
                                 images: [StubArt.png(1536, 1024)])
        await say(chat, "Three photos, landscape")
        await say(chat, "A garden background")

        let pending = try #require(chat.pendingImage)
        #expect(pending.check.isUpscaled)
        #expect(chat.imageCount == 1)
        #expect(chat.layout?.background.imageFileName == nil, "not in the Layout before Use this")
        #expect(storedImages(store).isEmpty, "nothing on disk before Use this")

        try chat.useImage(in: store)
        let name = try #require(chat.layout?.background.imageFileName)
        #expect(storedImages(store) == [name])
        #expect(name.hasSuffix(".jpg"))
        #expect(chat.pendingImage == nil)
        #expect(chat.designer.backgroundImage == name)
        #expect(chat.hasUnsavedLayout)

        // A refine keeps the kept background.
        await say(chat, "Two photos instead")
        #expect(chat.layout?.slots.count == 2)
        #expect(chat.layout?.background.imageFileName == name)
    }

    @Test func aStickerIsKeptOnlyAfterUseThisPlacedInsideTheSafeAreaAndOfferedToTheModel() async throws {
        let (store, _) = makeStore()
        let (chat, fake) = makeChat([LayoutArgs.call(LayoutArgs.grid(3, portrait: true)), StubArt.call(.sticker, transparent: true)],
                                    images: [StubArt.png(1024, 1024, color: .blue, cutOut: true)])
        await say(chat, "Three photos, portrait")
        await say(chat, "A balloon sticker")
        #expect(chat.pendingImage?.request.kind == .sticker)
        #expect(chat.layout?.stickers.isEmpty == true)
        #expect(storedImages(store).isEmpty)

        try chat.useImage(in: store)
        let layout = try #require(chat.layout)
        let sticker = try #require(layout.stickers.first)
        #expect(storedImages(store) == [sticker.imageFileName])
        #expect(sticker.imageFileName.hasSuffix(".png"))
        #expect(LayoutValidator.errors(in: layout).isEmpty)
        #expect(chat.designer.artwork == [sticker.imageFileName])

        // The next request's create_layout schema lists it by name.
        await say(chat, "Looks good")
        #expect(fake.sent.last?.tools.first == LayoutTool.definition(artwork: [sticker.imageFileName]))
    }

    @Test func discardedAndReplacedImagesLeaveNoFile() async throws {
        let (store, _) = makeStore()
        let (chat, fake) = makeChat([LayoutArgs.call(LayoutArgs.grid(1, portrait: false)), StubArt.call(.background), StubArt.call(.sticker)],
                                    images: [StubArt.png(1536, 1024), StubArt.png(1536, 1024, color: .green),
                                             StubArt.png(1024, 1024, cutOut: true)])
        await say(chat, "One photo")
        let layout = chat.layout
        await say(chat, "A background")
        let first = try #require(chat.pendingImage)

        // Regenerate replaces it without a chat turn.
        let turns = chat.turnCount
        await chat.regenerate()?.value
        let second = try #require(chat.pendingImage)
        #expect(second.id != first.id && second.data != first.data)
        #expect(chat.turnCount == turns)
        #expect(fake.imagePrompts.map(\.prompt) == [fake.imagePrompts[0].prompt, fake.imagePrompts[0].prompt])

        chat.discardImage()
        #expect(chat.pendingImage == nil)
        await say(chat, "A sticker then")
        #expect(chat.pendingImage?.request.kind == .sticker)
        chat.discardImage()

        #expect(storedImages(store).isEmpty)
        #expect(chat.layout == layout, "the Layout is untouched")
        #expect(chat.imageCount == 3)
        // Saving anything later finds nothing to keep or clean.
        try store.save(try #require(chat.layout))
        #expect(storedImages(store).isEmpty)
    }

    @Test func theImageCapHoldsForRegenerateAndForTheModel() async throws {
        let images = (0..<6).map { StubArt.png(1536, 1024, color: UIColor(white: CGFloat($0) / 6, alpha: 1)) }
        let (chat, fake) = makeChat([StubArt.call(.background), StubArt.call(.background, id: "img_fifth")], images: images)
        await say(chat, "A background")
        for _ in 0..<3 { await chat.regenerate()?.value }
        #expect(chat.imageCount == 4 && chat.imageLimit == 4)
        #expect(!chat.canRegenerate)
        #expect(chat.regenerate() == nil)
        let regenerated = try await chat.designer.regenerate(try #require(chat.pendingImage))
        #expect(regenerated == nil)

        await say(chat, "Another one")
        #expect(fake.imagePrompts.count == 4, "the fifth never reaches the provider")
        #expect(chat.lines.last?.text == LayoutDesigner.StopReason.imageLimit.message)
        guard case let .toolResult(callID, output)? = chat.designer.conversation.messages.last else { Issue.record("no tool result"); return }
        #expect(callID == "img_fifth")
        #expect(output.hasPrefix("Not generated"))
        #expect(chat.pendingImage != nil, "the last image is still there to keep")
    }

    @Test func aLayoutWithGeneratedArtRendersWithNoNetwork() async throws {
        let (store, root) = makeStore()
        let (chat, fake) = makeChat([LayoutArgs.call(LayoutArgs.grid(1, portrait: false)), StubArt.call(.background), StubArt.call(.sticker)],
                                    images: [StubArt.png(1536, 1024, color: .red), StubArt.png(1024, 1024, color: .blue, cutOut: true)])
        await say(chat, "One photo")
        await say(chat, "A red background")
        try chat.useImage(in: store)
        await say(chat, "A blue sticker")
        try chat.useImage(in: store)
        let layout = try #require(chat.layout)
        try store.save(layout)
        chat.markSaved(layout)
        let requests = (fake.sent.count, fake.imagePrompts.count)

        // As after a relaunch at the Event: a fresh store on the same folder, and no provider at all.
        let booth = LayoutStore(rootURL: root)
        let saved = try #require(booth.layout(id: layout.id))
        #expect(saved.background.imageFileName != nil && saved.stickers.count == 1)
        let shot = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        }
        let print = CompositeRenderer().render(shots: [shot], layout: saved, overlay: nil, images: booth.images)
        #expect(print.cgImage?.width == 1800)

        // Above the slot, left of the sticker: the red background, not the Layout's colour.
        let ground = pixel(print, at: CGPoint(x: 600, y: 30))
        #expect(ground[0] > 200 && ground[1] < 60 && ground[2] < 60, "\(ground)")
        let rect = saved.stickers[0].rect
        let centre = CGPoint(x: (rect.x + rect.width / 2) * 1800, y: (rect.y + rect.height / 2) * 1200)
        let ink = pixel(print, at: centre)
        #expect(ink[2] > 200 && ink[0] < 60, "\(ink)")
        #expect(fake.sent.count == requests.0 && fake.imagePrompts.count == requests.1)
    }

    @Test func deletingTheLayoutRemovesItsGeneratedImages() async throws {
        let (store, _) = makeStore()
        let (chat, _) = makeChat([LayoutArgs.call(LayoutArgs.grid(1, portrait: false)), StubArt.call(.background), StubArt.call(.sticker)],
                                 images: [StubArt.png(1536, 1024), StubArt.png(1024, 1024, cutOut: true)])
        await say(chat, "One photo")
        await say(chat, "A background")
        try chat.useImage(in: store)
        await say(chat, "A sticker")
        try chat.useImage(in: store)
        let layout = try #require(chat.layout)
        try store.save(layout)
        #expect(storedImages(store).count == 2)

        store.delete(id: layout.id)
        #expect(storedImages(store).isEmpty)
    }

    @Test func savingForgetsAStickerNoLayoutUses() async throws {
        let (store, _) = makeStore()
        // The sticker is kept before there is a Layout, and the Layout that follows doesn't use it.
        let (chat, _) = makeChat([StubArt.call(.sticker), LayoutArgs.call(LayoutArgs.grid(1, portrait: false))],
                                 images: [StubArt.png(1024, 1024, cutOut: true)])
        await say(chat, "A sticker first")
        try chat.useImage(in: store)
        #expect(chat.designer.artwork.count == 1)
        await say(chat, "One photo")
        let layout = try #require(chat.layout)
        #expect(layout.stickers.isEmpty)
        try store.save(layout)
        chat.markSaved(layout)
        chat.forgetMissingArtwork(in: store)
        #expect(storedImages(store).isEmpty)
        #expect(chat.designer.artwork.isEmpty)
    }

    @Test func theDemoScriptEndsWithAnUpscaledBackground() async throws {
        let (store, _) = makeStore()
        let chat = DesignChat(designer: LayoutDesigner(provider: FakeAssistantProvider.designDemo(), systemPrompt: "Test prompt"),
                              hasKey: true, isOnline: true)
        for text in ["A garden party", "Three photos, landscape", "Make the photos bigger", "Add a garden background"] {
            await say(chat, text)
        }
        let image = try #require(chat.pendingImage)
        #expect(image.check.notes.first?.text.hasPrefix("Upscaled from 1536×1024") == true)
        #expect(chat.canRegenerate)
        await chat.regenerate()?.value
        #expect(chat.imageCount == 2)
        try chat.useImage(in: store)
        #expect(chat.layout?.background.imageFileName != nil)
        #expect(chat.layout?.name == "Garden party, bigger photos")
    }
}

/// The system prompt states the image cap the code enforces.
struct ImagePromptTests {
    @Test func thePromptDescribesGenerateImageAndItsCap() throws {
        let prompt = try LayoutDesigner.systemPrompt()
        #expect(prompt.contains(ImageTool.name))
        let regex = try NSRegularExpression(pattern: #"at most (\d+) images"#)
        let match = try #require(regex.firstMatch(in: prompt, range: NSRange(prompt.startIndex..., in: prompt)))
        #expect(Int(prompt[Range(match.range(at: 1), in: prompt)!]) == LayoutDesigner.Limits.standard.maxImages)
    }
}
