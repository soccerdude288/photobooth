import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

struct CompositeRendererTests {
    private func image(size: CGSize, color: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func pixel(_ image: UIImage, at point: CGPoint) -> [UInt8] {
        let onePixel = image.cgImage!.cropping(to: CGRect(origin: point, size: CGSize(width: 1, height: 1)))!
        var bytes = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                    bytesPerRow: 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(onePixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return bytes
    }

    @Test(arguments: LayoutPreset.allCases)
    func outputHasCanvasPixels(preset: LayoutPreset) {
        let result = CompositeRenderer().render(shots: [], preset: preset, overlay: nil)
        #expect(result.scale == 1)
        #expect(result.size == preset.canvasSize)
        #expect(result.cgImage?.width == Int(preset.canvasSize.width))
        #expect(result.cgImage?.height == Int(preset.canvasSize.height))
    }

    @Test(arguments: LayoutPreset.allCases)
    func geometryIsSafeAndSlotsDoNotOverlap(preset: LayoutPreset) {
        let geometry = LayoutGeometry(preset: preset)
        let safe = geometry.canvas.insetBy(dx: LayoutPreset.safeAreaInset, dy: LayoutPreset.safeAreaInset)
        #expect(geometry.slots.count == preset.slotCount)
        #expect(safe.contains(geometry.footer))
        for (index, slot) in geometry.slots.enumerated() {
            #expect(safe.contains(slot))
            #expect(abs(slot.width / slot.height - 1.5) < 0.001)
            #expect(!slot.intersects(geometry.footer))
            for later in geometry.slots.dropFirst(index + 1) {
                #expect(!slot.intersects(later))
            }
        }
    }

    @Test func overlayIsDrawnAboveShotsAndCanBeScaled() {
        let preset = LayoutPreset.heroAndTwo
        let shot = image(size: CGSize(width: 300, height: 200), color: .red)
        let overlay = image(size: CGSize(width: 180, height: 120), color: .blue)
        let composite = CompositeRenderer().render(shots: [shot], preset: preset, overlay: overlay)
        let center = LayoutGeometry(preset: preset).slots[0]
        let rgba = pixel(composite, at: CGPoint(x: center.midX, y: center.midY))
        #expect(rgba[2] > 240)
        #expect(rgba[0] < 20)
    }

    @Test func absentShotsLeavePaperAndFourthSlotRepeatsFirstShot() {
        let preset = LayoutPreset.classicFourUp
        let geometry = LayoutGeometry(preset: preset)
        let red = image(size: CGSize(width: 300, height: 200), color: .red)
        let blue = image(size: CGSize(width: 300, height: 200), color: .blue)
        let green = image(size: CGSize(width: 300, height: 200), color: .green)
        let missing = CompositeRenderer().render(shots: [red], preset: preset, overlay: nil)
        let paper = pixel(missing, at: CGPoint(x: geometry.slots[1].midX, y: geometry.slots[1].midY))
        #expect(paper[0] == 244 && paper[1] == 239 && paper[2] == 230)
        let complete = CompositeRenderer().render(shots: [red, blue, green], preset: preset, overlay: nil)
        let fourth = pixel(complete, at: CGPoint(x: geometry.slots[3].midX, y: geometry.slots[3].midY))
        #expect(fourth[0] > 240 && fourth[1] < 20 && fourth[2] < 20)
    }

    @Test(arguments: LayoutPreset.allCases)
    func overlayTemplateHasTransparentSlots(preset: LayoutPreset) throws {
        let data = OverlayTemplate.png(for: preset, eventName: "Jess's Party")
        let template = try #require(UIImage(data: data))
        #expect(template.cgImage?.width == Int(preset.canvasSize.width))
        #expect(template.cgImage?.height == Int(preset.canvasSize.height))
        for slot in LayoutGeometry(preset: preset).slots {
            #expect(pixel(template, at: CGPoint(x: slot.midX, y: slot.midY))[3] == 0)
        }
        let footer = LayoutGeometry(preset: preset).footer
        #expect(pixel(template, at: CGPoint(x: footer.minX + 10, y: footer.minY + 10))[3] == 255)
    }

    @Test func rendersThreeFullResolutionShotsPromptly() {
        let size = CGSize(width: 6000, height: 4000)
        let shots = [UIColor.red, .green, .blue].map { image(size: size, color: $0) }
        let started = Date()
        let result = CompositeRenderer().render(shots: shots, preset: .heroAndTwo, overlay: nil)
        #expect(result.cgImage?.width == 1800)
        #expect(Date().timeIntervalSince(started) < 5)
    }
}

struct FooterCaptionTests {
    private func differingPixels(_ a: UIImage, _ b: UIImage, in rect: CGRect) -> Int {
        func bytes(_ image: UIImage) -> [UInt8] {
            let crop = image.cgImage!.cropping(to: rect)!
            var data = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
            data.withUnsafeMutableBytes { buffer in
                CGContext(data: buffer.baseAddress, width: crop.width, height: crop.height, bitsPerComponent: 8,
                          bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    .draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
            }
            return data
        }
        let x = bytes(a), y = bytes(b)
        var count = 0
        for i in stride(from: 0, to: x.count, by: 4) {
            let same = x[i] == y[i] && x[i + 1] == y[i + 1] && x[i + 2] == y[i + 2]
            if !same { count += 1 }
        }
        return count
    }

    @Test(arguments: LayoutPreset.allCases)
    func captionIsDrawnInsideTheFooterOnly(preset: LayoutPreset) {
        let caption = FooterCaption(eventName: "Jess's 30th", date: Date(timeIntervalSince1970: 1_790_000_000))
        let plain = CompositeRenderer().render(shots: [], preset: preset, overlay: nil)
        let captioned = CompositeRenderer().render(shots: [], preset: preset, overlay: nil, caption: caption)
        let geometry = LayoutGeometry(preset: preset)
        #expect(differingPixels(plain, captioned, in: geometry.footer) > 500)
        // Everything outside the footer band is untouched, so the 40 px safe area stays paper.
        let above = CGRect(x: 0, y: 0, width: geometry.canvas.width, height: geometry.footer.minY)
        #expect(differingPixels(plain, captioned, in: above) == 0)
        let below = CGRect(x: 0, y: geometry.footer.maxY, width: geometry.canvas.width,
                           height: geometry.canvas.height - geometry.footer.maxY)
        #expect(differingPixels(plain, captioned, in: below) == 0)
        #expect(captioned.size == preset.canvasSize)
    }

    @Test(arguments: LayoutPreset.allCases)
    func overlayOutputIsUnchangedByCaption(preset: LayoutPreset) {
        let overlay = UIGraphicsImageRenderer(size: preset.canvasSize, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
            .image { _ in }
        let without = CompositeRenderer().render(shots: [], preset: preset, overlay: overlay)
        let with = CompositeRenderer().render(shots: [], preset: preset, overlay: overlay,
                                              caption: FooterCaption(eventName: "Jess", date: Date()))
        #expect(without.pngData() == with.pngData())
    }

    @Test func dateReadsLikeOctober3() {
        let date = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 10, day: 3, hour: 12).date!
        #expect(FooterCaption(eventName: "x", date: date).date == "October 3, 2026")
    }

    @Test func longNamesStillFitTheFooterWidth() {
        let caption = FooterCaption(eventName: String(repeating: "Wedding of Alexandria and Bartholomew ", count: 3))
        let image = CompositeRenderer().render(shots: [], preset: .stripOfThree, overlay: nil, caption: caption)
        let plain = CompositeRenderer().render(shots: [], preset: .stripOfThree, overlay: nil)
        let footer = LayoutGeometry(preset: .stripOfThree).footer
        let margins = CGRect(x: 0, y: footer.minY, width: 40, height: footer.height)
        #expect(differingPixels(plain, image, in: margins) == 0)
    }
}
