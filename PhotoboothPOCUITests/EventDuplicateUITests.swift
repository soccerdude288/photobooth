import XCTest

/// Events → Duplicate…: copies an Event's setup without its Gallery, and handles Protected Events
/// with a fresh password and recovery key.
final class EventDuplicateUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication.booth()
    }

    func testDuplicatingAnEventCopiesSetupWithoutGallery() {
        app.setBoothArguments(["-fakeDevices", "-skipOnboarding", "-freshStore"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()

        let start = app.buttons["startButton"]
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        enterOperatorMode()

        // Configure recognizable settings on the Event: Name, Pose hints on, Save to Photos off.
        app.openOperatorPage("Name & Look")
        let nameField = app.textFields["eventName"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.replaceText(with: "Jess's 30th")
        app.hideKeyboard()

        app.openOperatorPage("Session")
        setSwitch("poseHints", on: true)

        app.openOperatorPage("Printing & saving")
        setSwitch("saveToPhotos", on: false)

        // Take a Photo Session so the source Event has a photo in its Gallery.
        app.buttons["backToBooth"].firstMatch.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.Review"].waitForExistence(timeout: 90))
        let done = app.buttons["doneButton"]
        if done.waitForExistence(timeout: 5) { done.tap() }
        XCTAssertTrue(start.waitForExistence(timeout: 30))

        enterOperatorMode()
        app.openOperatorPage("Events")

        // Open More actions → Duplicate…
        let more = app.buttons["eventMoreActions"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5) && more.isHittable)
        more.tap()
        let duplicate = app.buttons["Duplicate…"].firstMatch
        XCTAssertTrue(duplicate.waitForExistence(timeout: 5) && duplicate.isHittable)
        duplicate.tap()

        XCTAssertTrue(app.navigationBars["Duplicate Event"].waitForExistence(timeout: 5))
        let copyName = app.textFields["newEventName"]
        XCTAssertTrue(copyName.waitForExistence(timeout: 5))
        XCTAssertEqual(copyName.value as? String, "Jess's 30th copy")
        app.buttons["createEvent"].tap()

        // Both Events appear in the list; the copy is Current with 0 photos.
        XCTAssertTrue(app.staticTexts["Jess's 30th copy"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Jess's 30th"].exists)

        // Gallery of the duplicate is empty.
        app.openOperatorPage("Gallery")
        XCTAssertFalse(app.descendants(matching: .any)["savedComposite"].exists)

        // Settings carried over.
        app.openOperatorPage("Session")
        let poseHints = scrollToSwitch("poseHints")
        XCTAssertEqual(poseHints.value as? String, "1")

        app.openOperatorPage("Printing & saving")
        let saveToPhotos = scrollToSwitch("saveToPhotos")
        XCTAssertEqual(saveToPhotos.value as? String, "0")
    }

    func testDuplicatingAProtectedEventCreatesAFreshProtectedCopy() {
        app.setBoothArguments(["-screen", "operatorStatus"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["screen.OperatorMode"].waitForExistence(timeout: 15))

        // Create a Protected Event first.
        app.openOperatorPage("Events")
        app.buttons["newEvent"].firstMatch.tap()
        let nameField = app.textFields["newEventName"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        nameField.typeText("Secret Gala")
        toggleSwitch(app.switches["protectEvent"], to: true)
        let password = app.secureTextFields["eventPassword"]
        XCTAssertTrue(password.waitForExistence(timeout: 5))
        password.tap()
        password.typeText("first secret")
        let confirm = app.secureTextFields["eventPasswordConfirm"]
        confirm.tap()
        confirm.typeText("first secret")
        app.buttons["createEvent"].tap()

        let key = app.staticTexts["recoveryKey"]
        XCTAssertTrue(key.waitForExistence(timeout: 20))
        let firstKey = key.label
        toggleSwitch(app.switches["recoveryKeySaved"], to: true)
        app.buttons["recoveryKeyDone"].tap()
        XCTAssertTrue(key.waitForNonExistence(timeout: 5))

        // Duplicate the locked Protected Event (no unlock prompt needed).
        let more = app.buttons["eventMoreActions"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5) && more.isHittable)
        more.tap()
        let duplicate = app.buttons["Duplicate…"].firstMatch
        XCTAssertTrue(duplicate.waitForExistence(timeout: 5) && duplicate.isHittable)
        duplicate.tap()

        XCTAssertTrue(app.navigationBars["Duplicate Event"].waitForExistence(timeout: 5))
        let protect = app.switches["protectEvent"]
        XCTAssertTrue(protect.waitForExistence(timeout: 5))
        XCTAssertEqual(protect.value as? String, "1", "Duplicating a Protected Event should default protection on")

        let newPassword = app.secureTextFields["eventPassword"]
        XCTAssertTrue(newPassword.waitForExistence(timeout: 5))
        newPassword.tap()
        newPassword.typeText("second secret")
        let newConfirm = app.secureTextFields["eventPasswordConfirm"]
        newConfirm.tap()
        newConfirm.typeText("second secret")
        app.buttons["createEvent"].tap()

        let secondKeyElement = app.staticTexts["recoveryKey"]
        XCTAssertTrue(secondKeyElement.waitForExistence(timeout: 20))
        XCTAssertNotEqual(secondKeyElement.label, firstKey, "The copy must get its own recovery key")
        toggleSwitch(app.switches["recoveryKeySaved"], to: true)
        app.buttons["recoveryKeyDone"].tap()
        XCTAssertTrue(secondKeyElement.waitForNonExistence(timeout: 5))

        XCTAssertTrue(app.staticTexts["Secret Gala copy"].waitForExistence(timeout: 5))
    }

    // MARK: - Helpers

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

    private func scrollToSwitch(_ id: String) -> XCUIElement {
        let toggle = app.switches[id]
        for _ in 0..<15 where !(toggle.exists && toggle.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.8))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.4)))
        }
        XCTAssertTrue(toggle.isHittable, "\(id) never scrolled into view")
        return toggle
    }

    private func setSwitch(_ id: String, on: Bool) {
        let toggle = scrollToSwitch(id)
        toggleSwitch(toggle, to: on)
    }

    private func toggleSwitch(_ toggle: XCUIElement, to on: Bool) {
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let target = on ? "1" : "0"
        if (toggle.value as? String) != target {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        }
        XCTAssertEqual(toggle.value as? String, target)
    }
}
