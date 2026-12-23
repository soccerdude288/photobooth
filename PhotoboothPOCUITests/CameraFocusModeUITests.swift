import XCTest

/// The Main Camera is in AF-S while the Event offers Messages: Status says to set AF-C. Whether the row
/// appears for each focus mode and Event is `StatusRulesTests`' job.
final class CameraFocusModeUITests: XCTestCase {
    private let advice = "Camera in AF-S: videos may drift out of focus. Set AF-C on the camera."

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func openStatus(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication.booth(["-screen", "operatorStatus"] + arguments)
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        XCTAssertTrue(app.collectionViews["screen.OperatorStatus"].waitForExistence(timeout: 15))
        return app
    }

    func testStatusWarnsWhenTheCameraIsInAFS() {
        let app = openStatus(["-cameraInAFS"])
        let row = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", advice)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
    }

    func testStatusHasNoWarningInAFC() {
        let app = openStatus()
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Camera in AF-S")).firstMatch.exists)
    }
}
