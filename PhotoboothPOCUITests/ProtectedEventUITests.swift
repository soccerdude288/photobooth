import XCTest

final class ProtectedEventUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication.booth()
    }

    func testCreatingAProtectedEventShowsItsRecoveryKeyAndHidesSaveToPhotos() {
        app.setBoothArguments(["-screen", "operatorStatus"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["screen.OperatorMode"].waitForExistence(timeout: 15))
        createProtectedEvent(named: "Secret Wedding", password: "correct horse")

        XCTAssertTrue(app.images["protectedEventBadge"].firstMatch.waitForExistence(timeout: 5)
                      || app.descendants(matching: .any)["protectedEventBadge"].firstMatch.exists)
        // No Save to Photos and no recent photos on the pages that hold them.
        openSection("Printing & saving")
        XCTAssertTrue(app.switches["printingEnabled"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["protectedEventNote"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["saveToPhotos"].exists)
        openSection("Start screen")
        let note = app.staticTexts["A Protected Event's start screen never shows recent photos."]
        for _ in 0..<8 where !note.exists {
            // Drag inside the detail pane (the sidebar is on the left on an iPad).
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.8))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.3)))
        }
        XCTAssertTrue(note.exists)
        XCTAssertFalse(app.switches["showRecentOnStart"].exists)
    }

    /// A Photo Session on a Protected Event, then the Gallery: it asks for the password, shows the
    /// Composite once unlocked, and asks again after Back to booth.
    func testTheGalleryAsksForThePasswordAndLocksAgainOnLeaving() {
        app.setBoothArguments(["-fakeDevices", "-skipOnboarding", "-freshStore"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        XCTAssertTrue(app.buttons["startButton"].waitForExistence(timeout: 20))
        enterOperatorMode()
        createProtectedEvent(named: "Secret Wedding", password: "correct horse")
        app.buttons["backToBooth"].firstMatch.tap()

        XCTAssertTrue(app.buttons["startButton"].waitForExistence(timeout: 10))
        app.buttons["startButton"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.Review"].waitForExistence(timeout: 90))

        enterOperatorMode()
        openSection("Gallery")
        let password = app.secureTextFields["unlockPassword"]
        XCTAssertTrue(password.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["savedComposite"].exists)
        password.tap()
        password.typeText("not it")
        app.buttons["unlockEvent"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["unlockError"].waitForExistence(timeout: 15))
        attach("3-unlock-wrong-password")
        password.tap()
        password.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 10) + "correct horse")
        app.buttons["unlockEvent"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["savedComposite"].firstMatch.waitForExistence(timeout: 20))
        attach("4-unlocked-gallery")

        app.buttons["backToBooth"].firstMatch.tap()
        XCTAssertTrue(app.buttons["startButton"].waitForExistence(timeout: 10))
        enterOperatorMode()
        openSection("Gallery")
        XCTAssertTrue(app.secureTextFields["unlockPassword"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["savedComposite"].exists)
    }

    // MARK: - Helpers

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Holds the Status Light and types the default PIN.
    func enterOperatorMode() {
        let frame = app.frame
        app.coordinate(withNormalizedOffset: CGVector(dx: (frame.width - 33) / frame.width, dy: 33 / frame.height))
            .press(forDuration: 2.5)
        for digit in ["1", "2", "3", "4"] {
            XCTAssertTrue(app.buttons["pin\(digit)"].waitForExistence(timeout: 10))
            app.buttons["pin\(digit)"].tap()
        }
        XCTAssertTrue(app.descendants(matching: .any)["screen.OperatorMode"].waitForExistence(timeout: 10))
    }

    /// From Operator Mode: Events → New Event with a password, through the recovery key step.
    func createProtectedEvent(named name: String, password: String) {
        openSection("Events")
        app.buttons["newEvent"].firstMatch.tap()
        let nameField = app.textFields["newEventName"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        nameField.typeText(name)
        turnOn(app.switches["protectEvent"])
        let passwordField = app.secureTextFields["eventPassword"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 5))
        passwordField.tap()
        passwordField.typeText(password)
        let confirm = app.secureTextFields["eventPasswordConfirm"]
        confirm.tap()
        confirm.typeText(password)
        attach("1-new-event")
        app.buttons["createEvent"].tap()

        let key = app.staticTexts["recoveryKey"]
        XCTAssertTrue(key.waitForExistence(timeout: 20))
        XCTAssertEqual(key.label.count, 29)
        attach("2-recovery-key")
        let done = app.buttons["recoveryKeyDone"]
        XCTAssertFalse(done.isEnabled)
        turnOn(app.switches["recoveryKeySaved"])
        XCTAssertTrue(done.isEnabled)
        done.tap()
        XCTAssertTrue(key.waitForNonExistence(timeout: 5))
    }

    private func turnOn(_ toggle: XCUIElement) {
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        // The row's label doesn't toggle; tap the switch at the trailing edge.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1")
    }

    /// Opens an Operator Mode section from the sidebar (iPad) or the section list (a collapsed
    /// split view on iPhone).
    func openSection(_ title: String) {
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
