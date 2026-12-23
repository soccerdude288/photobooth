import SwiftUI
import Testing
import UIKit
@testable import PhotoboothPOC

@Suite("SnapSpot Flagship Look & Print Templates")
struct SnapSpotLookTests {
    @Test("SnapSpot Look leads BoothLookID and resolves exact brand colors and fonts")
    func snapSpotLookResolution() {
        #expect(BoothLookID.allCases.first == .snapSpot)

        let look = BoothLook.resolve(id: .snapSpot)
        #expect(ThemeAccent.hex(look.ground) == SnapSpotBrand.studioObsidianHex)
        #expect(ThemeAccent.hex(look.ink) == SnapSpotBrand.softBackdropHex)
        #expect(ThemeAccent.hex(look.accent) == SnapSpotBrand.flashCoralHex)
        #expect(ThemeAccent.hex(look.glow) == SnapSpotBrand.electricVioletHex)
        #expect(look.displayFace.family == SnapSpotBrand.displayFamily)
        #expect(look.bodyFace.family == SnapSpotBrand.bodyFamily)
        #expect(look.monoFace?.family == SnapSpotBrand.monoFamily)
        #expect(look.buttonShape == .snapSpotBlock)
        #expect(look.motif == .viewfinderFrame)
    }

    @Test("New Events default to SnapSpot Look with watermark on; old Events decode watermark off")
    func eventWatermarkDefaults() throws {
        let fresh = Event(name: "Launch Night")
        #expect(fresh.themeID == .snapSpot)
        #expect(fresh.showBrandWatermark == true)

        let customLook = Event(name: "Garden Wedding", themeID: .weddingEditorial)
        #expect(customLook.showBrandWatermark == false)

        let legacyJSON = #"{"name":"Old Party","themeID":"editorial"}"#
        let decoded = try JSONDecoder().decode(Event.self, from: Data(legacyJSON.utf8))
        #expect(decoded.themeID == .editorial)
        #expect(decoded.showBrandWatermark == false)
    }

    @Test("SnapSpot print templates render cleanly with and without watermark")
    func snapSpotPrintTemplatesRender() {
        let templates = PrintTemplates.templates(forLook: BoothLookID.snapSpot.rawValue)
        #expect(templates.count == 3)
        let ids = Set(templates.map(\.id))
        #expect(ids == ["snapSpot-single", "snapSpot-strip", "snapSpot-collage"])

        let sample = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400)).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        }
        let renderer = CompositeRenderer()
        let caption = FooterCaption(eventName: "Launch Party")
        for template in templates {
            let shots = Array(repeating: sample, count: max(template.shotCount, 1))
            let withWatermark = renderer.render(shots: shots, layout: template, overlay: nil,
                                                caption: caption, scale: 0.25, showBrandWatermark: true)
            let withoutWatermark = renderer.render(shots: shots, layout: template, overlay: nil,
                                                   caption: caption, scale: 0.25, showBrandWatermark: false)
            #expect(withWatermark.size.width > 0 && withWatermark.size.height > 0)
            #expect(withoutWatermark.size.width > 0 && withoutWatermark.size.height > 0)
        }
    }
}
