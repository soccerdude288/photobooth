import XCTest

/// The Main Camera isn't saving Shots to its card: Status says so. The Status Light level itself is
/// `StatusRulesTests`' job, since other reasons (a nearly full simulator disk) can outrank yellow here.
final class CardCopyUITests: XCTestCase {
    private let advice = "set Still Img Save Dest to PC+Camera in the camera menu, with the camera disconnected"

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func openStatus(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication.booth(["-screen", "operatorStatus"] + arguments)
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let status = app.collectionViews["screen.OperatorStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        return app
    }

    private func scroll(to element: XCUIElement, in list: XCUIElement) {
        for _ in 0..<10 where !element.exists { list.swipeUp() }
    }

    func testStatusShowsCardCopyOffAndWhatToDo() {
        let app = openStatus(["-cardCopyOff"])
        let attention = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Card copy is off: \(advice)")).firstMatch
        XCTAssertTrue(attention.waitForExistence(timeout: 5))
        let row = app.staticTexts["Card copy"]
        app.openOperatorPage("Camera")
        scroll(to: row, in: app.collectionViews["screen.OperatorCamera"])
        XCTAssertTrue(row.exists)
        XCTAssertTrue(app.staticTexts["Off"].exists)
        XCTAssertTrue(app.staticTexts["Off: \(advice)."].exists)
    }

    func testStatusShowsCardCopyUnknownWhenTheCameraHasNotSaid() {
        let app = openStatus()
        let row = app.staticTexts["Card copy"]
        app.openOperatorPage("Camera")
        scroll(to: row, in: app.collectionViews["screen.OperatorCamera"])
        XCTAssertTrue(row.exists)
        XCTAssertTrue(app.staticTexts["Unknown"].exists)
        XCTAssertFalse(app.staticTexts["Off: \(advice)."].exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Card copy is off")).firstMatch.exists)
    }
}
