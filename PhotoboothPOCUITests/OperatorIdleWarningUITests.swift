import XCTest
import UIKit

final class OperatorIdleWarningUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication.booth(["-screen", "operatorStatus", "-idleWarning"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let window = app.windows.firstMatch
        if UIDevice.current.userInterfaceIdiom == .phone {
            let portrait = NSPredicate { _, _ in window.frame.height > window.frame.width }
            wait(for: [expectation(for: portrait, evaluatedWith: nil)], timeout: 5)
        }
        return app
    }

    @MainActor
    func testWarningShowsAtTheTopAndStayDismissesIt() {
        let app = launch()
        let banner = app.otherElements["idleWarning"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["idleWarningText"].label.hasPrefix("Closing Operator Mode in"))
        XCTAssertTrue(app.buttons["backToBooth"].firstMatch.isHittable)
        // Banner sits above the screen, inside the window.
        XCTAssertTrue(app.windows.firstMatch.frame.contains(banner.frame))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "idleWarning"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["idleStay"].tap()
        XCTAssertFalse(banner.exists)
        XCTAssertTrue(app.otherElements["screen.OperatorMode"].exists)
    }
    @MainActor
    func testTouchingWarningTextDismissesIt() {
        let app = launch()
        let banner = app.otherElements["idleWarning"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        app.staticTexts["idleWarningText"].tap()
        XCTAssertTrue(banner.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["screen.OperatorMode"].exists)
    }
}
