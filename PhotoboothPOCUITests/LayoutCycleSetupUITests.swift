import XCTest

/// Layouts & Overlay's "Cycle Layouts" toggle and its checklist.
final class LayoutCycleSetupUITests: XCTestCase {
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
        for swipe in 0..<60 {
            if element.waitForExistence(timeout: 0.5), element.isHittable { break }
            if swipe < 40 { app.swipeUp() } else { app.swipeDown() }
        }
        XCTAssertTrue(element.exists && element.isHittable, "the element never scrolled into view")
    }

    private func flip(_ toggle: XCUIElement) {
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
    }

    private func attachScreenshot(named name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testTurnOnTickThreeLayoutsAndUntickOne() {
        XCTAssertTrue(app.navigationBars["Layouts & Overlay"].waitForExistence(timeout: 20))
        // On a phone the Operator sidebar opens over the list.
        let hideSidebar = app.buttons["Hide Sidebar"]
        if hideSidebar.waitForExistence(timeout: 3) { hideSidebar.tap() }

        // Off by default: no checklist.
        let toggle = element("layoutCycle")
        scrollTo(toggle)
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(element("layoutCycleExplanation").exists)
        attachScreenshot(named: "layoutCycle-off")

        // On: the explanation, and the Event's own Collage Layout ticked first.
        flip(toggle)
        scrollTo(app.buttons["layoutCycleChoose"].firstMatch)
        app.buttons["layoutCycleChoose"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Cycle Layouts"].waitForExistence(timeout: 5))
        let explanation = element("layoutCycleExplanation")
        XCTAssertTrue(explanation.waitForExistence(timeout: 3))
        XCTAssertEqual(explanation.label,
                       "Each photo Session uses the next Layout, shuffled. Layouts the other way up from your Overlay print without it.")
        let count = element("layoutCycleCount")
        scrollTo(count)
        XCTAssertEqual(count.label, "Tick at least two Layouts to start cycling.")
        let own = element("cycleLayout.heroAndTwo")
        scrollTo(own)
        XCTAssertTrue(own.isSelected, "the Event's Collage Layout starts ticked")
        XCTAssertFalse(own.label.contains("Other way up"))
        attachScreenshot(named: "layoutCycle-on")

        // Tick three more (a strip, a Polaroid, a grid), then untick one.
        let strip = element("cycleLayout.stripOfThree")
        let polaroid = element("cycleLayout.polaroid")
        let grid = element("cycleLayout.classicFourUp")
        for row in [grid, polaroid, strip] {
            scrollTo(row)
            XCTAssertFalse(row.isSelected)
            row.tap()
            XCTAssertTrue(row.isSelected)
        }
        scrollTo(strip)
        XCTAssertTrue(strip.label.contains("Other way up"), "a portrait Layout is flagged: \(strip.label)")
        attachScreenshot(named: "layoutCycle-four-ticked")
        scrollTo(polaroid)
        polaroid.tap()
        XCTAssertFalse(polaroid.isSelected)
        scrollTo(count)
        XCTAssertEqual(count.label, "3 Layouts ticked.")
        attachScreenshot(named: "layoutCycle-one-unticked")

        // Off again clears the checklist.
        app.navigationBars["Cycle Layouts"].buttons["BackButton"].firstMatch.tap()
        scrollTo(toggle)
        flip(toggle)
        XCTAssertTrue(waitForGone(app.buttons["layoutCycleChoose"].firstMatch))
    }

    private func waitForGone(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let gone = NSPredicate(format: "exists == false")
        return XCTWaiter().wait(for: [expectation(for: gone, evaluatedWith: element)], timeout: timeout) == .completed
    }
}
