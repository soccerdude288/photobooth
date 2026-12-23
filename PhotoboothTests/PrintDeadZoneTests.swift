import CoreGraphics
import Foundation
import ImageIO
import Testing
import UIKit
@testable import PhotoboothPOC

/// The temporary print-head dead-zone workaround (`PrintDeadZone`): settings that
/// persist, where the band falls on a 4×6 and on a cut strip sheet, how the sheet is fitted, and that only the
/// printer's copy changes.
@MainActor
struct PrintDeadZoneTests {
    private let red = UIColor(red: 1, green: 0, blue: 0, alpha: 1)
    private let blue = UIColor(red: 0, green: 0, blue: 1, alpha: 1)

    private func zone(_ edge: PrintDeadZone.Edge, _ mode: PrintDeadZone.Mode = .shrinkToFit, mm: Double = 10) -> PrintDeadZone {
        PrintDeadZone(isEnabled: true, widths: [edge: mm], mode: mode)
    }

    private func zone(_ widths: [PrintDeadZone.Edge: Double], _ mode: PrintDeadZone.Mode = .shrinkToFit) -> PrintDeadZone {
        PrintDeadZone(isEnabled: true, widths: widths, mode: mode)
    }

    private func freshDefaults() -> UserDefaults {
        let name = "PrintDeadZoneTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    // MARK: Settings

    @Test func defaultsAreOffTenMillimetresShrinkToFit() {
        let store = PrintDeadZoneStore(defaults: freshDefaults())
        #expect(store.zone == PrintDeadZone())
        #expect(!store.zone.isEnabled)
        #expect(store.zone.activeEdges == [.bottom])
        #expect(store.zone[.bottom] == 10)
        #expect(store.zone.mode == .shrinkToFit)
        #expect(PrintDeadZone.widthStep == 0.5)
    }

    @Test func settingsSurviveARestart() {
        let defaults = freshDefaults()
        let store = PrintDeadZoneStore(defaults: defaults)
        let saved = PrintDeadZone(isEnabled: true, widths: [.top: 10, .bottom: 6.5], mode: .shift)
        store.zone = saved
        #expect(PrintDeadZoneStore(defaults: defaults).zone == saved)
    }

    @Test func build49sOneEdgeSettingBecomesThatEdgesBand() {
        let defaults = freshDefaults()
        defaults.set(Data(#"{"isEnabled":true,"edge":"left","widthMM":12.5,"mode":"shift"}"#.utf8), forKey: PrintDeadZoneStore.key)
        #expect(PrintDeadZoneStore(defaults: defaults).zone == PrintDeadZone(isEnabled: true, widths: [.left: 12.5], mode: .shift))
    }

    @Test func theSummaryNamesEveryBand() {
        #expect(zone([.top: 10, .bottom: 6.5]).summary == "Top 10 mm, bottom 6.5 mm, shrink to fit")
        #expect(zone([:]).summary == "No bands set")
    }

    @Test func aSavedSettingWithAnUnknownValueKeepsTheRest() throws {
        let defaults = freshDefaults()
        let json = #"{"isEnabled":true,"top":"wide","bottom":7.5,"mode":"shift","future":1}"#
        defaults.set(Data(json.utf8), forKey: PrintDeadZoneStore.key)
        let zone = PrintDeadZoneStore(defaults: defaults).zone
        #expect(zone == PrintDeadZone(isEnabled: true, widths: [.bottom: 7.5], mode: .shift))
    }

    // MARK: Where the band falls

    @Test func theBandIsTheWidthInSheetPixelsAlongItsEdge() {
        // 10 mm at 300 dpi is 118.1 px, rounded up so no blank pixel is left.
        #expect(DeadZoneSheet(zone: zone(.bottom), kind: .photo, layout: nil).band(.bottom) == CGRect(x: 0, y: 1681, width: 1200, height: 119))
        #expect(DeadZoneSheet(zone: zone(.top), kind: .photo, layout: nil).band(.top) == CGRect(x: 0, y: 0, width: 1200, height: 119))
        #expect(DeadZoneSheet(zone: zone(.left), kind: .photo, layout: nil).band(.left) == CGRect(x: 0, y: 0, width: 119, height: 1800))
        #expect(DeadZoneSheet(zone: zone(.right), kind: .photo, layout: nil).band(.right) == CGRect(x: 1081, y: 0, width: 119, height: 1800))
        #expect(DeadZoneSheet(zone: zone(.top, mm: 0.5), kind: .photo, layout: nil).band(.top)?.height == 6)
        #expect(DeadZoneSheet(zone: zone(.top), kind: .photo, layout: nil).band(.bottom) == nil)
        #expect(DeadZoneSheet(zone: zone([.top: 10, .bottom: 5]), kind: .photo, layout: nil).bands.count == 2)
    }

    @Test func onAStripSheetASideBandTouchesOneStripAndAnEndBandBoth() {
        #expect(DeadZoneSheet(zone: zone(.left), kind: .strips, layout: nil).stripsTouched == [0])
        #expect(DeadZoneSheet(zone: zone(.right), kind: .strips, layout: nil).stripsTouched == [1])
        #expect(DeadZoneSheet(zone: zone(.top), kind: .strips, layout: nil).stripsTouched == [0, 1])
        #expect(DeadZoneSheet(zone: zone(.bottom), kind: .strips, layout: nil).stripsTouched == [0, 1])
        #expect(DeadZoneSheet(zone: zone(.bottom), kind: .photo, layout: nil).stripsTouched == [])
    }

    // MARK: Fitting

    @Test func shrinkToFitKeepsTheShapeAndCentresInWhatsLeft() throws {
        let part = try #require(DeadZoneSheet(zone: zone(.bottom), kind: .photo, layout: nil).parts.first)
        guard case let .redraw(destination, clip) = part.plan else { Issue.record("expected a redraw"); return }
        #expect(clip == destination.intersection(CGRect(x: 0, y: 0, width: 1200, height: 1681)))
        #expect(abs(destination.height - 1681) < 0.01)
        #expect(abs(destination.width / destination.height - 1200.0 / 1800.0) < 0.0001)
        #expect(abs(destination.midX - 600) < 0.01)
        #expect(destination.minY >= 0 && destination.maxY <= 1681.01)
    }

    @Test func shiftMovesAwayFromTheBandByItsWidth() throws {
        let part = try #require(DeadZoneSheet(zone: zone(.left, .shift), kind: .photo, layout: nil).parts.first)
        #expect(part.plan == .redraw(destination: CGRect(x: 119, y: 0, width: 1200, height: 1800),
                                     clip: CGRect(x: 119, y: 0, width: 1081, height: 1800)))
    }

    @Test func topAndBottomBandsShrinkThePrintBetweenThem() throws {
        let part = try #require(DeadZoneSheet(zone: zone([.top: 10, .bottom: 5]), kind: .photo, layout: nil).parts.first)
        #expect(part.bands.count == 2)
        guard case let .redraw(destination, clip) = part.plan else { Issue.record("expected a redraw"); return }
        // 10 mm = 119 px, 5 mm = 60 px.
        #expect(clip == destination.intersection(CGRect(x: 0, y: 119, width: 1200, height: 1621)))
        #expect(abs(destination.height - 1621) < 0.01)
        #expect(abs(destination.midY - clip.midY) < 0.01 && abs(destination.midX - 600) < 0.01)
    }

    @Test func shiftBetweenOppositeBandsMovesByTheirDifference() throws {
        let part = try #require(DeadZoneSheet(zone: zone([.top: 10, .bottom: 5], .shift), kind: .photo, layout: nil).parts.first)
        #expect(part.plan == .redraw(destination: CGRect(x: 0, y: 59, width: 1200, height: 1800),
                                     clip: CGRect(x: 0, y: 119, width: 1200, height: 1621)))
    }

    @Test func topAndBottomBandsArePaintedOnBothStrips() {
        let out = DeadZoneSheet(zone: zone([.top: 10, .bottom: 10]), kind: .strips, content: nil, background: blue)
            .apply(to: halves(left: red, right: UIColor.green))
        for x in [300, 900] {
            #expect(pixel(out, x, 30) == blue.rgb)
            #expect(pixel(out, x, 1770) == blue.rgb)
        }
        #expect(pixel(out, 300, 900) == red.rgb)
        #expect(pixel(out, 900, 900) == UIColor.green.rgb)
        // Shrunk strips leave background beside the cut, never a sliver of the other strip.
        #expect(pixel(out, 595, 900) == blue.rgb)
        #expect(pixel(out, 605, 900) == blue.rgb)
    }

    @Test func eachStripIsFittedOnItsOwnSoTheCutStaysInTheMiddle() throws {
        let parts = DeadZoneSheet(zone: zone(.left), kind: .strips, layout: nil).parts
        #expect(parts.count == 2)
        #expect(parts[1].plan == .untouched)
        guard case let .redraw(destination, clip) = parts[0].plan else { Issue.record("expected a redraw"); return }
        #expect(clip == destination.intersection(CGRect(x: 119, y: 0, width: 481, height: 1800)))
        #expect(destination.minX >= 119 && destination.maxX <= 600.01)

        let ends = DeadZoneSheet(zone: zone(.top), kind: .strips, layout: nil).parts
        for (part, region) in zip(ends, DeadZoneSheet.regions(.strips)) {
            guard case let .redraw(destination, _) = part.plan else { Issue.record("expected a redraw"); continue }
            #expect(abs(destination.midX - region.midX) < 0.01)
        }
    }

    @Test func theWideBorderLayoutsNeedNoScalingOnAnyEdge() {
        for layout in BuiltInLayouts.wideBorder {
            for mode in PrintDeadZone.Mode.allCases {
                for edge in PrintDeadZone.Edge.allCases {
                    let sheet = DeadZoneSheet(zone: zone(edge, mode, mm: 12), kind: PrintSheetKind(layoutID: layout.id), layout: layout)
                    #expect(sheet.needsNoScaling, "\(layout.id) \(edge)")
                }
                let everyEdge = zone([.top: 12, .bottom: 12, .left: 12, .right: 12], mode)
                #expect(DeadZoneSheet(zone: everyEdge, kind: PrintSheetKind(layoutID: layout.id), layout: layout).needsNoScaling, "\(layout.id)")
            }
        }
    }

    @Test func theEverydayLayoutsAreFittedWhereTheyReachThe40PixelMargin() {
        // The sheet's left edge is a landscape Layout's top, which all of these reach.
        for id in ["heroAndTwo", "stripPair", "polaroid", "fullBleedLogo"] {
            let layout = BuiltInLayouts.layout(id: id)
            let sheet = DeadZoneSheet(zone: zone(.left), kind: PrintSheetKind(layoutID: id), layout: layout)
            #expect(!sheet.needsNoScaling, "\(id)")
        }
        // Polaroid single leaves 170 px at its sides, the sheet's top and bottom: a 10 mm band there moves nothing.
        #expect(DeadZoneSheet(zone: zone(.bottom), kind: .photo, layout: BuiltInLayouts.polaroid).needsNoScaling)
    }

    @Test func aLandscapeCanvasTurnsAsThePrinterSheetDoes() {
        // PrintImage turns a landscape Composite so its top edge is the sheet's left and its left edge the sheet's bottom.
        let canvas = CGSize(width: 1800, height: 1200)
        #expect(DeadZoneSheet.toSheet(CGRect(x: 0, y: 0, width: 180, height: 120), canvas: canvas)
                == CGRect(x: 0, y: 1620, width: 120, height: 180))
        let portrait = CGSize(width: 1200, height: 1800)
        #expect(DeadZoneSheet.toSheet(CGRect(x: 10, y: 20, width: 30, height: 40), canvas: portrait) == CGRect(x: 10, y: 20, width: 30, height: 40))
    }

    @Test func theBandIsPaintedTheTemplatesBackgroundOrWhite() {
        #expect(LayoutColor.hex(DeadZoneSheet.background(of: nil)) == "#FFFFFF")
        #expect(LayoutColor.hex(DeadZoneSheet.background(of: BuiltInLayouts.editorialPortrait)) == "#F2EBDD")
        #expect(LayoutColor.hex(DeadZoneSheet.background(of: BuiltInLayouts.fullBleedLogo)) == "#000000")
        if let designed = BuiltInLayouts.all.first(where: { $0.design != nil }), let design = designed.design,
           let style = PrintLook.style(id: design.lookID) {
            #expect(LayoutColor.hex(DeadZoneSheet.background(of: designed)) == style.palette.ground.uppercased())
        }
    }

    // MARK: Pixels

    @Test func shrinkPaintsTheBandAndKeepsThePrintInsideTheRest() throws {
        let sheet = DeadZoneSheet(zone: zone(.bottom), kind: .photo, content: nil, background: blue)
        let out = sheet.apply(to: solid(red))
        #expect(pixel(out, 600, 1750) == blue.rgb)    // in the band
        #expect(pixel(out, 600, 900) == red.rgb)      // the print, shrunk
        #expect(pixel(out, 5, 900) == blue.rgb)       // beside the shrunk print
    }

    @Test func aStripBandLeavesTheOtherStripAlone() throws {
        let original = halves(left: red, right: UIColor.green)
        let out = DeadZoneSheet(zone: zone(.left), kind: .strips, content: nil, background: blue).apply(to: original)
        #expect(pixel(out, 50, 900) == blue.rgb)
        #expect(pixel(out, 360, 900) == red.rgb)
        #expect(pixel(out, 900, 900) == UIColor.green.rgb)
        #expect(pixel(out, 601, 5) == UIColor.green.rgb)
    }

    @Test func thePrinterCopyChangesButTheSavedCompositeDoesNot() async throws {
        let url = try composite(red, layoutID: "heroAndTwo")
        let before = try Data(contentsOf: url)
        let store = PrintDeadZoneStore(defaults: freshDefaults())
        store.zone = zone(.top)
        let composite = Composite(layoutID: "heroAndTwo", layoutName: "Hero", fileURL: url)
        let printed = try #require(decode(try await PrintImage.sheetJPEG(for: composite, deadZone: store)))
        #expect(printed.width == 1200 && printed.height == 1800)
        #expect(near(pixel(printed, 600, 40), DeadZoneSheet.background(of: BuiltInLayouts.heroAndTwo)))
        #expect(near(pixel(printed, 600, 900), red))
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func offOrForTheCalibrationSheetThePrintIsUnchanged() async throws {
        let url = try composite(red, layoutID: "heroAndTwo")
        let store = PrintDeadZoneStore(defaults: freshDefaults())
        let plain = try await PrintImage.portraitJPEG(at: url)
        #expect(try await PrintImage.sheetJPEG(for: Composite(layoutID: "heroAndTwo", layoutName: "", fileURL: url), deadZone: store) == plain)
        store.zone = zone(.top)
        let calibration = Composite(layoutID: DeadZoneCalibration.layoutID, layoutName: "", fileURL: url, isTest: true)
        #expect(try await PrintImage.sheetJPEG(for: calibration, deadZone: store) == plain)
    }

    @Test func theCalibrationSheetIsAPortrait4x6WithARulerAtEveryEdge() throws {
        let image = try #require(DeadZoneCalibration.image(current: zone(.bottom)).cgImage)
        #expect(image.width == 1200 && image.height == 1800)
        // Each edge's middle ruler starts at the paper's edge.
        #expect(isDark(pixel(image, 600, 2)))
        #expect(isDark(pixel(image, 600, 1797)))
        #expect(isDark(pixel(image, 2, 900)))
        #expect(isDark(pixel(image, 1197, 900)))
    }

    @Test func theWideBorderStripsAreCutLikeTheStripPair() {
        #expect(PrintSheetKind(layoutID: "wideBorderStrips") == .strips)
        #expect(PrintSheetKind(layoutID: "wideBorderSingle") == .photo)
        #expect(BuiltInLayouts.wideBorder.allSatisfy { BuiltInLayouts.layout(id: $0.id) != nil })
    }

    /// Writes previews and the calibration sheet as PNGs for a look by eye, when DEAD_ZONE_SHOTS_DIR is set.
    @Test func writesSamplePreviews() throws {
        guard let path = ProcessInfo.processInfo.environment["DEAD_ZONE_SHOTS_DIR"] else { return }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let shots = LayoutThumbnails.sampleShots(width: 900)
        let caption = FooterCaption(eventName: "Jess's 30th")
        let cases: [(String, PrintDeadZone)] = [
            ("heroAndTwo", zone(.bottom)), ("heroAndTwo", zone(.left, .shift)), ("stripPair", zone(.left)),
            ("stripPair", zone(.top)), ("wideBorderStrips", zone(.right)), ("wideBorderSingle", zone(.bottom)),
            ("heroAndTwo", zone([.top: 10, .bottom: 10])), ("stripPair", zone([.top: 10, .bottom: 6])),
        ]
        for (id, zone) in cases {
            let layout = try #require(BuiltInLayouts.layout(id: id))
            let rendered = try #require(DeadZonePreview.render(layout: layout, zone: zone, overlay: nil, caption: caption,
                                                               images: .none, shots: shots))
            try rendered.image.pngData()?.write(to: directory.appendingPathComponent("\(id)-\(zone.activeEdges.map(\.rawValue).joined(separator: "+"))-\(zone.mode).png"))
        }
        try DeadZoneCalibration.image(current: zone(.bottom)).pngData()?.write(to: directory.appendingPathComponent("calibration.png"))
    }

    // MARK: Helpers

    private func solid(_ color: UIColor) -> CGImage { halves(left: color, right: color) }

    private func halves(left: UIColor, right: UIColor) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: DeadZoneSheet.size, format: format).image { context in
            left.setFill(); context.fill(CGRect(x: 0, y: 0, width: 600, height: 1800))
            right.setFill(); context.fill(CGRect(x: 600, y: 0, width: 600, height: 1800))
        }.cgImage!
    }

    private func composite(_ color: UIColor, layoutID: String) throws -> URL {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1800, height: 1200), format: format).image { context in
            color.setFill(); context.fill(CGRect(x: 0, y: 0, width: 1800, height: 1200))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DeadZone-\(UUID().uuidString).jpg")
        try image.jpegData(compressionQuality: 0.95)!.write(to: url)
        return url
    }

    private func decode(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return Array(bytes.prefix(3))
    }

    /// Within JPEG noise of `color`.
    private func near(_ rgb: [UInt8], _ color: UIColor) -> Bool {
        zip(rgb, color.rgb).allSatisfy { abs(Int($0) - Int($1)) <= 6 }
    }

    private func isDark(_ rgb: [UInt8]) -> Bool { rgb.allSatisfy { $0 < 90 } }
}

private extension UIColor {
    var rgb: [UInt8] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b].map { UInt8((min(max($0, 0), 1) * 255).rounded()) }
    }
}
