import XCTest

final class OperatorEntryUITests: XCTestCase {
    private func launch(screen: String) -> XCUIApplication {
        let app = XCUIApplication.booth(["-screen", screen])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        return app
    }

    /// Near the dot (24 pt in from the top and right, plus its radius), where a finger would land.
    /// By coordinate: the simulator's letterboxed window can put the dot's own frame off screen.
    private func statusLightPoint(in app: XCUIApplication) -> XCUICoordinate {
        let frame = app.frame
        return app.coordinate(withNormalizedOffset: CGVector(dx: (frame.width - 33) / frame.width, dy: 33 / frame.height))
    }

    func testHoldingTheStatusLightOpensThePinPad() {
        let app = launch(screen: "attract")
        let light = app.descendants(matching: .any)["statusLight"]
        XCTAssertTrue(light.waitForExistence(timeout: 10))
        statusLightPoint(in: app).press(forDuration: 2.5)
        XCTAssertTrue(app.descendants(matching: .any)["screen.OperatorPin"].waitForExistence(timeout: 5))
    }

    /// The window recognizer watches touches beside the Status Light too, without taking them
    /// from the Guest's Start over button on the right edge of the Countdown.
    func testGuestButtonBesideTheHoldZoneStillRespondsToATap() {
        let app = XCUIApplication.booth(["-fakeDevices", "-skipOnboarding"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        XCTAssertTrue(app.buttons["startButton"].waitForExistence(timeout: 15))
        app.buttons["startButton"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.Countdown"].waitForExistence(timeout: 5))
        let startOver = app.buttons["startOverButton"]
        XCTAssertTrue(startOver.waitForExistence(timeout: 2))
        startOver.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.Attract"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["screen.OperatorPin"].exists)
    }

    func testAShortPressDoesNotOpenThePinPad() {
        let app = launch(screen: "attract")
        let light = app.descendants(matching: .any)["statusLight"]
        XCTAssertTrue(light.waitForExistence(timeout: 10))
        statusLightPoint(in: app).press(forDuration: 1)
        XCTAssertFalse(app.descendants(matching: .any)["screen.OperatorPin"].waitForExistence(timeout: 2))
    }

    func testHoldingAwayFromTheStatusLightDoesNothing() {
        let app = launch(screen: "attract")
        XCTAssertTrue(app.descendants(matching: .any)["statusLight"].waitForExistence(timeout: 10))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.04)).press(forDuration: 3)
        XCTAssertFalse(app.descendants(matching: .any)["screen.OperatorPin"].waitForExistence(timeout: 2))
    }
    /// On a phone Operator Mode turns upright, and Back to booth turns the booth landscape again.
    /// An iPad stays landscape throughout.
    func testOperatorModeIsPortraitOnAPhone() {
        let app = launch(screen: "operatorPin")
        for digit in ["1", "2", "3", "4"] {
            XCTAssertTrue(app.buttons["pin\(digit)"].waitForExistence(timeout: 10))
            app.buttons["pin\(digit)"].tap()
        }
        XCTAssertTrue(app.descendants(matching: .any)["screen.OperatorMode"].waitForExistence(timeout: 10))
        let window = app.windows.firstMatch
        let isPhone = min(window.frame.width, window.frame.height) < 600
        let upright = NSPredicate { _, _ in window.frame.height > window.frame.width }
        if isPhone {
            wait(for: [expectation(for: upright, evaluatedWith: nil)], timeout: 5)
        } else {
            XCTAssertGreaterThan(window.frame.width, window.frame.height)
        }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["backToBooth"].firstMatch.tap()
        let landscape = NSPredicate { _, _ in window.frame.width > window.frame.height }
        wait(for: [expectation(for: landscape, evaluatedWith: nil)], timeout: 5)
        XCTAssertTrue(app.descendants(matching: .any)["statusLight"].waitForExistence(timeout: 10))
    }

    /// PIN → every page, and the pages pushed from Device & tools → Back to booth. A regular-width split view
    /// lands on Status beside the sidebar; a collapsed one (iPhone landscape) lands on the section
    /// list and each section goes back to it.
    func testEverySectionIsReachableAndBackToBoothIsAlwaysOne() {
        let app = launch(screen: "operatorPin")
        for digit in ["1", "2", "3", "4"] {
            XCTAssertTrue(app.buttons["pin\(digit)"].waitForExistence(timeout: 10))
            app.buttons["pin\(digit)"].tap()
        }
        XCTAssertTrue(app.descendants(matching: .any)["screen.OperatorMode"].waitForExistence(timeout: 10))
        let exit = app.buttons.matching(identifier: "backToBooth")
        XCTAssertTrue(exit.firstMatch.waitForExistence(timeout: 5))
        let collapsed = !app.descendants(matching: .any)["screen.OperatorStatus"].waitForExistence(timeout: 3)
        XCTAssertEqual(exit.count, 1)

        for title in XCUIApplication.operatorPageTitles {
            app.openOperatorPage(title)
            XCTAssertEqual(exit.count, 1, "\(title) shows \(exit.count) Back to booth buttons")
            if title == "Device & tools" {
                for (link, page) in [("operatorPINLink", "Operator PIN"), ("aiAssistantLink", "AI assistant"), ("diagnosticsLink", "Diagnostics")] {
                    let row = app.descendants(matching: .any)[link].firstMatch
                    XCTAssertTrue(row.waitForExistence(timeout: 5), "\(title) has no \(link)")
                    row.tap()
                    XCTAssertTrue(app.navigationBars[page].waitForExistence(timeout: 5), "\(page) did not open")
                    XCTAssertEqual(exit.count, 1, "\(page) shows \(exit.count) Back to booth buttons")
                    app.navigationBars.buttons["BackButton"].firstMatch.tap()
                    XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
                }
            }
            if collapsed {
                let back = app.navigationBars.buttons["BackButton"].firstMatch
                back.tap()
                XCTAssertTrue(back.waitForNonExistence(timeout: 5), "No way back from \(title)")
                XCTAssertEqual(exit.count, 1)
            }
        }
        exit.firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.Attract"].waitForExistence(timeout: 5))
    }

    /// A row on Status opens its device's page, and a booth iPad shows every sidebar row at once.
    func testADeviceRowOnStatusOpensItsPageAndTheSidebarFits() {
        let app = launch(screen: "operatorStatus")
        XCTAssertTrue(app.descendants(matching: .any)["screen.OperatorStatus"].firstMatch.waitForExistence(timeout: 15))
        if min(app.frame.width, app.frame.height) > 700 {
            for title in XCUIApplication.operatorPageTitles {
                XCTAssertTrue(app.operatorRow(title).isHittable, "\(title) is off the sidebar's screen")
            }
            XCTAssertLessThanOrEqual(app.operatorRow("Device & tools").frame.maxY, app.buttons["backToBooth"].firstMatch.frame.minY)
        }
        let printer = app.buttons["deviceRow.printer"].firstMatch
        for _ in 0..<8 where !(printer.exists && printer.isHittable) { app.collectionViews["screen.OperatorStatus"].swipeUp() }
        printer.tap()
        XCTAssertTrue(app.navigationBars["Printer"].waitForExistence(timeout: 5))
    }

    /// The PIN changes from Device & tools; a mismatch can't be saved.
    func testThePINChangesFromDeviceAndTools() {
        let app = launch(screen: "operatorDevice")
        let link = app.descendants(matching: .any)["operatorPINLink"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 15))
        link.tap()
        let save = app.buttons["saveOperatorPIN"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        let entry = app.secureTextFields["onboardingPIN"], confirm = app.secureTextFields["onboardingPINConfirm"]
        entry.tap()
        entry.typeText("2468")
        confirm.tap()
        confirm.typeText("2469")
        XCTAssertFalse(save.isEnabled, "a mismatched PIN can be saved")
        confirm.typeText(XCUIKeyboardKey.delete.rawValue)
        confirm.typeText("8")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.navigationBars["Device & tools"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Still 1234"].exists)
    }
}
