import XCTest

/// Gallery → a Composite with a collage made from its Shots → Delete everywhere names the collage,
/// and deleting takes both. Seeded with `-collageSamples`; fake devices.
final class DeleteCascadeUITests: XCTestCase {
    private var app: XCUIApplication!
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication.booth(["-fakeDevices", "-skipOnboarding", "-freshStore", "-collageSamples"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
    }

    func testDeletingASourceNamesAndDeletesItsCollage() {
        XCTAssertTrue(app.buttons["startButton"].waitForExistence(timeout: 30))
        enterOperatorMode()
        openSection("Gallery")
        let photos = app.buttons.matching(identifier: "savedComposite")
        XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(photos.count, 2)
        // Newest first: the collage, then the Composite it was made from.
        photos.element(boundBy: 1).tap()
        let delete = app.buttons["deleteEverywhere"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 10))
        delete.tap()

        let confirm = app.buttons["confirmDeleteEverywhere"].firstMatch
        let text = "1 collage made from this photo's Shots will be deleted too."
        let listed = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(waitFor(timeout: 30) { self.acceptSystemAlerts(); return listed.exists && confirm.isEnabled },
                      "the delete page doesn't name the collage")
        attach("1-delete-page")
        confirm.tap()

        let deleteEverywhere = app.buttons["Delete everywhere"].firstMatch
        XCTAssertTrue(deleteEverywhere.waitForExistence(timeout: 10), "no confirmation")
        // The dialog's message: the collage sentence, then the usual warning (the page's row has no warning).
        let message = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", text + " This can't be undone.")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5), "the confirmation doesn't name the collage")
        attach("2-confirmation")
        deleteEverywhere.tap()

        XCTAssertTrue(waitFor(timeout: 20) { self.acceptSystemAlerts(); return photos.count == 0 },
                      "the Gallery still shows \(photos.count) photo(s)")
        attach("3-gallery-empty")
    }

    // MARK: - Helpers

    /// The Photos prompt, when this simulator hasn't answered it yet. Either answer works: the collage
    /// is found without Photos access.
    private func acceptSystemAlerts() {
        for container in [springboard, app!] {
            let alert = container.alerts.firstMatch
            guard alert.exists else { continue }
            for title in ["Allow Full Access", "Allow", "OK", "Don't Allow"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return
            }
        }
    }

    private func waitFor(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return condition()
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Holds the Status Light and types the default PIN.
    private func enterOperatorMode() {
        let light = app.descendants(matching: .any)["statusLight"].firstMatch
        if light.waitForExistence(timeout: 5) {
            light.press(forDuration: 2.5)
        } else {
            let frame = app.frame
            app.coordinate(withNormalizedOffset: CGVector(dx: (frame.width - 33) / frame.width, dy: 33 / frame.height))
                .press(forDuration: 2.5)
        }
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
