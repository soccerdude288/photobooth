import Foundation
import Testing
@testable import PhotoboothPOC

struct BoothThemeTests {
    @Test func oldEventDefaultsToSnapSpot() throws {
        let event = try JSONDecoder().decode(Event.self, from: Data(#"{"name":"Wedding"}"#.utf8))
        #expect(event.themeID == .snapSpot)
        #expect(event.customAccent == nil)
    }

    @Test func unknownThemeFallsBackAndInvalidAccentIsIgnored() throws {
        let event = try JSONDecoder().decode(Event.self, from: Data(#"{"name":"Wedding","themeID":"unknown","customAccent":42}"#.utf8))
        #expect(event.themeID == .snapSpot)
        #expect(event.customAccent == nil)
    }

    @Test func accentInkUsesContrastThreshold() {
        #expect(ThemeAccent.usesDarkInk("#FFFFFF"))
        #expect(!ThemeAccent.usesDarkInk("#101020"))
        #expect(ThemeAccent.usesDarkInk("#FFD60A"))
        #expect(ThemeAccent.color("#xyz") == nil)
    }
}
