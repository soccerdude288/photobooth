import XCTest

/// The sandbox guard: a sandboxed run that saves a Session, opens Operator Mode and switches to the
/// Remote and back leaves everything the booth keeps outside `TestSandbox/` as it was. The app
/// reports that footprint at launch (`-sandboxFootprint`: its Application Support, Documents, the
/// tmp folders its stores own, its UserDefaults domain and its Keychain items), so the next launch
/// must report the same one. It runs on the booth's real store path (no `-screen`, no `-freshStore`).
final class TestSandboxUITests: XCTestCase {
    private let app = XCUIApplication.booth(["-fakeDevices", "-skipOnboarding", "-sandboxFootprint"])

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func testASandboxedRunLeavesTheBoothsDataAsItWas() {
        app.launch()
        let before = footprint()

        // A Photo Session to the end: a Composite, its Print, Photos and the Event log.
        let start = app.buttons["startButton"]
        XCTAssertTrue(start.waitForExistence(timeout: 30))
        start.tap()
        XCTAssertTrue(app.otherElements["screen.Review"].waitForExistence(timeout: 60), "The Session never reached Review")
        XCTAssertTrue(app.otherElements["screen.Attract"].waitForExistence(timeout: 120), "The Session never ended")

        // Operator Mode → Remote → Use as remote (saves the role, makes a device name) → Use as booth.
        openOperatorMode()
        let remote = revealSection("Remote")
        remote.tap()
        XCTAssertTrue(app.descendants(matching: .any)["remotePairingQR"].waitForExistence(timeout: 10))
        let useAsRemote = app.buttons["useAsRemote"]
        let form = app.collectionViews.containing(.any, identifier: "remotePairingQR").firstMatch
        for _ in 0..<10 where !useAsRemote.isHittable { form.swipeUp() }
        useAsRemote.tap()
        app.buttons["confirmUseAsRemote"].firstMatch.tap()
        XCTAssertTrue(app.buttons["pairABooth"].waitForExistence(timeout: 10))
        let useAsBooth = app.buttons["useAsBooth"]
        for _ in 0..<10 where !useAsBooth.isHittable { app.collectionViews.firstMatch.swipeUp() }
        useAsBooth.tap()
        app.buttons["confirmUseAsBooth"].firstMatch.tap()
        XCTAssertTrue(app.otherElements["screen.Attract"].waitForExistence(timeout: 30))

        app.terminate()
        app.launch()
        let after = footprint()
        XCTAssertEqual(after, before, "A sandboxed run changed the booth's data outside TestSandbox/ (areas whose digest changed)")
    }

    // MARK: - Helpers

    /// The footprint this launch saw when it started ("defaults=1a2b3c4d documents=… keychain=… support=… tmp=…").
    private func footprint() -> String {
        let tag = app.descendants(matching: .any)["testSandboxFootprint"].firstMatch
        XCTAssertTrue(tag.waitForExistence(timeout: 30), "No footprint: launched without -testSandbox -sandboxFootprint?")
        return tag.label
    }

    private func openOperatorMode() {
        XCTAssertTrue(app.descendants(matching: .any)["statusLight"].waitForExistence(timeout: 15))
        let frame = app.frame
        app.coordinate(withNormalizedOffset: CGVector(dx: (frame.width - 33) / frame.width, dy: 33 / frame.height))
            .press(forDuration: 2.5)
        for digit in ["1", "2", "3", "4"] {
            XCTAssertTrue(app.buttons["pin\(digit)"].waitForExistence(timeout: 5))
            app.buttons["pin\(digit)"].tap()
        }
        XCTAssertTrue(app.descendants(matching: .any)["screen.OperatorMode"].waitForExistence(timeout: 10))
    }

    /// The section's row, on screen: a collapsed split view (iPhone) first pops back to its list.
    private func revealSection(_ title: String) -> XCUIElement {
        let row = app.operatorRow(title)
        let back = app.navigationBars.buttons["BackButton"].firstMatch
        func showing() -> Bool {
            guard row.exists, row.isHittable else { return false }
            let bar = app.navigationBars.firstMatch
            return !bar.exists || row.frame.minY >= bar.frame.maxY - 1
        }
        _ = row.waitForExistence(timeout: 5)
        for _ in 0..<3 where !showing() && back.exists {
            back.tap()
            _ = row.waitForExistence(timeout: 2)
        }
        let list = app.collectionViews.firstMatch
        if !showing() { list.swipeDown() }
        if !showing() { list.swipeUp() }
        return row
    }
}
