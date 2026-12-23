import Testing
import UIKit
@testable import PhotoboothPOC

@Suite("SnapSpot Logo Suite & Protection Rules")
struct SnapSpotLogoTests {
    @Test("All official SnapSpot logo variants load from the app asset catalog")
    func allAssetsPresent() {
        for variant in SnapSpotLogoVariant.allCases {
            #expect(variant.uiImage() != nil, "Missing asset for \(variant.rawValue)")
        }
    }

    @Test("Stacked lockups automatically collapse to the standalone S mark below 100 pt wide")
    func minimumSizeFallback() {
        #expect(SnapSpotLogoVariant.stackedDark.resolved(forWidth: 99) == .markDark)
        #expect(SnapSpotLogoVariant.stackedLight.resolved(forWidth: 80) == .markLight)
        #expect(SnapSpotLogoVariant.monochromeDark.resolved(forWidth: 64) == .markLight)
        #expect(SnapSpotLogoVariant.monochromeReversed.resolved(forWidth: 64) == .markDark)

        // At or above 100 pt wide, the stacked lockup stays intact.
        #expect(SnapSpotLogoVariant.stackedDark.resolved(forWidth: 100) == .stackedDark)
        #expect(SnapSpotLogoVariant.stackedLight.resolved(forWidth: 140) == .stackedLight)
    }
}
