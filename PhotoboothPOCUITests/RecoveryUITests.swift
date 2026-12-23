import XCTest

final class RecoveryUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testOperatorCanInspectReimportAndAcknowledgeRescuedOutput() {
        let app = XCUIApplication.booth(["-screen", "operatorStatus", "-recoverySamples"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let status = app.collectionViews["screen.OperatorStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        let history = app.descendants(matching: .any)["saveErrorHistoryLink"]
        for _ in 0..<10 where !history.isHittable { status.swipeUp() }
        XCTAssertTrue(history.isHittable)
        history.tap()
        XCTAssertTrue(app.navigationBars["Save error history"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "backToBooth").count, 1)
        XCTAssertTrue(app.staticTexts["Sample Composite"].firstMatch.exists)
        let acknowledge = app.buttons["Acknowledge error"].firstMatch
        let historyList = app.collectionViews["screen.SaveErrorHistory"]
        for _ in 0..<8 where !acknowledge.isHittable { historyList.swipeUp() }
        XCTAssertTrue(acknowledge.waitForExistence(timeout: 5))
        acknowledge.tap()
        XCTAssertTrue(acknowledge.waitForNonExistence(timeout: 5))
        app.navigationBars["Save error history"].buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        let recovery = app.descendants(matching: .any)["recoveryLink"]
        for _ in 0..<10 where !recovery.isHittable { status.swipeUp() }
        recovery.tap()
        XCTAssertTrue(app.navigationBars["Recovery"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "backToBooth").count, 1)
        let recoveryList = app.collectionViews["screen.Recovery"]
        let reimport = app.buttons["reimportRecovery"].firstMatch
        for _ in 0..<10 where !reimport.isHittable { recoveryList.swipeUp() }
        XCTAssertTrue(reimport.isEnabled)
        reimport.tap()
        XCTAssertTrue(app.staticTexts["recoveryNotice"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Already reimported"].firstMatch.exists)
        let preview = app.buttons["previewRecovery"].firstMatch
        for _ in 0..<5 where !preview.isHittable { recoveryList.swipeUp() }
        preview.tap()
        XCTAssertTrue(app.navigationBars["Composite"].waitForExistence(timeout: 5))
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Composite"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "backToBooth").count, 1)
    }
}
