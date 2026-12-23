import XCTest

/// The Print Queue on the iPad's Status screen: a Print's preview, and Clear waiting Prints.
final class PrintQueuePreviewUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testOperatorPreviewsAQueuedPrintAndClearsTheQueue() {
        // Two Prints wait in a paused queue, so nothing prints during the test.
        let app = XCUIApplication.booth(["-screen", "operatorStatus", "-printQueuePaused"])
        // The booth runs landscape; a simulator left in portrait scrolls the list sideways.
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let status = app.collectionViews["screen.OperatorStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))

        let preview = app.buttons["previewPrint"].firstMatch
        for _ in 0..<10 where !preview.isHittable { status.swipeUp() }
        XCTAssertTrue(preview.isHittable)
        preview.tap()
        let image = app.descendants(matching: .any)["printQueuePreviewImage"]
        XCTAssertTrue(image.waitForExistence(timeout: 5))
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'image'"), object: image)
        XCTAssertEqual(XCTWaiter().wait(for: [loaded], timeout: 5), .completed)
        app.buttons["closePrintQueuePreview"].tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 5))

        let clear = app.buttons["clearPrintQueue"]
        for _ in 0..<10 where !clear.isHittable { status.swipeUp() }
        XCTAssertTrue(clear.isHittable)
        clear.tap()
        let confirm = app.buttons["confirmClearPrintQueue"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["No Prints waiting"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["clearPrintQueue"].exists)
        XCTAssertFalse(app.buttons["previewPrint"].exists)
    }

    func testOperatorCancelsOnlyTheChosenPrints() {
        let app = XCUIApplication.booth(["-screen", "operatorStatus", "-printQueuePaused"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let status = app.collectionViews["screen.OperatorStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))

        let select = app.buttons["selectPrints"]
        for _ in 0..<10 where !select.isHittable { status.swipeUp() }
        XCTAssertTrue(select.isHittable)
        select.tap()
        let cancelChosen = app.buttons["cancelSelectedPrints"]
        XCTAssertTrue(cancelChosen.waitForExistence(timeout: 5))
        XCTAssertFalse(cancelChosen.isEnabled, "nothing chosen yet")
        let checks = app.buttons.matching(identifier: "selectPrint")
        XCTAssertEqual(checks.count, 2)
        checks.element(boundBy: 0).tap()
        XCTAssertEqual(checks.element(boundBy: 0).value as? String, "selected")
        XCTAssertTrue(cancelChosen.isEnabled)
        XCTAssertEqual(cancelChosen.label, "Cancel 1 Print")
        cancelChosen.tap()
        let confirm = app.buttons["confirmCancelSelectedPrints"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()

        // One Print is left, and the list is out of choosing.
        let previews = app.buttons.matching(identifier: "previewPrint")
        XCTAssertTrue(app.buttons["clearPrintQueue"].waitForExistence(timeout: 5))
        XCTAssertEqual(previews.count, 1)
        XCTAssertFalse(app.buttons["selectPrint"].exists)
        XCTAssertFalse(app.buttons["selectPrints"].exists, "Select needs two Prints to choose from")
    }
}
