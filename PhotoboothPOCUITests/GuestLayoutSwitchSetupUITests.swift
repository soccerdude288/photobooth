import XCTest

/// Layouts & Overlay's "Guests can change the Layout on Review" toggle and its checklist.
final class GuestLayoutSwitchSetupUITests: XCTestCase {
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
        for swipe in 0..<70 {
            if element.waitForExistence(timeout: 0.5), element.isHittable { break }
            if swipe < 30 { app.swipeUp() } else { app.swipeDown() }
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

    func testToggleShowsTheQualifyingLayoutsForEachPhotoPreset() {
        XCTAssertTrue(app.navigationBars["Layouts & Overlay"].waitForExistence(timeout: 20))
        // On a phone the Operator sidebar opens over the list.
        let hideSidebar = app.buttons["Hide Sidebar"]
        if hideSidebar.waitForExistence(timeout: 3) { hideSidebar.tap() }

        // Off by default: no checklist.
        let toggle = element("guestLayoutSwitch")
        scrollTo(toggle)
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(element("guestLayoutExplanation").exists)
        attachScreenshot(named: "guestLayout-off")

        // On: the sample Event's Hero and two lists the other 3-Shot landscape Layouts, all ticked.
        flip(toggle)
        scrollTo(app.buttons["guestLayoutChoose"].firstMatch)
        app.buttons["guestLayoutChoose"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Layout on Review"].waitForExistence(timeout: 5))
        let explanation = element("guestLayoutExplanation")
        XCTAssertTrue(explanation.waitForExistence(timeout: 3))
        XCTAssertEqual(explanation.label, "Guests see up to 3: this Layout and the first two ticked below.")
        // The list loads rows lazily, so bring each one on screen before reading it.
        let current = element("guestLayoutCurrent.collage")
        scrollTo(current)
        XCTAssertEqual(current.label, "Collage: Hero and two")
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'guestLayout.'")).firstMatch
        scrollTo(first)
        XCTAssertTrue(first.isSelected, "every qualifying Layout starts ticked")
        XCTAssertFalse(element("guestLayout.heroAndTwo").exists, "the Event's own Layout isn't in its checklist")
        attachScreenshot(named: "guestLayout-on")
        first.tap()
        XCTAssertFalse(first.isSelected, "unticking hides it from guests")
        first.tap()
        XCTAssertTrue(first.isSelected)

        // Single with Editorial / Portrait: its checklist offers the other 1-Shot portrait Layout, Wide border
        // single (portrait). (Nothing qualifying is covered by GuestLayoutChoicesTests.)
        app.openOperatorPage("Start screen")
        let alsoSingle = element("also-single")
        scrollTo(alsoSingle)
        flip(alsoSingle)
        app.openOperatorPage("Layouts & Overlay")
        scrollTo(app.buttons["layoutRole.single"].firstMatch)
        app.buttons["layoutRole.single"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Single Layout"].waitForExistence(timeout: 5))
        let portrait = element("layout.editorialPortrait")
        scrollTo(portrait)
        portrait.tap()
        app.openOperatorPage("Layouts & Overlay")
        scrollTo(app.buttons["guestLayoutChoose"].firstMatch)
        app.buttons["guestLayoutChoose"].firstMatch.tap()
        let currentSingle = element("guestLayoutCurrent.single")
        scrollTo(currentSingle)
        XCTAssertEqual(currentSingle.label, "Single photo: Editorial / Portrait")
        let wideBorder = element("guestLayout.wideBorderPortrait")
        scrollTo(wideBorder)
        XCTAssertTrue(wideBorder.isSelected, "every qualifying Layout starts ticked")
        XCTAssertFalse(element("guestLayoutNone.single").exists)
        attachScreenshot(named: "guestLayout-on-single")
    }
}
