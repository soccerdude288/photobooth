import XCTest

final class PrintQueuePauseUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testOperatorCanResumeAndPauseThePrintQueueFromStatus() {
        let app = XCUIApplication.booth(["-screen", "operatorStatus", "-printQueuePaused"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let status = app.collectionViews["screen.OperatorStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Printing paused"].firstMatch.waitForExistence(timeout: 5))
        let quickResume = app.buttons["quickResumePrinting"]
        XCTAssertTrue(quickResume.isHittable)

        let resume = app.buttons["resumePrintQueue"]
        for _ in 0..<10 where !resume.isHittable { status.swipeUp() }
        XCTAssertTrue(resume.isHittable)
        resume.tap()
        let pause = app.buttons["pausePrintQueue"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        XCTAssertFalse(quickResume.exists)

        pause.tap()
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
    }
}
