import XCTest

/// Name & Look's Look picker: the seasonal Looks (Halloween, Fall, then Vintage Harvest Tea, last in the row) are there,
/// can be picked, and picking one offers its print templates.
final class LookPickerUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication.booth(["-screen", "eventLook"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    /// Scrolls the page, down and then back up, until `element` is on screen.
    private func scrollTo(_ element: XCUIElement) {
        for swipe in 0..<24 {
            if element.waitForExistence(timeout: 1), element.isHittable { break }
            if swipe < 12 { app.swipeUp() } else { app.swipeDown() }
        }
        XCTAssertTrue(element.exists && element.isHittable, "the element never scrolled into view")
    }

    private func attachScreenshot(named name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testHalloweenIsInTheLookPickerAndOffersItsPrints() {
        pickLookAndAcceptItsPrints(id: "halloween", name: "Halloween")
    }

    /// Fall is the card after Halloween.
    func testFallIsInTheLookPickerAndOffersItsPrints() {
        pickLookAndAcceptItsPrints(id: "fall", name: "Fall")
    }

    /// Vintage Harvest Tea is after Fall.
    func testVintageHarvestTeaIsInTheLookPickerAndOffersItsPrints() {
        pickLookAndAcceptItsPrints(id: "vintageHarvestTea", name: "Vintage Harvest Tea")
    }

    /// Toile is the last card in the row.
    func testToileIsInTheLookPickerAndOffersItsPrints() {
        pickLookAndAcceptItsPrints(id: "toile", name: "Toile")
    }

    /// Launches Toile's Welcome (Attract) screen in landscape and portrait to verify light-ground
    /// legibility and capture optional visual proofs when `TOILE_SHOTS_DIR` is set.
    func testToileWelcomeScreensRenderCleanly() throws {
        let dir = ProcessInfo.processInfo.environment["TOILE_SHOTS_DIR"].map { URL(fileURLWithPath: $0) }
        if let dir { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }

        app.terminate()
        let landscape = XCUIApplication.booth([
            "-screen", "attract", "-theme", "toile", "-eventName", "Caroline + Jordan", "-orientation", "landscape",
        ])
        XCUIDevice.shared.orientation = .landscapeLeft
        landscape.launch()
        XCTAssertTrue(landscape.otherElements["screen.Attract"].waitForExistence(timeout: 20))
        XCTAssertTrue(landscape.buttons["startButton"].waitForExistence(timeout: 5))
        if let dir {
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("welcome-toile-landscape.png"))
        }
        landscape.terminate()

        let portrait = XCUIApplication.booth([
            "-screen", "attract", "-theme", "toile", "-eventName", "Caroline + Jordan", "-orientation", "portrait",
        ])
        XCUIDevice.shared.orientation = .portrait
        portrait.launch()
        XCTAssertTrue(portrait.otherElements["screen.Attract"].waitForExistence(timeout: 20))
        XCTAssertTrue(portrait.buttons["startButton"].waitForExistence(timeout: 5))
        if let dir {
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("welcome-toile-portrait.png"))
        }
        portrait.terminate()
    }

    private func pickLookAndAcceptItsPrints(id: String, name: String) {
        XCTAssertTrue(app.navigationBars["Name & Look"].waitForExistence(timeout: 20))
        // On a phone the Operator sidebar opens over the list.
        let hideSidebar = app.buttons["Hide Sidebar"]
        if hideSidebar.waitForExistence(timeout: 3) { hideSidebar.tap() }

        // The Look row scrolls sideways; the seasonal Looks are near its end.
        let first = element("theme.editorial")
        scrollTo(first)
        let card = app.buttons["theme.\(id)"]
        for _ in 0..<16 {
            if card.exists, card.frame.minX >= 0, card.frame.maxX <= app.frame.width, card.isHittable { break }
            let row = app.scrollViews.containing(.button, identifier: "theme.editorial").firstMatch
            // A swipe can carry the row past a card that isn't the last (Toile follows the seasonal Looks).
            let passed = card.exists && card.frame.maxX <= app.frame.width / 2
            if passed, row.exists {
                row.swipeRight(velocity: .slow)
            } else if row.exists {
                row.swipeLeft()
            } else if first.exists && first.isHittable {
                first.swipeLeft()
            } else {
                app.scrollViews.containing(.button, identifier: "theme.studio").firstMatch.swipeLeft()
            }
        }
        XCTAssertTrue(card.isHittable, "No \(name) card in the Look picker")
        XCTAssertEqual(card.label, name)
        attachScreenshot(named: "look-picker-\(id)")
        card.tap()

        // The sample Event's Layouts are plain built-ins, so the Look's templates are offered.
        let offer = element("printTemplates.switch")
        scrollTo(offer)
        attachScreenshot(named: "look-picker-\(id)-offer")
        offer.tap()
        XCTAssertTrue(waitForGone(offer), "Accepting the print templates left the offer up")
        app.openOperatorPage("Layouts & Overlay")
        scrollTo(app.buttons["layoutRole.collage"].firstMatch)
        app.buttons["layoutRole.collage"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Collage Layout"].waitForExistence(timeout: 5))
        let tab = element("layoutTab.collage.look.\(id)")
        scrollTo(tab)
        tab.tap()
        let collage = element("layout.\(id)-collage")
        XCTAssertTrue(collage.waitForExistence(timeout: 3), "\(name)'s collage isn't in its tab")
        scrollTo(collage)
        XCTAssertTrue(collage.isSelected, "Accepting the offer didn't select \(name)'s collage")
        attachScreenshot(named: "look-picker-\(id)-layouts")
    }

    private func waitForGone(_ element: XCUIElement) -> Bool {
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element)
        return XCTWaiter().wait(for: [gone], timeout: 5) == .completed
    }
}
