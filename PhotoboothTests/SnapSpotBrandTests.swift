import SwiftUI
import Testing
import UIKit
@testable import PhotoboothPOC

@Suite("SnapSpot Brand Tokens & Fonts")
struct SnapSpotBrandTests {
    @Test("All three brand font families are bundled and resolve in UIKit")
    func brandFontsRegistered() {
        let bricolage = PrintFonts.font(SnapSpotBrand.displayFamily, size: 24, weight: .bold, fallback: .sans, heavy: true)
        #expect(bricolage.familyName == SnapSpotBrand.displayFamily)

        let jakarta = PrintFonts.font(SnapSpotBrand.bodyFamily, size: 17, weight: .medium, fallback: .sans, heavy: false)
        #expect(jakarta.familyName == SnapSpotBrand.bodyFamily)

        let monoReg = UIFont(name: "SpaceMono-Regular", size: 14)
        let monoBold = UIFont(name: "SpaceMono-Bold", size: 14)
        #expect(monoReg?.familyName == SnapSpotBrand.monoFamily)
        #expect(monoBold?.familyName == SnapSpotBrand.monoFamily)
    }

    @Test("Brand palette meets WCAG contrast invariants without clamping Flash Coral")
    func brandContrastInvariants() {
        let backdropOnObsidian = ContrastGuard.ratio(SnapSpotBrand.softBackdrop, SnapSpotBrand.studioObsidian)
        #expect(backdropOnObsidian >= 15.0)

        let coralOnObsidian = ContrastGuard.ratio(SnapSpotBrand.flashCoral, SnapSpotBrand.studioObsidian)
        #expect(coralOnObsidian >= ContrastGuard.textMinimum)

        let inkOnCoral = ContrastGuard.ratio(SnapSpotBrand.inkOnCoral, SnapSpotBrand.flashCoral)
        #expect(inkOnCoral >= ContrastGuard.textMinimum)

        let violetOnObsidian = ContrastGuard.ratio(SnapSpotBrand.electricViolet, SnapSpotBrand.studioObsidian)
        #expect(violetOnObsidian >= ContrastGuard.graphicMinimum)

        // ContrastGuard must leave Flash Coral unclamped on Studio Obsidian.
        let clamped = ContrastGuard.clamp(SnapSpotBrand.flashCoral, on: SnapSpotBrand.studioObsidian, minimum: ContrastGuard.textMinimum)
        #expect(ThemeAccent.hex(clamped) == SnapSpotBrand.flashCoralHex)
    }
}
