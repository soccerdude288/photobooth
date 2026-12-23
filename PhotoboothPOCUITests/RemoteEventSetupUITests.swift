import XCTest

/// Event setup from the Remote against the in-app demo booth (`-remoteDemoBooth`), over real TLS:
/// edit, Save, and the booth's setup changes.
final class RemoteEventSetupUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication.booth(["-role", "remote", "-remoteDemoBooth"])
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft
        app.launch()
    }

    func testSaveChangesTheBoothsEvent() {
        let booth = app.buttons.matching(identifier: "pairedBooth").matching(NSPredicate(format: "label CONTAINS 'Demo booth'")).firstMatch
        XCTAssertTrue(booth.waitForExistence(timeout: 15))
        booth.tap()
        XCTAssertTrue(app.descendants(matching: .any)["remoteFreshness"].waitForExistence(timeout: 15))

        app.buttons["remoteOpenEventSetup"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["remoteSetupPrimary"].firstMatch.waitForExistence(timeout: 15))
        let name = app.textFields["remoteSetupName"].firstMatch
        reveal(name)
        XCTAssertEqual(name.value as? String, "Demo Party")
        let save = app.buttons["remoteSetupSave"].firstMatch
        XCTAssertFalse(save.isEnabled, "Save is on with nothing changed")

        // Rename the Event and turn printing off (the demo booth prints).
        name.replaceText(with: "Garden Party")
        let printing = app.switches["remoteSetupPrinting"].firstMatch
        // Put the keyboard away (the swipes would start on it), then scroll down to Printing.
        app.hideKeyboard()
        reveal(printing)
        XCTAssertEqual(printing.value as? String, "1")
        printing.switches.firstMatch.tap()
        XCTAssertEqual(printing.value as? String, "0")

        XCTAssertTrue(save.isEnabled, "Save is off: \(blocker())")
        save.tap()
        let outcome = app.descendants(matching: .any)["remoteSetupOutcome"].firstMatch
        XCTAssertTrue(outcome.waitForExistence(timeout: 10) || reveal(outcome).exists)
        XCTAssertEqual(outcome.value as? String, "ok", outcome.label)
        // Reloaded from the booth: nothing left to save, and the new name is the booth's.
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(reveal(app.textFields["remoteSetupName"].firstMatch).value as? String, "Garden Party")

        // The dashboard shows the booth's new state.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let printingOff = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Garden Party'")).firstMatch
        XCTAssertTrue(printingOff.waitForExistence(timeout: 10), "the dashboard still shows the old Event name")
    }

    /// Scrolls the form until `element` is on screen: down first, then back up.
    @discardableResult
    private func reveal(_ element: XCUIElement) -> XCUIElement {
        // The form itself: on iPad the booth list behind it can be the first collection view.
        let form = app.collectionViews["remoteEventSetup"]
        let list = form.exists ? form : app.collectionViews.firstMatch
        let visible = { element.exists && element.isHittable }
        for down in [false, true] {
            var swipes = 0
            while !visible(), swipes < 12 {
                if down { list.swipeDown(velocity: .slow) } else { list.swipeUp(velocity: .slow) }
                swipes += 1
            }
        }
        XCTAssertTrue(visible(), "can't reach \(element)")
        return element
    }

    private func blocker() -> String {
        let blocker = app.descendants(matching: .any)["remoteSetupBlocker"].firstMatch
        return blocker.exists ? blocker.label : "no reason shown"
    }
}
