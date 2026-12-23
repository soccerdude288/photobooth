import XCTest

/// Diagnostics → Shutter sound spike on fake devices: the fake camera makes no sound and the
/// fake room is quiet, so all 10 Shots report "no click heard" and the report is offered.
final class ShutterSpikeUITests: XCTestCase {
    func testRunsTenShotsAndShowsTheReport() {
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

        let link = app.buttons["shutterSpikeLink"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), "Diagnostics has no Shutter sound spike link")
        link.tap()
        let run = app.buttons["shutterSpikeRun"]
        XCTAssertTrue(run.waitForExistence(timeout: 10))
        XCTAssertTrue(run.isEnabled, "the fake camera is connected")
        run.tap()

        // 10 × (1 s + 1.2 s focus + 1.5 s fake Shot + 2.3 s + 0.5 s) ≈ 65 s.
        let share = app.descendants(matching: .any)["shutterSpikeShare"]
        XCTAssertTrue(share.waitForExistence(timeout: 150), "the run never finished")
        let summary = app.staticTexts["shutterSpikeSummary"]
        XCTAssertTrue(summary.exists)
        XCTAssertTrue(summary.label.hasPrefix("click heard 0/10"), summary.label)
        let list = app.descendants(matching: .any)["screen.ShutterSpike"]
        for n in 1...10 {
            let shot = app.descendants(matching: .any)["shutterSpikeShot\(n)"].firstMatch
            for _ in 0..<5 where !shot.exists { list.swipeUp() }
            XCTAssertTrue(shot.exists, "Shot \(n) is missing")
            let text = shot.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ") + " " + shot.label
            XCTAssertTrue(text.contains("no click heard"), "Shot \(n): \(text)")
        }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "shutter-spike-report"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
