import XCTest

/// Camera → Shutter timing: the lead with its measured note, and the release-delay slider.
final class ShutterTimingUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication.booth(["-screen", "operatorCamera"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    private func scrollTo(_ element: XCUIElement) {
        for swipe in 0..<30 {
            if element.waitForExistence(timeout: 0.5), element.isHittable { break }
            if swipe < 20 { app.swipeUp() } else { app.swipeDown() }
        }
        XCTAssertTrue(element.exists && element.isHittable, "the element never scrolled into view")
    }

    private func attachScreenshot(named name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testReleaseDelaySliderSitsUnderShutterTiming() {
        XCTAssertTrue(app.navigationBars["Camera"].waitForExistence(timeout: 20))
        // On a phone the Operator sidebar opens over the list.
        let hideSidebar = app.buttons["Hide Sidebar"]
        if hideSidebar.waitForExistence(timeout: 3) { hideSidebar.tap() }

        let reset = element("shutterTimingReset")
        scrollTo(reset)
        // The test sandbox starts on the defaults, whatever the device's own settings are.
        XCTAssertFalse(reset.isEnabled)

        let lead = app.sliders["shutterLeadSlider"]
        XCTAssertEqual(lead.value as? String, "200 ms")
        XCTAssertEqual(element("shutterLeadMeasured").label, "Measured on the A7 III: about 200 ms.")
        let releaseDelay = app.sliders["shutterReleaseDelaySlider"]
        XCTAssertEqual(releaseDelay.value as? String, "75 ms")
        XCTAssertEqual(element("shutterReleaseDelayExplanation").label,
                       "The flash shows this long after the camera presses its shutter.")
        attachScreenshot(named: "shutter-timing-defaults")

        releaseDelay.adjust(toNormalizedSliderPosition: 1)
        // A drag lands near the end, not exactly on it (295 ms on an iPad).
        let moved = (releaseDelay.value as? String).flatMap { Int($0.replacingOccurrences(of: " ms", with: "")) }
        XCTAssertGreaterThanOrEqual(moved ?? 0, 250)
        XCTAssertEqual(lead.value as? String, "200 ms")
        XCTAssertTrue(reset.isEnabled)
        attachScreenshot(named: "shutter-timing-moved")

        reset.tap()
        let backToDefault = NSPredicate(format: "value == %@", "75 ms")
        wait(for: [expectation(for: backToDefault, evaluatedWith: releaseDelay)], timeout: 3)
        XCTAssertFalse(reset.isEnabled)
    }
}
