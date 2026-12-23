import XCTest

/// Nonstop on fake devices: offered on Start screen, started from the
/// Attract Screen, on to photo 2 with no touch, then Done.
final class NonstopUITests: XCTestCase {
    private let app = XCUIApplication.booth()
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUp() {
        continueAfterFailure = false
        app.setBoothArguments(["-fakeDevices", "-skipOnboarding"])
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func testAddNonstopThenHandsFreeToPhotoTwoAndDone() {
        app.launch()
        offerNonstop()

        let start = app.buttons["start-nonstop"]
        XCTAssertTrue(start.waitForExistence(timeout: 15), "Nonstop isn't on the Attract Screen")
        attachScreenshot(named: "attract-with-nonstop")
        start.tap()
        XCTAssertTrue(element("screen.Countdown").waitForExistence(timeout: 10), "Nonstop didn't start a countdown")

        // Photo 1: the quick review, then (no touch) the next countdown by itself.
        let quickReview = element("screen.QuickReview")
        XCTAssertTrue(quickReview.waitForExistence(timeout: 40), "No quick review after the first Shot")
        XCTAssertTrue(shows("PHOTO 1 "), "The quick review doesn't say photo 1")
        attachScreenshot(named: "quick-review-1")
        XCTAssertTrue(waitFor(timeout: 15) { self.currentScreen()?.hasPrefix("countdown") == true || self.element("screen.Countdown").exists },
                      "The next countdown didn't start by itself")
        XCTAssertFalse(element("screen.Attract").exists, "The chain passed the Attract Screen")

        // Photo 2 arrives with no touch; Done ends the chain with Thank you, then the Attract Screen. The quick
        // review is up for about 3 s, so if a tap misses it, Done on the next photo's does the same.
        XCTAssertTrue(waitFor(timeout: 40) { self.app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "PHOTO 2 ")).firstMatch.exists }, "No photo 2 without a touch")
        let done = app.buttons["continueButton"]
        var ended = false
        for _ in 0..<3 where !ended {
            if done.waitForExistence(timeout: 40), done.isHittable { done.tap() }
            ended = element("screen.ThankYou").waitForExistence(timeout: 5)
        }
        XCTAssertTrue(ended, "Done didn't show Thank you")
        XCTAssertTrue(element("screen.Attract").waitForExistence(timeout: 15), "The chain didn't end on the Attract Screen")
    }

    // MARK: - Helpers

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    /// Something on screen reads `text` (the quick review combines its eyebrow and title).
    private func shows(_ text: String) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.waitForExistence(timeout: 3)
    }

    /// Operator Mode → Start screen → Also offer Nonstop (on, whatever earlier runs left) → back to the booth.
    private func offerNonstop() {
        let light = element("statusLight")
        XCTAssertTrue(light.waitForExistence(timeout: 15), "No Status Light")
        light.press(forDuration: 2.5)
        XCTAssertTrue(element("screen.OperatorPin").waitForExistence(timeout: 5), "The PIN pad didn't open")
        for digit in ["1", "2", "3", "4"] { app.buttons["pin\(digit)"].tap() }
        XCTAssertTrue(element("screen.OperatorMode").waitForExistence(timeout: 10), "Operator Mode didn't open")
        revealSection("Start screen").tap()
        XCTAssertTrue(app.navigationBars["Start screen"].waitForExistence(timeout: 10), "Start screen didn't open")

        let toggle = app.switches["also-nonstop"]
        XCTAssertTrue(revealInPane(toggle), "No Nonstop under Also offer")
        XCTAssertTrue(toggle.label.contains("Never printed"), "Nonstop's note is missing: \(toggle.label)")
        if toggle.value as? String != "1" {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            if !waitFor(timeout: 2, { toggle.value as? String == "1" }) { toggle.switches.firstMatch.tap() }
        }
        XCTAssertEqual(toggle.value as? String, "1", "Nonstop didn't turn on")
        attachScreenshot(named: "event-setup-nonstop")

        let buttons = app.buttons.matching(identifier: "backToBooth")
        var back = buttons.allElementsBoundByIndex.first { $0.isHittable }
        if back == nil {
            _ = revealSection("Status")
            back = buttons.allElementsBoundByIndex.first { $0.isHittable }
        }
        guard let back else { return XCTFail("No Back to booth on screen") }
        back.tap()
        XCTAssertTrue(element("screen.Attract").waitForExistence(timeout: 10), "Back to booth didn't return to Attract")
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

    /// Scrolls the detail pane until `element` is on screen: down first, then back up.
    private func revealInPane(_ element: XCUIElement) -> Bool {
        func showing() -> Bool {
            guard element.exists, element.isHittable else { return false }
            let bar = app.navigationBars.firstMatch
            return !bar.exists || element.frame.minY >= bar.frame.maxY - 1
        }
        if element.waitForExistence(timeout: 1), showing() { return true }
        let x = isPad ? 0.7 : 0.5
        let low = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.8))
        let high = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.35))
        for down in [true, false] {
            for _ in 0..<25 {
                if showing() { return true }
                if down { low.press(forDuration: 0.05, thenDragTo: high) } else { high.press(forDuration: 0.05, thenDragTo: low) }
            }
        }
        return showing()
    }

    private func currentScreen() -> String? {
        let marker = element("guestScreen")
        return marker.exists ? marker.value as? String : nil
    }

    private func waitFor(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return condition()
    }

    private func attachScreenshot(named name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
