import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotoboothPOC

@Suite(.serialized)
@MainActor
struct FlowChoiceGifTests {
    @Test func choicesTimeOut() async {
        let h = FlowHarness { $0.sessionKinds = .all }
        h.flow.offerPhotoChoice()
        #expect(h.flow.screen == .photoChoice)
        await h.clock.advance(by: .seconds(15))
        #expect(h.flow.screen == .attract)
        h.flow.offerGifChoice()
        #expect(h.flow.screen == .gifChoice)
        await h.clock.advance(by: .seconds(15))
        #expect(h.flow.screen == .attract)
    }

    @Test func backFromChoicesReturnsImmediately() async {
        let h = FlowHarness { $0.sessionKinds = .all }
        h.flow.offerPhotoChoice()
        h.flow.cancelSession()
        #expect(h.flow.screen == .attract)
        h.flow.offerGifChoice()
        h.flow.cancelSession()
        #expect(h.flow.screen == .attract)
        await h.clock.advance(by: .seconds(16))
        #expect(h.flow.screen == .attract)
    }

    @Test(arguments: [GifStyle.stopMotion, .boomerang])
    func doneEndsGifReviewEarly(style: GifStyle) async {
        let h = FlowHarness { $0.sessionKinds = .all }
        h.flow.offerGifChoice()
        h.flow.chooseGif(style)
        #expect(await h.clock.advance(until: { h.flow.screen == .gifReview }, limit: .seconds(30)))
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .thankYou }, limit: .seconds(1)))
    }

    @Test func doneWaitsForShareToClose() async {
        let h = FlowHarness()
        h.flow.offerPhotoChoice()
        h.flow.choosePhoto(.single)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        h.flow.beginGuestHold()
        h.flow.finishReview()
        await h.clock.advance(by: .seconds(1))
        #expect(h.flow.screen == .review)
        h.flow.endGuestHold()
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .thankYou }, limit: .seconds(1)))
    }

    @Test func singleMakesOneShotWithoutPrintWhenDisabled() async {
        let h = FlowHarness { $0.printingEnabled = false }
        h.flow.offerPhotoChoice()
        h.flow.choosePhoto(.single)
        let done = await h.clock.advance(until: { h.flow.screen == .attract && h.flow.currentComposite != nil }, limit: .seconds(60))
        #expect(done)
        #expect(h.flow.shots.count == 1)
        #expect(h.flow.currentComposite?.layoutID == BuiltInLayouts.defaultSingleID)
        #expect(h.queue.items.isEmpty)
    }

    @Test(arguments: [GifStyle.stopMotion, .boomerang])
    func gifPath(style: GifStyle) async {
        let h = FlowHarness { $0.sessionKinds = .all }
        h.flow.offerGifChoice()
        h.flow.chooseGif(style)
        let reviewed = await h.clock.advance(until: { h.flow.screen == .gifReview }, limit: .seconds(30))
        #expect(reviewed)
        #expect(h.store.gifs().count == 1)
        #expect(h.queue.items.isEmpty)
        #expect(h.flow.gifData != nil)
        await h.clock.advance(by: h.flow.reviewDuration + h.flow.timings.thankYou)
        #expect(h.flow.screen == .attract)
    }

    @Test func singleQueuesPrintWhenEnabled() async {
        let h = FlowHarness()
        h.flow.offerPhotoChoice()
        h.flow.choosePhoto(.single)
        let done = await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(20))
        #expect(done)
        #expect(h.queue.items.isEmpty) // the Print waits for Review to end
        h.flow.finishReview()
        await h.clock.settle()
        #expect(h.queue.items.count == 1)
        #expect(h.queue.items.first?.composite.layoutID == BuiltInLayouts.defaultSingleID)
    }

    @Test func hardwareTestGifStaysOutOfEventGallery() async {
        let h = FlowHarness(hardwareTestMode: true) { $0.sessionKinds = .all }
        h.flow.offerGifChoice()
        h.flow.chooseGif(.stopMotion)
        let reviewed = await h.clock.advance(until: { h.flow.screen == .gifReview }, limit: .seconds(30))
        #expect(reviewed)
        #expect(h.store.gifs().isEmpty)
        #expect(h.store.gifs(includingTests: true).count == 1)
        #expect(h.queue.items.isEmpty)
    }

    @Test func oldEventDecodesWithPrintingOff() throws {
        let data = Data("{\"name\":\"Old\",\"sessionKinds\":\"both\"}".utf8)
        let event = try JSONDecoder().decode(Event.self, from: data)
        #expect(!event.printingEnabled)
        #expect(event.sessionKinds.offers(.photo))
        #expect(event.sessionKinds.offers(.gif)) // pre-GIF "both" Events get GIF too
    }

    @Test func gifEncoderLoopsAndBoomerangs() {
        let frames = (1...5).compactMap { PartyScene.image(size: CGSize(width: 800, height: 560), variant: $0)?.cgImage }
        #expect(frames.count == 5)
        for (style, expected) in [(GifStyle.stopMotion, 5), (.boomerang, 8)] {
            let data = GifEncoder.encode(frames, style: style)
            #expect(data != nil)
            if let data, let source = CGImageSourceCreateWithData(data as CFData, nil) {
                #expect(CGImageSourceGetCount(source) == expected)
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
                #expect(image?.width == 800)
                let props = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
                let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                #expect(gif?[kCGImagePropertyGIFLoopCount] as? Int == 0)
            }
        }
    }

    @Test func singleLayoutKeepsSafeArea() {
        let geometry = LayoutGeometry(preset: .single)
        #expect(geometry.canvas.width == 1800)
        #expect(geometry.canvas.height == 1200)
        #expect(geometry.slots.count == 1)
        for rect in geometry.slots + [geometry.footer] {
            #expect(rect.minX >= 40 && rect.minY >= 40)
            #expect(rect.maxX <= 1760 && rect.maxY <= 1160)
        }
    }
}

struct GifFramesTests {
    /// A 1920×1080 frame with 150 px black bars, like the A7 III's 3:2 picture over HDMI.
    private func pillarboxed(bar: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
        ctx.setFillColor(CGColor(red: 0.6, green: 0.5, blue: 0.4, alpha: 1))
        ctx.fill(CGRect(x: bar, y: 0, width: 1920 - 2 * bar, height: 1080))
        return ctx.makeImage()!
    }

    @Test func cropsHDMISideBars() {
        let frames = GifFrames.trimmingSideBars([pillarboxed(bar: 150), pillarboxed(bar: 150)])
        #expect(frames.count == 2)
        let width = frames[0].width
        #expect(width <= 1620 && width >= 1590)
    }

    @Test func leavesFramesWithoutBarsAlone() {
        let frames = GifFrames.trimmingSideBars([pillarboxed(bar: 0)])
        #expect(frames[0].width == 1920)
    }

    /// Fine vertical stripes, optionally blurred the way a frame caught mid-focus is.
    private func stripes(blur: Double) -> CGImage {
        let ctx = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for x in stride(from: 0, to: 1280, by: 8) {
            ctx.setFillColor(CGColor(gray: (x / 8) % 2 == 0 ? 0.1 : 0.9, alpha: 1))
            ctx.fill(CGRect(x: x, y: 0, width: 8, height: 720))
        }
        let sharp = CIImage(cgImage: ctx.makeImage()!)
        guard blur > 0 else { return CIContext().createCGImage(sharp, from: sharp.extent)! }
        let blurred = sharp.clampedToExtent().applyingGaussianBlur(sigma: blur).cropped(to: sharp.extent)
        return CIContext().createCGImage(blurred, from: sharp.extent)!
    }

    @Test func sharpestPicksTheFrameWithMostDetail() throws {
        let frames = [stripes(blur: 6), stripes(blur: 0), stripes(blur: 3)]
        let best = try #require(GifFrames.sharpest(frames))
        #expect(best === frames[1])
    }

    @Test func sharpestOfNothingIsNil() {
        #expect(GifFrames.sharpest([]) == nil)
    }

    @Test func downscaleHitsTheRequestedWidthAndNeverEnlarges() throws {
        let image = CIImage(cgImage: stripes(blur: 0))
        #expect(try #require(GIFMaker.downscale(image, maxWidth: 640)).width == 640)
        #expect(try #require(GIFMaker.downscale(image, maxWidth: 4000)).width == 1280)
    }
}
