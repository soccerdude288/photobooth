import XCTest

/// Diagnostics → Send logs reaches `scripts/log-server.py`. Start the server on this Mac first;
/// without one on the network the test is skipped.
final class LogDumpUITests: XCTestCase {
    func testSendLogsToTheLogServer() throws {
        let app = XCUIApplication.booth(["-screen", "operatorPin"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        for digit in ["1", "2", "3", "4"] {
            XCTAssertTrue(app.buttons["pin\(digit)"].waitForExistence(timeout: 10))
            app.buttons["pin\(digit)"].tap()
        }
        XCTAssertTrue(app.descendants(matching: .any)["screen.OperatorMode"].waitForExistence(timeout: 10))
        app.openOperatorPage("Device & tools")
        app.descendants(matching: .any)["diagnosticsLink"].firstMatch.tap()
        let send = app.buttons["sendLogs"]
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        send.tap()
        let server = app.buttons["logServer"].firstMatch
        try XCTSkipUnless(server.waitForExistence(timeout: 15), "No log server on the network (run scripts/log-server.py)")
        server.tap()
        XCTAssertTrue(app.descendants(matching: .any)["logDumpSent"].waitForExistence(timeout: 30), "Logs were not sent")
    }
}
