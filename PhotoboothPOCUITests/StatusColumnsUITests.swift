import XCTest

/// Status in two columns (the booth iPad, landscape): the page title stays clear of both columns
/// and the columns keep the same top, whichever of them is scrolled.
final class StatusColumnsUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = true
    }

    func testTitleStaysClearOfBothColumns() throws {
        // Printing paused with Prints waiting, so the left column starts with the attention card.
        let app = XCUIApplication.booth(["-screen", "operatorStatus", "-printQueuePaused"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let left = app.collectionViews["screen.OperatorStatus"]
        XCTAssertTrue(left.waitForExistence(timeout: 15))
        let right = app.collectionViews["operatorStatus.devices"]
        guard right.waitForExistence(timeout: 5) else { throw XCTSkip("Compact: one column") }

        check(app, "at launch")
        right.swipeUp()
        snap(app, "right scrolled up")
        right.swipeDown()
        right.swipeDown()
        check(app, "after scrolling the devices")
        left.swipeUp()
        snap(app, "left scrolled up")
        left.swipeDown()
        left.swipeDown()
        check(app, "after scrolling the Print Queue")

        // Other pages and back, as an Operator does: coming back used to leave the left column 35 pt lower.
        for (page, name) in [("gallery", "Gallery"), ("printer", "Printer")] {
            app.descendants(matching: .any)["operatorSection.\(page)"].firstMatch.tap()
            XCTAssertTrue(right.waitForNonExistence(timeout: 5))
            Thread.sleep(forTimeInterval: 1)
            snap(app, page)
            // Whatever Status does with its title, the other pages keep theirs.
            let title = app.navigationBars.staticTexts[name].firstMatch
            XCTAssertTrue(title.exists, "\(name) title")
            XCTAssertGreaterThan(title.frame.height, 30, "\(name) keeps its large title")
            app.descendants(matching: .any)["operatorSection.status"].firstMatch.tap()
            XCTAssertTrue(right.waitForExistence(timeout: 5))
            check(app, "after \(page)")
        }
    }

    /// Text large enough that both columns scroll: nothing shows through the bar, and both come back level.
    func testColumnsScrollBelowTheTitle() throws {
        let app = XCUIApplication.booth(["-screen", "operatorStatus", "-printQueuePaused",
                                         "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let left = app.collectionViews["screen.OperatorStatus"]
        XCTAssertTrue(left.waitForExistence(timeout: 15))
        let right = app.collectionViews["operatorStatus.devices"]
        guard right.waitForExistence(timeout: 5) else { throw XCTSkip("Compact: one column") }
        let bar = app.navigationBars["Status"]
        check(app, "large text")
        for column in [left, right] {
            column.swipeUp()
            Thread.sleep(forTimeInterval: 1.5)
            snap(app, "scrolled \(column.identifier)")
            XCTAssertGreaterThanOrEqual(left.frame.minY, bar.frame.maxY, "left column below the bar")
            XCTAssertGreaterThanOrEqual(right.frame.minY, bar.frame.maxY, "right column below the bar")
        }
        for column in [left, right] { column.swipeDown(); column.swipeDown() }
        check(app, "large text, scrolled back")
    }

    private func check(_ app: XCUIApplication, _ when: String) {
        // Let a bounce settle.
        Thread.sleep(forTimeInterval: 1.5)
        snap(app, when)
        let attention = app.descendants(matching: .any)["statusAttention"].firstMatch
        let devices = app.staticTexts["Devices"].firstMatch
        XCTAssertTrue(attention.exists, "attention \(when)")
        XCTAssertTrue(devices.exists, "Devices \(when)")
        let titles = app.navigationBars.staticTexts.matching(NSPredicate(format: "label == 'Status'")).allElementsBoundByIndex
        XCTAssertFalse(titles.isEmpty, "title \(when)")
        for title in titles {
            XCTAssertLessThanOrEqual(title.frame.maxY, attention.frame.minY, "title over the attention card \(when)")
            XCTAssertLessThanOrEqual(title.frame.maxY, devices.frame.minY, "title over the devices \(when)")
        }
        XCTAssertEqual(attention.frame.minY, devices.frame.minY, accuracy: 4, "columns start apart \(when)")
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
