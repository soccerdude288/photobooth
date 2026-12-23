import Testing
import UIKit
@testable import PhotoboothPOC

/// The Review card, the fan and the Shot moment are drawn from images sized to the view and the
/// screen's scale, not from the Composite's or the camera's own size.
struct DisplayImageTests {
    private func composite(width: CGFloat, height: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    private let card = DisplayImage.Card(padding: 8, cornerRadius: 14, borderColor: .orange)

    private func pixelSize(_ image: UIImage) -> [Int] {
        [image.cgImage?.width ?? 0, image.cgImage?.height ?? 0]
    }

    @Test func pixelsComeFromPointsAndScale() {
        #expect(DisplayImage.pixels(of: CGSize(width: 690, height: 420), scale: 2) == CGSize(width: 1380, height: 840))
        #expect(DisplayImage.pixels(of: CGSize(width: 230.5, height: 140), scale: 3) == CGSize(width: 692, height: 420))
    }

    @Test func fitSizeKeepsTheAspectAndWholePixels() {
        let fit = DisplayImage.fitSize(of: CGSize(width: 1800, height: 1200), in: CGSize(width: 674, height: 404), scale: 2)
        // Height-limited: 404 pt high, 606 pt wide.
        #expect(fit == CGSize(width: 606, height: 404))
        #expect(DisplayImage.fitSize(of: .zero, in: CGSize(width: 10, height: 10), scale: 2) == .zero)
    }

    @Test(arguments: [(CGFloat(2), 690.0, 420.0), (CGFloat(3), 340.0, 200.0), (CGFloat(1), 690.0, 420.0)])
    func theCardIsSizedFromTheViewAndScaleNotTheComposite(scale: CGFloat, width: CGFloat, height: CGFloat) {
        let box = CGSize(width: width, height: height)
        let standard = DisplayImage.tiltedCard(of: composite(width: 1800, height: 1200), in: box, scale: scale, card: card)
        let large = DisplayImage.tiltedCard(of: composite(width: 3600, height: 2400), in: box, scale: scale, card: card)
        #expect(standard.scale == scale)
        // Never larger than the view's pixels plus the tilt's overhang (about 25 pt here), however big the Composite is.
        let pixels = pixelSize(standard)
        #expect(CGFloat(pixels[0]) <= (box.width + 30) * scale)
        #expect(CGFloat(pixels[1]) <= (box.height + 30) * scale)
        #expect(pixels[0] < 1800 || scale == 1)
        // The same box gives the same pixels for a Composite of another size.
        #expect(pixelSize(large) == pixels)
        // The tilt makes the bounds a little taller than the flat card.
        let flat = DisplayImage.fitSize(of: CGSize(width: 1800, height: 1200),
                                        in: CGSize(width: box.width - 16, height: box.height - 16), scale: scale)
        #expect(standard.size.height > flat.height + 16)
    }

    @Test func theCardCornersAreTransparentAndItsCentreIsTheComposite() throws {
        let image = DisplayImage.tiltedCard(of: composite(width: 1800, height: 1200), in: CGSize(width: 300, height: 200),
                                            scale: 2, card: card)
        let cg = try #require(image.cgImage)
        let data = try #require(cg.dataProvider?.data as Data?)
        func alpha(_ x: Int, _ y: Int) -> UInt8 { data[y * cg.bytesPerRow + x * (cg.bitsPerPixel / 8) + 3] }
        #expect(alpha(0, 0) == 0)
        #expect(alpha(cg.width / 2, cg.height / 2) == 255)
    }

    @Test func aShotIsDecodedToTheScreensPixelsNotTheThumbnails() throws {
        let jpeg = try #require(composite(width: 3000, height: 2000).jpegData(compressionQuality: 0.8))
        // A 400×300 pt view at 2x fills with 800×600 px: a 3:2 Shot is height-limited, 900×600.
        let small = try #require(DisplayImage.filled(jpeg: jpeg, box: CGSize(width: 400, height: 300), scale: 2))
        #expect(pixelSize(small) == [900, 600])
        // A screen bigger than the Shot never enlarges it.
        let large = try #require(DisplayImage.filled(jpeg: jpeg, box: CGSize(width: 1366, height: 1024), scale: 2))
        #expect(pixelSize(large) == [3000, 2000])
        #expect(DisplayImage.filled(jpeg: Data("not a jpeg".utf8), box: CGSize(width: 10, height: 10), scale: 1) == nil)
    }

    @Test func filledCropsToTheCardExactly() {
        let image = DisplayImage.filled(composite(width: 1500, height: 1000), size: CGSize(width: 200, height: 200), scale: 3)
        #expect(pixelSize(image) == [600, 600])
        #expect(image.scale == 3)
    }
}
