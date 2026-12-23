import XCTest

/// Generated artwork in Design with AI, on `FakeAssistantProvider.designDemo()`
/// (`-fakeAssistant ready`): its fourth reply asks for a background and gets a stub 1536×1024 PNG,
/// so nothing reaches the network.
final class GenerateArtworkUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication.booth()
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func scrollTo(_ element: XCUIElement) {
        for swipe in 0..<24 {
            if element.waitForExistence(timeout: 1), element.isHittable { break }
            if swipe < 12 { app.swipeUp() } else { app.swipeDown() }
        }
        XCTAssertTrue(element.exists && element.isHittable, "the element never scrolled into view")
    }

    private func say(_ text: String) {
        let input = element("designAI.input")
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText(text)
        let send = app.buttons["designAI.send"]
        XCTAssertTrue(send.isEnabled)
        send.tap()
        // Wait for the reply before the next message.
        XCTAssertTrue(element("designAI.generating").waitForNonExistence(timeout: 15))
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testAskForABackgroundSeeTheUpscaledNoteUseItAndSaveToMine() {
        app.setBoothArguments(["-screen", "eventLayouts", "-fakeAssistant", "ready"])
        app.launch()
        XCTAssertTrue(app.navigationBars["Layouts & Overlay"].waitForExistence(timeout: 20))
        let hideSidebar = app.buttons["Hide Sidebar"]
        if hideSidebar.waitForExistence(timeout: 3) { hideSidebar.tap() }

        let newLayout = app.buttons["newLayout"]
        scrollTo(newLayout)
        newLayout.tap()
        XCTAssertTrue(element("screen.LayoutBuilder").waitForExistence(timeout: 10))
        app.buttons["designWithAI"].tap()
        XCTAssertTrue(element("screen.DesignWithAI").waitForExistence(timeout: 5))

        say("A garden party")
        say("Three photos, landscape")
        say("Make the photos bigger")
        XCTAssertTrue(element("designAI.preview").waitForExistence(timeout: 10))

        // The assistant makes a background; it waits for the Operator with its print note.
        say("Add a soft garden background")
        let art = element("designAI.art.image")
        XCTAssertTrue(art.waitForExistence(timeout: 10))
        let upscaled = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "upscaled from 1536×1024")).firstMatch
        XCTAssertTrue(upscaled.waitForExistence(timeout: 5))
        XCTAssertEqual(element("designAI.art.count").label, "Image 1 of 4")
        XCTAssertFalse(app.buttons["designAI.save"].exists, "Save waits until the image is kept or discarded")
        screenshot("Generated background, waiting for Use this")

        let use = app.buttons["designAI.art.use"]
        XCTAssertTrue(use.isHittable)
        XCTAssertTrue(app.buttons["designAI.art.regenerate"].isEnabled)
        use.tap()
        XCTAssertTrue(art.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Background kept")).firstMatch
            .waitForExistence(timeout: 5))

        let save = app.buttons["designAI.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        let preview = element("designAI.previewPanel")
        for _ in 0..<4 where !save.isHittable { preview.swipeUp() }
        save.tap()
        XCTAssertTrue(app.buttons["Saved to Mine"].waitForExistence(timeout: 5))
        let count = element("designAI.imageCount")
        for _ in 0..<4 where !count.exists { preview.swipeUp() }
        XCTAssertTrue(count.label.contains("1 of 4 images used"), count.label)
        for _ in 0..<4 { preview.swipeDown() }
        screenshot("Background kept and saved to Mine")
    }
}
