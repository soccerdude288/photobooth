import XCTest

/// Design with AI in the Layout builder, on `FakeAssistantProvider.designDemo()` (`-fakeAssistant`):
/// an in-memory placeholder key and a fixed connection, so nothing reaches the Keychain or network.
final class DesignWithAIUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication.booth()
        // As the other Event page tests: the app turns Operator Mode upright on a phone itself.
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func launch(_ mode: String) {
        app.setBoothArguments(["-screen", "eventLayouts", "-fakeAssistant", mode])
        app.launch()
        XCTAssertTrue(app.navigationBars["Layouts & Overlay"].waitForExistence(timeout: 20))
        // On a phone the Operator sidebar opens over the list.
        let hideSidebar = app.buttons["Hide Sidebar"]
        if hideSidebar.waitForExistence(timeout: 3) { hideSidebar.tap() }
    }

    /// Scrolls the page, down and then back up, until `element` is on screen.
    private func scrollTo(_ element: XCUIElement) {
        for swipe in 0..<24 {
            if element.waitForExistence(timeout: 1), element.isHittable { break }
            if swipe < 12 { app.swipeUp() } else { app.swipeDown() }
        }
        XCTAssertTrue(element.exists && element.isHittable, "the element never scrolled into view")
    }

    private func openBuilder() {
        let newLayout = app.buttons["newLayout"]
        scrollTo(newLayout)
        newLayout.tap()
        XCTAssertTrue(element("screen.LayoutBuilder").waitForExistence(timeout: 10))
    }

    private func say(_ text: String) {
        let input = element("designAI.input")
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText(text)
        let send = app.buttons["designAI.send"]
        XCTAssertTrue(send.isEnabled)
        send.tap()
    }

    private func waitForValue(_ element: XCUIElement, _ value: String, timeout: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(timeout)
        while (element.value as? String) != value, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertEqual(element.value as? String, value)
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testAskPreviewRefineSaveAndFindItInTheLayoutPicker() {
        launch("ready")
        openBuilder()
        XCTAssertFalse(element("designWithAI.reason").exists)
        let design = app.buttons["designWithAI"]
        XCTAssertTrue(design.isEnabled)
        design.tap()
        XCTAssertTrue(element("screen.DesignWithAI").waitForExistence(timeout: 5))
        XCTAssertFalse(element("designAI.unavailable").exists)
        waitForValue(element("designAI.turns"), "0")

        // The assistant asks about the Event; its reply streams into the chat.
        say("A garden party")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "How many photos")).firstMatch
            .waitForExistence(timeout: 10))
        waitForValue(element("designAI.turns"), "1")
        XCTAssertFalse(element("designAI.preview").exists)

        // A Layout appears as the preview.
        say("Three photos, landscape")
        let preview = element("designAI.preview")
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        waitForValue(preview, "Garden party")
        waitForValue(element("designAI.turns"), "2")
        screenshot("Design with AI, first Layout")

        // Refining replaces it.
        say("Make the photos bigger")
        waitForValue(preview, "Garden party, bigger photos")
        waitForValue(element("designAI.turns"), "3")

        // Nothing is saved until Save to Mine.
        let save = app.buttons["designAI.save"]
        for _ in 0..<4 where !save.isHittable { element("designAI.previewPanel").swipeUp() }
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.buttons["Saved to Mine"].waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        screenshot("Design with AI, saved")

        // Back on Layouts & Overlay, it's in the collage picker's Mine tab.
        app.buttons["designAI.close"].tap()
        XCTAssertTrue(element("screen.LayoutBuilder").waitForExistence(timeout: 5))
        app.buttons["builderCancel"].tap()
        XCTAssertTrue(element("screen.LayoutBuilder").waitForNonExistence(timeout: 5))
        scrollTo(app.buttons["layoutRole.collage"].firstMatch)
        app.buttons["layoutRole.collage"].firstMatch.tap()
        let mine = element("layoutTab.collage.mine")
        scrollTo(mine)
        mine.tap()
        let saved = app.staticTexts["Garden party, bigger photos"].firstMatch
        scrollTo(saved)
        XCTAssertTrue(saved.exists)
    }

    func testOpenInBuilderHandsTheLayoutToTheEditor() {
        launch("ready")
        openBuilder()
        app.buttons["designWithAI"].tap()
        say("A garden party")
        say("Three photos, landscape")
        XCTAssertTrue(element("designAI.preview").waitForExistence(timeout: 10))
        let open = app.buttons["designAI.openInBuilder"]
        for _ in 0..<4 where !open.isHittable { element("designAI.previewPanel").swipeUp() }
        open.tap()
        XCTAssertTrue(element("screen.DesignWithAI").waitForNonExistence(timeout: 5))
        let name = app.textFields["layoutName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Garden party")
        XCTAssertTrue(app.buttons["builderUndo"].isEnabled, "taking the Layout is one undoable edit")
    }

    func testWithoutAKeyDesignWithAIIsOffWithTheReason() {
        launch("noKey")
        openBuilder()
        XCTAssertFalse(app.buttons["designWithAI"].isEnabled)
        let reason = element("designWithAI.reason")
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        XCTAssertTrue(reason.label.contains("API key"), reason.label)
        screenshot("Design with AI, no key")
    }

    func testOfflineDesignWithAIIsOffWithTheReason() {
        launch("offline")
        openBuilder()
        XCTAssertFalse(app.buttons["designWithAI"].isEnabled)
        let reason = element("designWithAI.reason")
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        XCTAssertTrue(reason.label.contains("No internet"), reason.label)
    }
}
