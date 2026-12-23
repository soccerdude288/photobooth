import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// Unit tests for manual photo printing: printer-broadcast paper size discovery (IPP & AirPrint),
/// scale-invariant crop math, pixel-accurate rendering, multi-size PrintImage / IPPJobTicket output,
/// and PrintQueue persistence.
struct ManualPhotoPrintTests {
    // MARK: - Paper size discovery (IPP)

    private func reply(supported: [String] = [], ready: [String] = [], defaultMedia: String? = nil,
                       database: [[IPPAttribute]] = [], colReady: [[IPPAttribute]] = [],
                       model: String? = nil, margins: [Int32]? = nil) -> IPPMessage {
        var attrs: [IPPAttribute] = []
        attrs += supported.map { IPPAttribute("media-supported", .string($0, tag: 0x44)) }
        attrs += ready.map { IPPAttribute("media-ready", .string($0, tag: 0x44)) }
        if let defaultMedia { attrs.append(IPPAttribute("media-default", .string(defaultMedia, tag: 0x44))) }
        attrs += database.map { IPPAttribute("media-col-database", .collection($0)) }
        attrs += colReady.map { IPPAttribute("media-col-ready", .collection($0)) }
        if let model { attrs.append(IPPAttribute("printer-make-and-model", .string(model, tag: 0x41))) }
        if let margins {
            for side in ["top", "bottom", "left", "right"] {
                for m in margins {
                    attrs.append(IPPAttribute("media-\(side)-margin-supported", .integer(m)))
                }
            }
        }
        return IPPMessage(code: 0, requestID: 1, groups: [IPPGroup(tag: 4, attributes: attrs)])
    }

    @Test func emptyPrinterReplyDefaultsToFourBySix() {
        let sizes = PrintPaperSize.supported(from: IPPMessage(code: 0, requestID: 1, groups: []))
        #expect(sizes == [.fourBySix])
    }

    @Test func discoversMultipleSizesWithReadyFirstAndSkipsRanges() {
        let msg = reply(
            supported: [
                "na_letter_8.5x11in",
                "na_index-4x6_4x6in",
                "na_5x7_5x7in",
                "na_govt-letter_8x10in",
                "custom_min_3x5in",
                "custom_max_8.5x14in",
            ],
            ready: ["na_5x7_5x7in"],
            margins: [0, 300]
        )
        let sizes = PrintPaperSize.supported(from: msg)
        #expect(sizes.map(\.displayName) == ["5×7", "4×6", "8×10", "Letter"])
        #expect(sizes[0].isReady)
        #expect(!sizes[1].isReady)
        #expect(sizes.allSatisfy { $0.borderless })
    }

    @Test func parsesDNPQueueSizesByNameAndSkipsCutStripVariants() {
        let msg = reply(
            supported: [
                "om_w288h432_104.99x162.56mm",
                "om_w288h432-div2_104.99x162.56mm",
                "om_w360h504_130.99x182.88mm",
                "om_w432h576_152.4x203.2mm",
            ],
            model: "DNP DS40 - CUPS+Gutenprint v5.3.4"
        )
        let sizes = PrintPaperSize.supported(from: msg)
        #expect(sizes.map(\.displayName) == ["4×6", "5×7", "6×8"])
        #expect(sizes[0].mediaName == "om_w288h432_104.99x162.56mm")
        #expect(sizes[1].mediaName == "om_w360h504_130.99x182.88mm")
        #expect(sizes[2].mediaName == "om_w432h576_152.4x203.2mm")

        // Building a job ticket for 6×8 keeps the DNP queue's exact media keyword.
        let base = IPPJobTicket.choose(from: msg)
        let ticket = IPPJobTicket.forPaperSize(sizes[2], base: base)
        #expect(ticket.mediaName == "om_w432h576_152.4x203.2mm")
        #expect(ticket.jobAttributes.first == IPPAttribute("media", .string("om_w432h576_152.4x203.2mm", tag: 0x44)))
    }

    @Test func discoversSizesFromMediaColDatabaseWithBorderlessFlags() {
        func col(_ x: Int32, _ y: Int32, margin: Int32) -> [IPPAttribute] {
            [
                IPPAttribute("media-size", .collection([
                    IPPAttribute("x-dimension", .integer(x)),
                    IPPAttribute("y-dimension", .integer(y)),
                ])),
                IPPAttribute("media-top-margin", .integer(margin)),
                IPPAttribute("media-bottom-margin", .integer(margin)),
                IPPAttribute("media-left-margin", .integer(margin)),
                IPPAttribute("media-right-margin", .integer(margin)),
            ]
        }
        let msg = reply(
            database: [col(12700, 17780, margin: 0), col(21590, 27940, margin: 400)],
            colReady: [col(10160, 15240, margin: 0)],
            margins: [400]
        )
        let sizes = PrintPaperSize.supported(from: msg)
        #expect(sizes.map(\.displayName) == ["4×6", "5×7", "Letter"])
        #expect(sizes[0].isReady && sizes[0].borderless)
        #expect(!sizes[1].isReady && sizes[1].borderless)
        #expect(!sizes[2].isReady && !sizes[2].borderless)
    }

    @Test func airPrintPaperMatchesExplicitTargetSizes() {
        let full = { (w: CGFloat, h: CGFloat) in (size: CGSize(width: w, height: h), printable: CGRect(x: 0, y: 0, width: w, height: h)) }
        let bordered = { (w: CGFloat, h: CGFloat) in (size: CGSize(width: w, height: h), printable: CGRect(x: 12, y: 12, width: w - 24, height: h - 24)) }
        let list = [full(288, 432), bordered(360, 504), full(360, 504), full(432, 576)]
        // 5×7 = 360×504 pt prefers borderless (index 2) over bordered (index 1).
        #expect(AirPrintPaper.choose(list, target: PrintPaperSize.fiveBySeven.pointsSize) == 2)
        // 6×8 = 432×576 pt matches index 3.
        #expect(AirPrintPaper.choose(list, target: PrintPaperSize.sixByEight.pointsSize) == 3)
        // Converting AirPrint papers yields deduplicated PrintPaperSizes.
        let discovered = PrintPaperSize.fromAirPrintPapers(list)
        #expect(discovered.map(\.displayName) == ["4×6", "5×7", "6×8"])
    }

    // MARK: - Crop math

    @Test func cropMathIsScaleInvariantBetweenPreviewAndPrintResolution() {
        let imageSize = CGSize(width: 4000, height: 3000) // 4:3
        let previewFrame = CGSize(width: 300, height: 200) // 3:2 landscape
        let printFrame = CGSize(width: 1800, height: 1200) // 6× larger

        let previewRect = ManualPhotoCropMath.imageRect(
            imageSize: imageSize, frameSize: previewFrame,
            scale: 1.75, normalizedOffset: CGSize(width: 0.25, height: -0.3)
        )
        let printRect = ManualPhotoCropMath.imageRect(
            imageSize: imageSize, frameSize: printFrame,
            scale: 1.75, normalizedOffset: CGSize(width: 0.25, height: -0.3)
        )
        let ratio: CGFloat = 6.0
        #expect(abs(printRect.minX - previewRect.minX * ratio) < 0.01)
        #expect(abs(printRect.minY - previewRect.minY * ratio) < 0.01)
        #expect(abs(printRect.width - previewRect.width * ratio) < 0.01)
        #expect(abs(printRect.height - previewRect.height * ratio) < 0.01)
    }

    @Test func cropMathClampsPanToEdgesAndCentersWhenFit() {
        // 2:1 panorama in a 3:2 landscape frame.
        let image = CGSize(width: 2000, height: 1000)
        let frame = CGSize(width: 300, height: 200)

        // At scale 1.0 (fill): drawn size is 400×200. Horizontal slack = 50/300 = 1/6, vertical slack = 0.
        let clampedFill = ManualPhotoCropMath.clampedOffset(CGSize(width: 10, height: 10),
                                                            imageSize: image, frameSize: frame, scale: 1.0)
        #expect(abs(clampedFill.width - (50.0 / 300.0)) < 0.001)
        #expect(abs(clampedFill.height) < 0.001)

        // At fitScale (0.75): drawn size is 300×150. Both axes have zero pan slack (centered).
        let fit = ManualPhotoCropMath.fitScale(imageSize: image, frameSize: frame)
        #expect(abs(fit - 0.75) < 0.001)
        let clampedFit = ManualPhotoCropMath.clampedOffset(CGSize(width: 0.5, height: 0.5),
                                                           imageSize: image, frameSize: frame, scale: fit)
        #expect(clampedFit == .zero)
    }

    // MARK: - Pixel-accurate rendering

    /// Builds a 400×400 image with 4 solid quadrants:
    /// top-left Red, top-right Green, bottom-left Blue, bottom-right Yellow.
    private func quadrantImage() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: 400, height: 400), format: format).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
            UIColor.green.setFill()
            ctx.fill(CGRect(x: 200, y: 0, width: 200, height: 200))
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 200, width: 200, height: 200))
            UIColor.yellow.setFill()
            ctx.fill(CGRect(x: 200, y: 200, width: 200, height: 200))
        }
    }

    private func centerRGB(of jpeg: Data) -> (r: UInt8, g: UInt8, b: UInt8)? {
        guard let image = UIImage(data: jpeg)?.cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let color = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
        return (pixel[0], pixel[1], pixel[2])
    }

    @Test func renderMatchesExactQuadrantCropAndOutputDimensions() throws {
        let squarePaper = PrintPaperSize(id: "4x4", displayName: "4×4", widthMM100: 10160, heightMM100: 10160)
        let source = quadrantImage()

        // Zoom 2× and drag right + down (+0.5, +0.5) -> selects the top-left RED quadrant.
        let redData = try #require(ManualPhotoPrint.renderJPEG(
            image: source, paperSize: squarePaper, orientation: .portrait,
            scale: 2.0, normalizedOffset: CGSize(width: 0.5, height: 0.5)
        ))
        let redImage = try #require(UIImage(data: redData))
        #expect(Int(redImage.size.width) == 1200)
        #expect(Int(redImage.size.height) == 1200)
        let red = try #require(centerRGB(of: redData))
        #expect(red.r > 200 && red.g < 50 && red.b < 50)

        // Zoom 2× and drag left + up (-0.5, -0.5) -> selects the bottom-right YELLOW quadrant.
        let yellowData = try #require(ManualPhotoPrint.renderJPEG(
            image: source, paperSize: squarePaper, orientation: .portrait,
            scale: 2.0, normalizedOffset: CGSize(width: -0.5, height: -0.5)
        ))
        let yellow = try #require(centerRGB(of: yellowData))
        #expect(yellow.r > 200 && yellow.g > 200 && yellow.b < 50)
    }

    @Test func renderAndPrintImageRespectNonFourBySixPaperSizes() async throws {
        let source = quadrantImage()
        let fiveBySeven = PrintPaperSize.fiveBySeven // 1500×2100 portrait at 300 dpi
        // Landscape 5×7 renders 2100×1500.
        let jpeg = try #require(ManualPhotoPrint.renderJPEG(
            image: source, paperSize: fiveBySeven, orientation: .landscape,
            scale: 1.0, normalizedOffset: .zero
        ))
        let cropped = try #require(UIImage(data: jpeg))
        #expect(Int(cropped.size.width) == 2100)
        #expect(Int(cropped.size.height) == 1500)

        // When PrintImage prepares the sheet for the printer, it turns landscape 90° into a portrait 1500×2100 sheet.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ManualPrint-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let printer = await FakePhotoPrinter()
        let queue = await PrintQueue(printer: printer, storageURL: root.appendingPathComponent("print-queue.json"))
        await queue.pause()
        let queued = try await ManualPhotoPrint.saveAndEnqueue(
            jpeg: jpeg, paperSize: fiveBySeven, copies: 2, rootURL: root, printQueue: queue
        )
        #expect(queued.copies == 2)
        #expect(queued.composite.paperSize == fiveBySeven)
        #expect(queued.composite.layoutID == ManualPhotoPrint.layoutID)

        let sheet = try await PrintImage.sheetJPEG(for: queued.composite)
        let sheetImage = try #require(UIImage(data: sheet))
        #expect(Int(sheetImage.size.width) == 1500)
        #expect(Int(sheetImage.size.height) == 2100)

        // Persisted queue reloads the paperSize cleanly across launches.
        let reloaded = await PrintQueue(printer: printer, storageURL: root.appendingPathComponent("print-queue.json"))
        let restored = await reloaded.items.first
        #expect(restored?.composite.paperSize == fiveBySeven)
        #expect(restored?.copies == 2)
    }

    @Test func compositeDecodingRemainsBackwardCompatibleWithoutPaperSize() throws {
        let legacyJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "createdAt": 0,
          "layoutID": "heroAndTwo",
          "layoutName": "Hero + Two",
          "fileURL": "file:///tmp/test.jpg",
          "isTest": false
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(Composite.self, from: legacyJSON)
        #expect(decoded.paperSize == nil)
        #expect(decoded.layoutID == "heroAndTwo")
    }
}
