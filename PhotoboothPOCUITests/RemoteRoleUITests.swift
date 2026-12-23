import XCTest

final class RemoteRoleUITests: XCTestCase {
    /// A booth's pairing code; no booth with this ID is on the simulator's network. `v` must be the
    /// app's protocol version: another is refused ("Update the app on both devices").
    private let code = "pbremote://pair?v=\(RemoteProtocolVersion.current)&id=6D1F3A52-0C8B-4E59-9F43-2B7C1D0E9A11&name=UI%20Test%20Booth&key=" + String(repeating: "A", count: 43)

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    /// Operator Mode opened at runtime (PIN), as at a real booth, so the phone turns upright.
    func testUseAsRemoteFromOperatorModeAndBackToTheBooth() {
        let app = XCUIApplication.booth(["-screen", "operatorPin"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        for digit in ["1", "2", "3", "4"] {
            XCTAssertTrue(app.buttons["pin\(digit)"].waitForExistence(timeout: 10))
            app.buttons["pin\(digit)"].tap()
        }
        XCTAssertTrue(app.descendants(matching: .any)["screen.OperatorMode"].waitForExistence(timeout: 10))
        app.openOperatorPage("Remote")
        XCTAssertTrue(app.descendants(matching: .any)["remotePairingQR"].waitForExistence(timeout: 10))

        let useAsRemote = app.buttons["useAsRemote"]
        let form = app.collectionViews.containing(.any, identifier: "remotePairingQR").firstMatch
        for _ in 0..<10 where !useAsRemote.isHittable { form.swipeUp() }
        useAsRemote.tap()
        app.buttons["confirmUseAsRemote"].firstMatch.tap()
        XCTAssertTrue(app.buttons["pairABooth"].waitForExistence(timeout: 5))
        let window = app.windows.firstMatch
        if min(window.frame.width, window.frame.height) < 600 {
            let upright = NSPredicate { _, _ in window.frame.height > window.frame.width }
            wait(for: [expectation(for: upright, evaluatedWith: nil)], timeout: 5)
        }

        let useAsBooth = app.buttons["useAsBooth"]
        for _ in 0..<10 where !useAsBooth.isHittable { app.collectionViews.firstMatch.swipeUp() }
        useAsBooth.tap()
        app.buttons["confirmUseAsBooth"].firstMatch.tap()
        // A fresh booth; under -screen it opens on the same preview, the PIN pad.
        XCTAssertTrue(app.buttons["pin1"].waitForExistence(timeout: 10))
    }

    func testPairABoothByPastingItsCode() {
        let app = XCUIApplication.booth(["-role", "remote"])
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft
        app.launch()
        // The test sandbox starts with no paired booths (its Keychain items are wiped at launch), so
        // the booth below is listed only if pasting its code paired it.
        XCTAssertTrue(app.buttons["pairABooth"].waitForExistence(timeout: 15))

        app.buttons["pairABooth"].tap()
        let field = app.textFields["pairingCodeField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("https://example.com")
        tapPair(until: app.descendants(matching: .any)["pairingProblem"])

        field.tap()
        field.press(forDuration: 1.2)
        if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        field.typeText(code)
        let booth = app.buttons.matching(identifier: "pairedBooth").matching(NSPredicate(format: "label CONTAINS 'UI Test Booth'")).firstMatch
        tapPair(until: booth)
        booth.tap()
        let state = app.descendants(matching: .any)["remoteLinkState"].firstMatch
        XCTAssertTrue(state.waitForExistence(timeout: 5))
        let lost = ["notOnBoothWiFi", "boothNotFound"]
        for _ in 0..<20 where !lost.contains(state.value as? String ?? "") { usleep(500_000) }
        XCTAssertTrue(lost.contains(state.value as? String ?? ""), "link state: \(String(describing: state.value))")

        // Tidy up; forgetting is covered by the unit tests.
        app.navigationBars.buttons.firstMatch.tap()
        app.cells.containing(.button, identifier: "pairedBooth").firstMatch.swipeLeft()
        if app.buttons["Forget"].firstMatch.waitForExistence(timeout: 3) { app.buttons["Forget"].firstMatch.tap() }
    }

    /// Taps Pair until `outcome` shows. On iPad the first tap after typing in the sheet can only end the
    /// edit (the field keeps focus after Hide keyboard), so a second tap is allowed if the first did nothing.
    private func tapPair(until outcome: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let app = XCUIApplication()
        let pair = app.buttons["pairWithCode"]
        app.hideKeyboard()
        pair.tap()
        if !outcome.waitForExistence(timeout: 3), pair.exists, pair.isHittable { pair.tap() }
        XCTAssertTrue(outcome.waitForExistence(timeout: 5), "Pair did nothing", file: file, line: line)
    }
}
