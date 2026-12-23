import XCTest

/// Events → Delete originals on fake devices: the Session's Original Shots go and the Gallery
/// still shows its Composite.
final class DeleteOriginalsUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication.booth(["-fakeDevices", "-skipOnboarding", "-freshStore"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
    }

    func testDeletingOriginalsKeepsTheComposite() {
        let start = app.buttons["startButton"]
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        // Save to Photos off, so no Photos prompt: the test doesn't depend on the library.
        enterOperatorMode()
        turnOffSaveToPhotos()
        app.buttons["backToBooth"].firstMatch.tap()

        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.Review"].waitForExistence(timeout: 90))
        // Original Shots are kept once Review ends; wait for it to time out back to the start screen.
        XCTAssertTrue(start.waitForExistence(timeout: 120), "Review never ended")

        enterOperatorMode()
        openSection("Events")
        let size = app.staticTexts["originalsSize"].firstMatch
        XCTAssertTrue(size.waitForExistence(timeout: 10), "the Event shows no Original Shots")
        attach("1-events-with-originals")
        XCTAssertFalse(app.buttons["deleteOriginals"].exists, "Delete originals should stay inside the More menu")
        XCTAssertFalse(app.buttons["Delete original Shots…"].exists, "Delete original Shots should not be exposed inline")
        let more = app.buttons["eventMoreActions"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5) && more.isHittable, "no More actions menu")
        more.tap()
        let delete = app.buttons["Delete original Shots…"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5) && delete.isHittable, "no Delete original Shots menu item")
        attach("1b-events-more-menu")
        delete.tap()

        let confirm = app.buttons["confirmDeleteOriginals"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "no confirmation")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "camera's memory card")).firstMatch.exists)
        attach("2-confirmation")
        confirm.tap()

        XCTAssertTrue(size.waitForNonExistence(timeout: 10), "the Original Shots are still listed")
        attach("3-originals-deleted")
        // More menu stays available for Duplicate…, without Delete original Shots once they are gone.
        XCTAssertTrue(more.waitForExistence(timeout: 5) && more.isHittable)
        if app.buttons["exportEvent"].firstMatch.isHittable {
            // Regular width keeps Party reel and Export inline.
            XCTAssertTrue(app.buttons["makeReelForEvent"].firstMatch.isHittable)
            more.tap()
            XCTAssertTrue(app.buttons["Duplicate…"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Delete original Shots…"].exists)
            app.navigationBars["Events"].tap()
        } else {
            // Compact width keeps Party reel, Export and Duplicate in the More menu, without Delete original Shots.
            more.tap()
            XCTAssertTrue(app.buttons["Export…"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["Duplicate…"].exists)
            XCTAssertFalse(app.buttons["Delete original Shots…"].exists)
            // Dismiss the menu before navigating away.
            app.navigationBars["Events"].tap()
        }

        openSection("Gallery")
        XCTAssertTrue(app.descendants(matching: .any)["savedComposite"].firstMatch.waitForExistence(timeout: 10))
        attach("4-gallery")
    }

    // MARK: - Helpers

    private func turnOffSaveToPhotos() {
        openSection("Printing & saving")
        let toggle = app.switches["saveToPhotos"]
        // A long form: drag inside the detail pane (the sidebar is on the left on an iPad).
        for _ in 0..<15 where !(toggle.exists && toggle.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.8))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.4)))
        }
        XCTAssertTrue(toggle.isHittable, "Save to Photos never scrolled into view")
        // The row's label doesn't toggle; tap the switch at the trailing edge.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "0")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Holds the Status Light and types the default PIN.
    private func enterOperatorMode() {
        let frame = app.frame
        app.coordinate(withNormalizedOffset: CGVector(dx: (frame.width - 33) / frame.width, dy: 33 / frame.height))
            .press(forDuration: 2.5)
        for digit in ["1", "2", "3", "4"] {
            XCTAssertTrue(app.buttons["pin\(digit)"].waitForExistence(timeout: 10))
            app.buttons["pin\(digit)"].tap()
        }
        XCTAssertTrue(app.descendants(matching: .any)["screen.OperatorMode"].waitForExistence(timeout: 10))
    }

    /// Opens an Operator Mode section from the sidebar (iPad) or the section list (iPhone).
    private func openSection(_ title: String) {
        let row = app.operatorRow(title)
        let back = app.navigationBars.buttons["BackButton"].firstMatch
        for _ in 0..<3 where !(row.exists && row.isHittable) && back.exists {
            back.tap()
            _ = row.waitForExistence(timeout: 2)
        }
        row.tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10), "\(title) did not open")
    }
}
