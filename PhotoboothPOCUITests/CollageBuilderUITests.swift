import XCTest

/// Gallery → Make a collage on fake Original Shots from two Sessions (`-screen gallery` seeds them):
/// a collage mixed from both is saved to the Gallery, Save and print queues a Print, and an Event
/// without Original Shots explains why.
final class CollageBuilderUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication.booth()
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ screen: String, _ extra: [String] = []) {
        app.setBoothArguments(["-screen", screen] + extra)
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    func testACollageFromShotsOfTwoSessionsIsSavedToTheGallery() {
        launch("gallery", ["-printQueuePaused"])
        openBuilder()
        XCTAssertEqual(app.buttons.matching(identifier: "savedComposite").count, 2, "the two sample Sessions")

        // Strip of three, mixed from both Sessions (group 0 is the newer).
        let strip = element("collageLayout.stripOfThree")
        XCTAssertTrue(strip.waitForExistence(timeout: 10))
        let row = app.scrollViews["collageLayouts"].firstMatch
        for _ in 0..<8 where !strip.isHittable {
            // Small steps, so the row can't fling past it.
            let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -100, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        strip.tap()
        XCTAssertTrue(strip.isSelected)
        XCTAssertFalse(element("collageSlot.3").exists, "Strip of three takes three photos")
        fill([(0, 0, 0), (1, 1, 1), (2, 0, 2)])
        attach("1-builder-filled")

        // A Shot already chosen can't fill another photo.
        tapScrolling(element("collageSlot.0"))
        let used = element("originalShot.1.1")
        XCTAssertTrue(used.waitForExistence(timeout: 10))
        XCTAssertFalse(used.isEnabled, "Photo 2's Shot is offered again for Photo 1")
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(element("collageSlot.0").waitForExistence(timeout: 5))

        tapScrolling(element("saveCollage"))
        XCTAssertTrue(element("screen.CollageBuilder").waitForNonExistence(timeout: 30), "the builder never closed")
        let notice = element("reprintNotice")
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertTrue(notice.label.contains("Saved the collage to the Gallery"), notice.label)
        XCTAssertEqual(app.buttons.matching(identifier: "savedComposite").count, 3, "no new Gallery item")
        let collage = app.buttons.matching(NSPredicate(format: "identifier == 'savedComposite' AND label CONTAINS %@",
                                                       "Made from several Sessions")).firstMatch
        XCTAssertTrue(collage.exists, "the new item isn't marked as a collage")
        attach("2-gallery-with-collage")
    }

    func testSaveAndPrintQueuesAPrint() {
        launch("gallery", ["-printQueuePaused"])
        openBuilder()
        // The Event's Collage Layout (Hero and two) is chosen to start with.
        XCTAssertTrue(element("collageLayout.heroAndTwo").waitForExistence(timeout: 10))
        XCTAssertTrue(element("collageLayout.heroAndTwo").isSelected)
        fill([(0, 1, 0), (1, 0, 0), (2, 1, 2)])

        let copies = app.steppers["collageCopies"].firstMatch
        scrollTo(copies)
        copies.buttons.element(boundBy: 1).tap()
        tapScrolling(element("saveAndPrintCollage"))
        XCTAssertTrue(element("screen.CollageBuilder").waitForNonExistence(timeout: 30), "the builder never closed")
        let notice = element("reprintNotice")
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertTrue(notice.label.contains("sent 2 copies to the Print Queue"), notice.label)
        attach("3-saved-and-printed")

        // The Print waits in the paused Print Queue.
        openSection("Status")
        let queued = app.staticTexts["Hero and two · 2 copies"].firstMatch
        for _ in 0..<12 where !queued.exists { scroll(up: true) }
        XCTAssertTrue(queued.exists, "no Print in the Print Queue")
        attach("4-print-queued")
    }

    func testAnEventWithNoOriginalShotsSaysWhyAndLinksToTheSetting() {
        launch("collageBuilderEmpty")
        XCTAssertTrue(element("collageEmpty").waitForExistence(timeout: 30), "no empty state")
        XCTAssertTrue(element("collageEmptyMessage").exists)
        XCTAssertFalse(element("collageSlot.0").exists)
        attach("5-empty")
        element("collageOpenKeepOriginals").tap()
        XCTAssertTrue(element("screen.CollageBuilder").waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars["Printing & saving"].waitForExistence(timeout: 10), "Printing & saving did not open")
        let keep = app.switches["keepOriginals"].firstMatch
        for _ in 0..<20 where !(keep.exists && keep.isHittable) { scroll(up: true) }
        XCTAssertTrue(keep.exists, "Keep original Shots isn't on Printing & saving")
        XCTAssertEqual(keep.value as? String, "0")
    }

    /// Three photos in one pass in the multi-select picker, numbered in tap order; a Shot tapped again
    /// is taken out and the later ones move up; one more than the Layout takes is refused.
    func testPickingThreePhotosInOnePassAndSavingTheCollage() {
        launch("gallery", ["-printQueuePaused"])
        openBuilder()
        // The Event's Collage Layout (Hero and two) takes three photos.
        XCTAssertTrue(element("collageLayout.heroAndTwo").waitForExistence(timeout: 10))
        tapScrolling(element("pickSeveral"))
        XCTAssertTrue(element("originalShot.0.0").waitForExistence(timeout: 10), "the multi-select picker never opened")
        func tapShot(_ id: String) { tapScrolling(element(id)) }
        func order(_ id: String) -> String? {
            let shot = element(id)
            scrollTo(shot)
            return shot.value as? String
        }
        tapShot("originalShot.0.0")
        tapShot("originalShot.1.1")
        tapShot("originalShot.0.1")
        XCTAssertEqual(order("originalShot.0.0"), "Photo 1")
        XCTAssertEqual(order("originalShot.1.1"), "Photo 2")
        XCTAssertEqual(order("originalShot.0.1"), "Photo 3")
        attach("6-picked-three")

        // A fourth is refused, with a note.
        tapShot("originalShot.1.0")
        XCTAssertTrue(element("pickSeveralNote").waitForExistence(timeout: 5), "no note about picking too many")
        XCTAssertEqual(order("originalShot.1.0"), "Not chosen")

        // Taking the first out moves the others up.
        tapShot("originalShot.0.0")
        XCTAssertEqual(order("originalShot.0.0"), "Not chosen")
        XCTAssertEqual(order("originalShot.1.1"), "Photo 1")
        XCTAssertEqual(order("originalShot.0.1"), "Photo 2")
        XCTAssertFalse(element("pickSeveralNote").exists)
        tapShot("originalShot.0.0")
        XCTAssertEqual(order("originalShot.0.0"), "Photo 3")

        element("pickSeveralDone").tap()
        for index in 0..<3 {
            let slot = element("collageSlot.\(index)")
            XCTAssertTrue(slot.waitForExistence(timeout: 10))
            XCTAssertEqual(slot.value as? String, "Chosen", "photo \(index + 1)")
        }
        tapScrolling(element("saveCollage"))
        XCTAssertTrue(element("screen.CollageBuilder").waitForNonExistence(timeout: 30), "the builder never closed")
        let notice = element("reprintNotice")
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertTrue(notice.label.contains("Saved the collage to the Gallery"), notice.label)
        XCTAssertEqual(app.buttons.matching(identifier: "savedComposite").count, 3)
    }

    /// Tap the preview for the collage at print resolution: it opens fitted, double-tap and pinch zoom
    /// in, double-tap again returns to fit, and it closes with the button or a pull down.
    func testTheFullSizePreviewOpensZoomsAndCloses() {
        launch("gallery")
        openBuilder()
        fill([(0, 0, 0), (1, 0, 1), (2, 1, 0)])
        scrollToTop()
        let preview = element("openFullSize")
        XCTAssertTrue(preview.waitForExistence(timeout: 10), "no preview to open")
        preview.tap()

        let full = element("fullSizePreview")
        XCTAssertTrue(full.waitForExistence(timeout: 60), "the full-size view never finished rendering")
        XCTAssertEqual(full.value as? String, "Fit")
        attach("7-full-size")
        full.doubleTap()
        expectValue(of: full, toNotBe: "Fit")
        attach("8-full-size-zoomed")
        full.doubleTap()
        expectValue(of: full, toBe: "Fit")
        full.pinch(withScale: 3, velocity: 2)
        expectValue(of: full, toNotBe: "Fit")

        element("closeFullSize").tap()
        XCTAssertTrue(element("screen.CollageFullSize").waitForNonExistence(timeout: 10), "the full-size view never closed")
        XCTAssertTrue(element("screen.CollageBuilder").exists)

        // A pull down while fitted closes it too.
        scrollToTop()
        element("openFullSize").tap()
        XCTAssertTrue(full.waitForExistence(timeout: 60))
        XCTAssertEqual(full.value as? String, "Fit")
        full.swipeDown(velocity: .fast)
        XCTAssertTrue(element("screen.CollageFullSize").waitForNonExistence(timeout: 10), "a pull down did not close it")
    }

    /// Two photos swap by touching and holding one on the preview and dragging it onto the other. (The
    /// rows' "Swap with Photo n" VoiceOver actions can't be driven from XCUITest.)
    func testPhotosSwapByDraggingOnThePreview() {
        launch("gallery")
        openBuilder()
        fill([(0, 0, 0), (1, 0, 1), (2, 1, 0)])
        XCTAssertTrue(element("collageSlot.0").label.contains("Shot 1"), element("collageSlot.0").label)
        XCTAssertTrue(element("collageSlot.1").label.contains("Shot 2"), element("collageSlot.1").label)

        scrollToTop()
        let from = element("collagePreviewSlot.0")
        let to = element("collagePreviewSlot.1")
        XCTAssertTrue(from.waitForExistence(timeout: 10) && to.exists)
        from.press(forDuration: 0.8, thenDragTo: to)
        let swapped = NSPredicate(format: "label CONTAINS 'Shot 2'")
        expectation(for: swapped, evaluatedWith: element("collageSlot.0"))
        waitForExpectations(timeout: 10)
        XCTAssertTrue(element("collageSlot.1").label.contains("Shot 1"), element("collageSlot.1").label)
        attach("9-swapped-by-drag")
    }

    // MARK: - Helpers

    private func expectValue(of element: XCUIElement, toBe value: String) {
        expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: element)
        waitForExpectations(timeout: 10)
    }

    private func expectValue(of element: XCUIElement, toNotBe value: String) {
        expectation(for: NSPredicate(format: "value != %@", value), evaluatedWith: element)
        waitForExpectations(timeout: 10)
    }

    /// Scrolls the builder back to its preview (the page, on a phone).
    private func scrollToTop() {
        let preview = element("collagePreviewSlot.0")
        for _ in 0..<12 where !(preview.exists && preview.isHittable) { scroll(up: false) }
    }

    private func openBuilder() {
        let make = app.buttons["makeCollage"].firstMatch
        XCTAssertTrue(make.waitForExistence(timeout: 30), "no Make a collage in the Gallery")
        XCTAssertTrue(app.buttons.matching(identifier: "savedComposite").firstMatch.waitForExistence(timeout: 10))
        make.tap()
        XCTAssertTrue(element("screen.CollageBuilder").waitForExistence(timeout: 10), "the builder did not open")
        XCTAssertTrue(element("collageSlot.0").waitForExistence(timeout: 20), "no photos to fill")
    }

    /// Fills each photo with group `g`'s Shot `s`: (photo index, g, s).
    private func fill(_ picks: [(Int, Int, Int)]) {
        for (index, group, shot) in picks {
            let slot = element("collageSlot.\(index)")
            tapScrolling(slot)
            let header = element("shotGroup.\(group)")
            XCTAssertTrue(header.waitForExistence(timeout: 10), "no Session \(group)")
            let choice = element("originalShot.\(group).\(shot)")
            tapScrolling(choice)
            XCTAssertTrue(slot.waitForExistence(timeout: 10))
            let chosen = NSPredicate(format: "value == 'Chosen'")
            expectation(for: chosen, evaluatedWith: slot)
            waitForExpectations(timeout: 10)
        }
    }

    private func scrollTo(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(element) never appeared")
        for swipe in 0..<16 where !element.isHittable { scroll(up: swipe < 8) }
        XCTAssertTrue(element.isHittable, "\(element) never scrolled into view")
    }

    /// Drags the content on the right: the builder's controls on an iPad, the whole page on a phone,
    /// and never the iPad's Operator sidebar.
    private func scroll(up: Bool) {
        let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.75))
        let high = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.4))
        if up { low.press(forDuration: 0.05, thenDragTo: high, withVelocity: .slow, thenHoldForDuration: 0.2) }
        else { high.press(forDuration: 0.05, thenDragTo: low, withVelocity: .slow, thenHoldForDuration: 0.2) }
    }

    private func tapScrolling(_ element: XCUIElement) {
        scrollTo(element)
        element.tap()
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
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
}
