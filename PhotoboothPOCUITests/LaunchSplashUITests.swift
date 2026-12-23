import XCTest

final class LaunchSplashUITests: XCTestCase {
    func testMissingMainCameraReachesAttractOnFallback() {
        let app = XCUIApplication.booth(["-fakeDevices", "-dropMainCamera", "-cameraMode", "auto", "-skipOnboarding", "-role", "booth"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()

        // The splash covers the check, says nothing about devices, and lifts within about 3 s.
        let splash = app.descendants(matching: .any)["launchSplash"]
        XCTAssertTrue(splash.exists)
        XCTAssertFalse(splash.label.localizedCaseInsensitiveContains("camera"))
        XCTAssertTrue(app.descendants(matching: .any)["screen.Attract"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["startButton"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["launchSplash"].exists)

        // The Status Light can also be red for low storage on a simulator, so inspect the
        // Operator's explicit camera readout instead.
        let frame = app.frame
        let hold = app.coordinate(withNormalizedOffset: CGVector(dx: (frame.width - 33) / frame.width, dy: 33 / frame.height))
        hold.press(forDuration: 2.5)
        XCTAssertTrue(app.descendants(matching: .any)["screen.OperatorPin"].waitForExistence(timeout: 5))
        for digit in ["1", "2", "3", "4"] { app.buttons["pin\(digit)"].tap() }
        let status = app.descendants(matching: .any)["screen.OperatorStatus"]
        if !status.waitForExistence(timeout: 3) { app.operatorRow("Status").tap() }
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["cameraInUse"].label, "Using the front camera now")
    }
}
