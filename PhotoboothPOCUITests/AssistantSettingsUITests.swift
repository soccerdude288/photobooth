import XCTest

/// Operator Mode → AI assistant on `-screen aiAssistant`: an in-memory key and the fake provider,
/// so nothing reaches the Keychain or the network.
final class AssistantSettingsUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testKeyEntryTestAndModelSettings() {
        let app = XCUIApplication.booth(["-screen", "aiAssistant"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["screen.AIAssistant"].waitForExistence(timeout: 15))
        XCTAssertTrue(any["assistant.onlineNote"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["AI assistant"].firstMatch.exists)

        let keyField = app.secureTextFields["assistant.keyField"]
        XCTAssertTrue(keyField.waitForExistence(timeout: 5))
        keyField.tap()
        keyField.typeText("sk-ui-test-key")
        app.buttons["assistant.saveKey"].tap()

        // Only "Saved" is shown afterwards, never the key.
        XCTAssertTrue(any["assistant.keyStatus"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["sk-ui-test-key"].exists)
        XCTAssertFalse(keyField.exists)

        app.buttons["assistant.testKey"].tap()
        XCTAssertTrue(any["assistant.testResult"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "The key works")).firstMatch.exists)

        // The pickers list the (fake) account's models once the key is saved.
        XCTAssertTrue(any["assistant.modelsLoaded"].firstMatch.waitForExistence(timeout: 5))
        let chat = app.buttons["assistant.chatModel"].firstMatch
        let reset = app.buttons["assistant.resetModels"]
        let form = app.collectionViews.firstMatch
        for _ in 0..<5 where !chat.isHittable { form.swipeUp() }
        XCTAssertFalse(reset.isEnabled)

        // Pick a listed model.
        chat.tap()
        let mini = app.buttons["gpt-6.1-sol-mini"].firstMatch
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["text-embedding-3-large"].exists)
        mini.tap()
        XCTAssertTrue(reset.waitForEnabled())
        reset.tap()
        XCTAssertFalse(reset.isEnabled)

        // Or type one the list doesn't have.
        chat.tap()
        let custom = app.buttons["Custom…"].firstMatch
        XCTAssertTrue(custom.waitForExistence(timeout: 5))
        custom.tap()
        let field = app.textFields["assistant.chatModel.custom"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("my-model\n")
        XCTAssertTrue(reset.waitForEnabled())
        reset.tap()
        XCTAssertFalse(reset.isEnabled)

        for _ in 0..<5 where !app.buttons["assistant.removeKey"].isHittable { form.swipeDown() }
        app.buttons["assistant.removeKey"].tap()
        let confirm = app.buttons["assistant.confirmRemoveKey"].firstMatch
        if !confirm.waitForExistence(timeout: 5) {
            add(XCTAttachment(screenshot: app.screenshot()))
            XCTFail("No remove-key confirmation:\n\(app.debugDescription)")
        }
        confirm.tap()
        XCTAssertTrue(keyField.waitForExistence(timeout: 5))
    }
}

private extension XCUIElement {
    func waitForEnabled(timeout: TimeInterval = 5) -> Bool {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: self)
        return XCTWaiter().wait(for: [done], timeout: timeout) == .completed
    }
}
