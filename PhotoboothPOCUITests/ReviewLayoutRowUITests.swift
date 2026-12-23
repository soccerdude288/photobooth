import XCTest

/// Review's Layout row: a real Photo Session on fake devices, since a
/// pinned `-screen` Review never switches.
final class ReviewLayoutRowUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication.booth()
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    /// The Event's own landscape Layout (Hero and two): the row shows, a tap re-renders the Composite.
    func testSwitchingFromALandscapeLayout() {
        launchSession(extra: [])
        switchToSecondLayout(named: "landscape")
    }

    /// A portrait Collage Layout offers only portrait Layouts.
    func testSwitchingFromAPortraitLayout() {
        launchSession(extra: ["-collageLayout", "stripOfThree"])
        switchToSecondLayout(named: "portrait")
    }

    /// With the setting off (the default), Review shows no row.
    func testNoRowWhenTheEventDoesNotOfferIt() {
        app.setBoothArguments(["-screen", "review"])
        app.launch()
        XCTAssertTrue(app.images["reviewComposite"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.images["reviewShot1"].exists, "the Shot strip should still show")
        XCTAssertFalse(app.buttons["reviewLayout1"].exists, "no Layout row when the Event doesn't offer it")
        attach("review-off")
    }

    // MARK: - Helpers

    private func launchSession(extra: [String]) {
        app.setBoothArguments(["-fakeDevices", "-skipOnboarding", "-freshStore", "-layoutSwitch"] + extra)
        app.launch()
        let start = app.buttons["startButton"]
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        start.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.Review"].waitForExistence(timeout: 90))
    }

    /// Review's first wait is 10 s, so this taps as soon as the second thumbnail is ready.
    private func switchToSecondLayout(named orientation: String) {
        let composite = app.images["reviewComposite"]
        XCTAssertTrue(composite.waitForExistence(timeout: 5))
        let first = app.buttons["reviewLayout1"], second = app.buttons["reviewLayout2"]
        XCTAssertTrue(first.waitForExistence(timeout: 5), "no Layout row with the setting on")
        XCTAssertTrue(first.isSelected, "the Event's own Layout starts highlighted")
        XCTAssertTrue(first.label.hasPrefix("Layout 1 of "), first.label)
        XCTAssertFalse(app.buttons["reviewLayout4"].exists, "at most 3 Layouts")
        let before = composite.value as? String
        XCTAssertEqual(before, first.label.components(separatedBy: ", ").dropFirst().joined(separator: ", "))

        wait(for: second, toMatch: NSPredicate(format: "isEnabled == true"), timeout: 8, "the second thumbnail never became tappable")
        XCTAssertTrue(second.label.hasPrefix("Layout 2 of "), second.label)
        let name = second.label.components(separatedBy: ", ").dropFirst().joined(separator: ", ")
        XCTAssertNotEqual(name, before)
        attach("\(orientation)-1-before")
        second.tap()

        wait(for: composite, toMatch: NSPredicate(format: "value == %@", name), timeout: 15, "the shown Composite never changed Layout")
        XCTAssertTrue(app.descendants(matching: .any)["screen.Review"].exists, "Review should stay up after a switch")
        wait(for: second, toMatch: NSPredicate(format: "isSelected == true"), timeout: 3, "the picked Layout isn't highlighted")
        XCTAssertFalse(first.isSelected)
        attach("\(orientation)-2-after")
    }

    private func wait(for element: XCUIElement, toMatch predicate: NSPredicate, timeout: TimeInterval, _ message: String) {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: timeout), .completed, message)
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
