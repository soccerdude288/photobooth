import XCTest

/// Name & Look → Logo lab: import a logo, use the suggestions, give one place its own version,
/// put it back on the default, then go back to the original. Landscape and portrait, iPhone and iPad.
final class LogoLabUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    func testLogoLabLandscape() { run(orientation: .landscapeLeft, booth: "landscape") }

    func testLogoLabPortrait() { run(orientation: .portrait, booth: "portrait") }

    /// The `-screen logoLab` preview opens on the lab with its sample logo, scored.
    func testLogoLabPreviewScreen() {
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.booth(["-screen", "logoLab"])
        app.launch()
        XCTAssertTrue(app.navigationBars["Logo lab"].waitForExistence(timeout: 30))
        XCTAssertTrue(element("logoLab.original").waitForExistence(timeout: 10))
        XCTAssertTrue(element("logoLab.summary").waitForExistence(timeout: 90), "The suggestions never arrived")
        attachScreenshot(named: "logo-lab-preview")
        XCTAssertEqual(element("logoLab.status.paper").label, "Default")
        // Every place has its row (none hidden), and the backdrops come last.
        for place in ["corner", "paper", "start", "thankYou"] {
            let candidate = element("logoLab.candidate.\(place).0")
            scrollTo(candidate)
            attachScreenshot(named: "logo-lab-preview-\(place)")
        }
        scrollTo(element("logoLab.addFromPhotos"))
        XCTAssertTrue(element("logoLab.backdrop").exists)
        attachScreenshot(named: "logo-lab-preview-backdrops")
    }

    /// Ask the assistant, with the fake assistant: the sheet lists what goes, Send brings
    /// the assistant's pick back as one more candidate, and nothing is applied until the Operator picks it.
    func testAskTheAssistant() {
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.booth(["-screen", "logoLab", "-fakeAssistant", "ready"])
        app.launch()
        XCTAssertTrue(element("logoLab.summary").waitForExistence(timeout: 90), "The suggestions never arrived")
        let ask = app.buttons["logoLab.ask"]
        XCTAssertTrue(ask.waitForExistence(timeout: 10))
        let enabled = expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: ask)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 10), .completed, "Ask the assistant stayed off")
        let defaultMenu = app.buttons["logoLab.defaultMenu"]
        let defaultBefore = defaultMenu.label
        ask.tap()

        // The sheet says what will be sent before anything goes.
        let send = app.buttons["logoLab.askSend"]
        XCTAssertTrue(send.waitForExistence(timeout: 30))
        XCTAssertTrue(element("logoLab.askSummary").label.hasPrefix("Sends the logo, "), element("logoLab.askSummary").label)
        XCTAssertTrue(element("logoLab.askItem").exists)
        XCTAssertTrue(element("logoLab.askGuestsNote").label.contains("Your guests' photos are never sent."))
        attachScreenshot(named: "logo-lab-ask-sheet")
        send.tap()

        // The pick comes back as a candidate, labelled, with its reason; the Event is unchanged.
        XCTAssertTrue(element("logoLab.assistantPick").waitForExistence(timeout: 30), "No pick came back")
        XCTAssertEqual(defaultMenu.label, defaultBefore)
        attachScreenshot(named: "logo-lab-assistant-pick-summary")
        let reason = element("logoLab.assistantReason.corner")
        scrollTo(reason)
        XCTAssertTrue(reason.label.contains("White with an outline"), reason.label)
        let pick = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'logoLab.candidate.corner.' AND label CONTAINS %@",
                                                    "Assistant's pick")).firstMatch
        XCTAssertTrue(pick.waitForExistence(timeout: 10))
        // The pick comes first in the row, so it's on screen without scrolling the row.
        scrollTo(pick)
        attachScreenshot(named: "logo-lab-assistant-pick")
        pick.tap()
        XCTAssertTrue(waitFor(element("logoLab.status.corner"), label: "Own version"))
    }

    /// Offline, the button stays and says why it's off; with no key it isn't there.
    func testAskTheAssistantOfflineAndWithoutAKey() {
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.booth(["-screen", "logoLab", "-fakeAssistant", "offline"])
        app.launch()
        let ask = app.buttons["logoLab.ask"]
        XCTAssertTrue(ask.waitForExistence(timeout: 30))
        XCTAssertFalse(ask.isEnabled)
        XCTAssertTrue(element("logoLab.askUnavailable").waitForExistence(timeout: 90))
        XCTAssertTrue(waitFor(element("logoLab.askUnavailable"), label: "No internet connection", timeout: 90))
        app.terminate()

        app = XCUIApplication.booth(["-screen", "logoLab", "-fakeAssistant", "noKey"])
        app.launch()
        XCTAssertTrue(element("logoLab.summary").waitForExistence(timeout: 90))
        XCTAssertFalse(app.buttons["logoLab.ask"].exists)
    }

    private func run(orientation: UIDeviceOrientation, booth: String) {
        XCUIDevice.shared.orientation = orientation
        app = XCUIApplication.booth(["-screen", "eventLook", "-orientation", booth])
        app.launch()
        XCTAssertTrue(app.navigationBars["Name & Look"].waitForExistence(timeout: 30))
        let hideSidebar = app.buttons["Hide Sidebar"]
        if hideSidebar.waitForExistence(timeout: 2) { hideSidebar.tap() }

        // Import a logo: one of the starting points goes through the normal import.
        let monogram = app.buttons["Use Monogram logo"]
        scrollTo(monogram)
        monogram.tap()
        let link = element("logoLabLink")
        scrollTo(link)
        link.tap()
        XCTAssertTrue(app.navigationBars["Logo lab"].waitForExistence(timeout: 10))

        // The suggestions are worked out in the background; the screen stays usable meanwhile.
        XCTAssertTrue(element("logoLab.summary").waitForExistence(timeout: 120), "The suggestions never arrived")
        attachScreenshot(named: "logo-lab-\(booth)-suggested")
        let useSuggestions = app.buttons["logoLab.useSuggestions"]
        if useSuggestions.isEnabled { useSuggestions.tap() }
        XCTAssertTrue(waitFor(useSuggestions, label: "Suggestions in use"))

        // Give the start screen its own version: a version that is neither the one it shows nor the default.
        let status = element("logoLab.status.start")
        scrollTo(element("logoLab.candidate.start.0"))
        var picked = false
        for index in 0..<10 {
            let candidate = app.buttons["logoLab.candidate.start.\(index)"]
            guard candidate.exists else { break }
            if candidate.isSelected || candidate.label.contains(", default") { continue }
            if !candidate.isHittable { candidate.swipeLeft() }
            guard candidate.isHittable else { continue }
            candidate.tap()
            picked = true
            break
        }
        XCTAssertTrue(picked, "No other version to pick for the start screen")
        let ownVersion = waitFor(status, label: "Own version")
        if !ownVersion { attachScreenshot(named: "logo-lab-\(booth)-no-own-version") }
        XCTAssertTrue(ownVersion, "The start screen shows \(status.label)")
        XCTAssertEqual(useSuggestions.label, "Use suggestions")
        attachScreenshot(named: "logo-lab-\(booth)-own-version")

        // Back to the default.
        let useDefault = app.buttons["logoLab.useDefault.start"]
        scrollTo(useDefault)
        useDefault.tap()
        XCTAssertTrue(waitFor(status, label: "Default"))

        // Back to the original, everywhere.
        let backToOriginal = app.buttons["logoLab.backToOriginal"]
        scrollTo(backToOriginal)
        if backToOriginal.isEnabled { backToOriginal.tap() }
        let disabled = expectation(for: NSPredicate(format: "enabled == false"), evaluatedWith: backToOriginal)
        XCTAssertEqual(XCTWaiter().wait(for: [disabled], timeout: 5), .completed, "Back to original stayed on")
        let defaultMenu = app.buttons["logoLab.defaultMenu"]
        XCTAssertTrue(defaultMenu.label.contains("Default: Original"), defaultMenu.label)
        attachScreenshot(named: "logo-lab-\(booth)-original")
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func waitFor(_ element: XCUIElement, label: String, timeout: TimeInterval = 10) -> Bool {
        let match = expectation(for: NSPredicate(format: "label == %@", label), evaluatedWith: element)
        return XCTWaiter().wait(for: [match], timeout: timeout) == .completed
    }

    /// Scrolls the page, down and then back up, until `element` is on screen.
    private func scrollTo(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        for swipe in 0..<30 {
            // Well inside the window: not under the navigation bar or the home indicator.
            let window = app.windows.firstMatch.frame.insetBy(dx: 0, dy: 70)
            if element.waitForExistence(timeout: 1), element.isHittable,
               window.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) { return }
            if swipe < 15 { app.swipeUp(velocity: .slow) } else { app.swipeDown(velocity: .slow) }
        }
        XCTAssertTrue(element.exists && element.isHittable, "\(element) never scrolled into view", file: file, line: line)
    }

    private func attachScreenshot(named name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
