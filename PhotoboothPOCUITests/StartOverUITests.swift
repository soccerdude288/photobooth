import XCTest

/// Start over on the capture screens, on fake devices.
final class StartOverUITests: XCTestCase {
    private let app = XCUIApplication.booth()

    override func setUp() {
        continueAfterFailure = false
        app.setBoothArguments(["-fakeDevices", "-skipOnboarding"])
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    /// Attract → Photo Session → Start over on the Countdown → back on the Attract Screen, and the
    /// Gallery gained nothing. (The simulator's Event keeps earlier runs, so compare before and after.)
    func testStartOverOnCountdownDropsTheSession() {
        app.launch()
        let before = galleryPhotos()

        let start = app.buttons["startButton"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        start.tap()
        XCTAssertTrue(app.otherElements["screen.Countdown"].waitForExistence(timeout: 5))
        let startOver = app.buttons["startOverButton"]
        XCTAssertTrue(startOver.waitForExistence(timeout: 2))
        startOver.tap()

        XCTAssertTrue(app.otherElements["screen.Attract"].waitForExistence(timeout: 5))
        // Long enough for a Session that carried on to have reached Review and saved its Composite.
        sleep(8)
        XCTAssertTrue(app.otherElements["screen.Attract"].exists, "The Session came back after Start over")
        let after = galleryPhotos()
        XCTAssertEqual(after.count, before.count, "Start over saved a Composite")
        XCTAssertEqual(after.newest, before.newest, "Start over saved a Composite")
    }

    // MARK: - Helpers

    /// Operator Mode → Gallery: how many Composites it shows and the newest one's label; then back to the booth.
    private func galleryPhotos() -> (count: Int, newest: String?) {
        XCTAssertTrue(app.descendants(matching: .any)["statusLight"].waitForExistence(timeout: 15))
        let frame = app.frame
        app.coordinate(withNormalizedOffset: CGVector(dx: (frame.width - 33) / frame.width, dy: 33 / frame.height))
            .press(forDuration: 2.5)
        for digit in ["1", "2", "3", "4"] {
            XCTAssertTrue(app.buttons["pin\(digit)"].waitForExistence(timeout: 5))
            app.buttons["pin\(digit)"].tap()
        }
        XCTAssertTrue(app.descendants(matching: .any)["screen.OperatorMode"].waitForExistence(timeout: 10))
        revealSection("Gallery").tap()
        XCTAssertTrue(app.navigationBars["Gallery"].waitForExistence(timeout: 10))
        let photos = app.buttons.matching(identifier: "savedComposite")
        _ = photos.firstMatch.waitForExistence(timeout: 3)
        let result = (count: photos.count, newest: photos.firstMatch.exists ? photos.firstMatch.label : nil)
        app.buttons["backToBooth"].firstMatch.tap()
        XCTAssertTrue(app.otherElements["screen.Attract"].waitForExistence(timeout: 10))
        return result
    }

    /// The section's row, on screen: a collapsed split view (iPhone) first pops back to its list.
    private func revealSection(_ title: String) -> XCUIElement {
        let row = app.operatorRow(title)
        let back = app.navigationBars.buttons["BackButton"].firstMatch
        func showing() -> Bool {
            guard row.exists, row.isHittable else { return false }
            let bar = app.navigationBars.firstMatch
            return !bar.exists || row.frame.minY >= bar.frame.maxY - 1
        }
        _ = row.waitForExistence(timeout: 5)
        for _ in 0..<3 where !showing() && back.exists {
            back.tap()
            _ = row.waitForExistence(timeout: 2)
        }
        let list = app.collectionViews.firstMatch
        if !showing() { list.swipeDown() }
        if !showing() { list.swipeUp() }
        return row
    }
}
