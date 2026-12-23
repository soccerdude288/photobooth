import XCTest

/// A generated Overlay for the Event, on `FakeAssistantProvider.designDemo()`
/// (`-fakeAssistant ready`): its fifth and sixth replies call `create_overlay`, answered with stub
/// transparent art drawn on the device, so nothing reaches the network. A real Photo Test on fake
/// devices then shows the Overlay on Review.
final class GenerateOverlayUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication.booth()
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func testGeneratePreviewApproveAndSeeItOnATestSession() {
        app.setBoothArguments(["-fakeDevices", "-skipOnboarding", "-freshStore", "-fakeAssistant", "ready"])
        app.launch()
        XCTAssertTrue(app.buttons["startButton"].waitForExistence(timeout: 30))
        enterOperatorMode()
        openSection("Layouts & Overlay")

        let newLayout = app.buttons["newLayout"]
        scrollTo(newLayout)
        newLayout.tap()
        XCTAssertTrue(element("screen.LayoutBuilder").waitForExistence(timeout: 10))
        app.buttons["designWithAI"].tap()
        XCTAssertTrue(element("screen.DesignWithAI").waitForExistence(timeout: 5))

        // The scripted Layout and background first; the background is discarded.
        say("A garden party")
        say("Three photos, landscape")
        say("Make the photos bigger")
        say("Add a soft garden background")
        let discardArt = app.buttons["designAI.art.discard"]
        XCTAssertTrue(discardArt.waitForExistence(timeout: 10))
        discardArt.tap()

        // The Overlay: for the Event's Collage Layout, with the background's resolution note.
        say("Now an Overlay for the Event")
        let preview = element("designAI.overlay.preview")
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        XCTAssertEqual(preview.value as? String, "Hero and two")
        XCTAssertTrue(element("designAI.overlay.target").label.contains("Hero and two, the Event's Collage Layout"))
        let upscaled = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "upscaled from 1536×1024")).firstMatch
        XCTAssertTrue(upscaled.waitForExistence(timeout: 5))
        XCTAssertEqual(element("designAI.overlay.count").label, "Image 2 of 4")
        XCTAssertFalse(app.buttons["designAI.save"].exists, "Save waits until the Overlay is used or discarded")
        screenshot("1 Overlay preview over sample Shots")

        let use = app.buttons["designAI.overlay.use"]
        XCTAssertTrue(use.isHittable)
        use.tap()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Overlay set for the Event")).firstMatch
            .waitForExistence(timeout: 5))

        // A second one replaces it only after a confirm that names the current Overlay.
        say("A gold one with our names")
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        app.buttons["designAI.overlay.use"].tap()
        let replace = app.buttons["Replace overlay.png"].firstMatch
        XCTAssertTrue(replace.waitForExistence(timeout: 5), "replacing asks first, naming the current Overlay")
        screenshot("2 Replace the Overlay confirm")
        replace.tap()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 5))

        // Back on Layouts & Overlay, the Event has the Overlay.
        app.buttons["designAI.close"].tap()
        XCTAssertTrue(element("screen.LayoutBuilder").waitForExistence(timeout: 5))
        app.buttons["builderCancel"].tap()
        let discard = app.buttons["Discard changes"]
        if discard.waitForExistence(timeout: 3) { discard.tap() }
        let overlayRow = app.buttons["replaceOverlay"]
        scrollTo(overlayRow)
        XCTAssertEqual(overlayRow.label, "Replace…", "the Event has an Overlay")
        XCTAssertTrue(app.staticTexts["overlay.png"].exists)
        screenshot("3 Layouts & Overlay with the generated Overlay")

        // A Photo Test: Review's Composite carries the gold border.
        openSection("Test Session")
        let run = app.buttons["runPhotoTest"]
        XCTAssertTrue(run.waitForExistence(timeout: 10))
        run.tap()
        XCTAssertTrue(element("screen.Review").waitForExistence(timeout: 90))
        let composite = app.images["reviewComposite"]
        XCTAssertTrue(composite.waitForExistence(timeout: 10))
        screenshot("4 Test Session Review with the Overlay")
        XCTAssertTrue(hasGoldBorder(composite), "the Test Session's Composite doesn't show the generated Overlay")
    }

    // MARK: - Helpers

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

    /// Holds the Status Light and types the default PIN.
    private func enterOperatorMode() {
        let light = app.descendants(matching: .any)["statusLight"].firstMatch
        if light.waitForExistence(timeout: 5) {
            light.press(forDuration: 2.5)
        } else {
            let frame = app.frame
            app.coordinate(withNormalizedOffset: CGVector(dx: (frame.width - 33) / frame.width, dy: 33 / frame.height))
                .press(forDuration: 2.5)
        }
        for digit in ["1", "2", "3", "4"] {
            XCTAssertTrue(app.buttons["pin\(digit)"].waitForExistence(timeout: 10))
            app.buttons["pin\(digit)"].tap()
        }
        XCTAssertTrue(app.descendants(matching: .any)["screen.OperatorMode"].waitForExistence(timeout: 10))
    }

    /// Opens an Operator Mode section from the sidebar (iPad) or the section list (iPhone).
    private func openSection(_ title: String) {
        let row = app.operatorRow(title)
        let back = app.navigationBars.buttons["BackButton"].firstMatch
        for _ in 0..<3 where !(row.exists && row.isHittable) && back.exists {
            back.tap()
            _ = row.waitForExistence(timeout: 2)
        }
        row.tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10), "\(title) did not open")
    }

    /// Whether the Composite shows the demo's gold border: Review tilts and frames the Composite, so
    /// this counts gold pixels (about 204, 163, 64) over the whole view rather than sampling a point.
    /// Without the Overlay, Hero and two on the sample Shots has almost none.
    private func hasGoldBorder(_ composite: XCUIElement) -> Bool {
        guard let image = composite.screenshot().image.cgImage else { return false }
        let (w, h) = (image.width, image.height)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return false }
        var gold = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let (r, g, b) = (Int(pixels[index]), Int(pixels[index + 1]), Int(pixels[index + 2]))
            if r > 160, g > 120, g < r - 15, b < 120 { gold += 1 }
        }
        let share = Double(gold) / Double(w * h)
        let attachment = XCTAttachment(string: "gold share \(share)")
        attachment.lifetime = .keepAlways
        add(attachment)
        return share > 0.015
    }
}
