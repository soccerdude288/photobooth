import XCTest

/// Printing & saving's Keep original Shots toggle and size picker.
final class OriginalsSettingUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication.booth(["-screen", "eventPrinting"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    private func scrollTo(_ element: XCUIElement) {
        // The section sits below the Layout pickers, far down a long form.
        for swipe in 0..<40 {
            if element.waitForExistence(timeout: 0.5), element.isHittable { break }
            if swipe < 30 { app.swipeUp() } else { app.swipeDown() }
        }
        XCTAssertTrue(element.exists && element.isHittable, "the element never scrolled into view")
    }

    private func attachScreenshot(named name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testKeepOriginalsDefaultsToLargeAndOffersEachSize() {
        XCTAssertTrue(app.navigationBars["Printing & saving"].waitForExistence(timeout: 20))
        // On a phone the Operator sidebar opens over the list.
        let hideSidebar = app.buttons["Hide Sidebar"]
        if hideSidebar.waitForExistence(timeout: 3) { hideSidebar.tap() }

        let toggle = element("keepOriginals")
        scrollTo(toggle)
        let explanation = element("originalsSizeExplanation")
        scrollTo(explanation)
        XCTAssertEqual(explanation.label, "Large: about 2 MB a photo, sharp to 8×10.")
        attachScreenshot(named: "originals-large")

        app.buttons["Print"].tap()
        XCTAssertEqual(explanation.label, "Print: about 1 MB a photo, sharp to 4×6.")
        app.buttons["Full"].tap()
        XCTAssertEqual(explanation.label, "Full: the camera's own file, about 6 MB a photo.")

        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        XCTAssertFalse(explanation.waitForExistence(timeout: 1))
        attachScreenshot(named: "originals-off")
    }
}
