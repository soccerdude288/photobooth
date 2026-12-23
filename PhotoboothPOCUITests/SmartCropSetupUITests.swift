import XCTest

/// Layouts & Overlay's Smart crop toggle.
final class SmartCropSetupUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication.booth(["-screen", "eventLayouts"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    /// Scrolls the page, down and then back up, until `element` is on screen.
    private func scrollTo(_ element: XCUIElement) {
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

    func testSmartCropIsOnForANewEventAndTurnsOff() {
        XCTAssertTrue(app.navigationBars["Layouts & Overlay"].waitForExistence(timeout: 20))
        // On a phone the Operator sidebar opens over the list.
        let hideSidebar = app.buttons["Hide Sidebar"]
        if hideSidebar.waitForExistence(timeout: 3) { hideSidebar.tap() }

        let toggle = element("smartCrop")
        scrollTo(toggle)
        XCTAssertEqual(toggle.value as? String, "1")
        let footer = app.staticTexts["Keeps people in frame when a photo is cropped to fit a slot."]
        for _ in 0..<3 where !footer.exists { app.swipeUp() }
        XCTAssertTrue(footer.exists)
        scrollTo(toggle)
        attachScreenshot(named: "smartCrop-on")

        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        attachScreenshot(named: "smartCrop-off")
    }
}
