import XCTest

/// Reprint and Delete everywhere from the Remote's Gallery against the in-app demo booth
/// (`-remoteDemoBooth`) over real TLS. The booth opens with three Prints (the
/// first failed), their three Composites, a GIF and a Guestbook Message.
final class RemoteGalleryActionsUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication.booth(["-role", "remote", "-remoteDemoBooth"])
        // The Remote turns a phone portrait; on an iPad it stays landscape like the booth.
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft
        app.launch()
    }

    /// A reprinted Composite joins the booth's Print Queue, and the dashboard shows its row.
    func testAReprintShowsUpInTheDashboardsQueue() {
        openDemoBooth()
        clearTheQueue()

        openGallery()
        openFirst(kind: "composite", filter: "Photos")
        let reprint = app.buttons["remoteReprint"].firstMatch
        XCTAssertTrue(reprint.waitForExistence(timeout: 10))
        reprint.tap()
        chooseOneCopy()
        expectGalleryResult("Sent 1 copy to the Print Queue", value: "ok")

        app.buttons["remoteViewerDone"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["remoteMediaViewer"].waitForNonExistence(timeout: 5))
        leaveGallery()
        let row = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier IN {'remotePrint', 'remoteFailedPrint'}")).firstMatch
        XCTAssertTrue(reveal(row).exists, "the reprint never reached the dashboard's queue")
        XCTAssertFalse(app.staticTexts["No Prints waiting"].exists)
    }

    /// Delete everywhere needs both steps: the list of what goes, then the typed word.
    func testDeleteEverywhereNeedsTheTwoStepConfirm() {
        openDemoBooth()
        openGallery()
        let grid = app.descendants(matching: .any)["remoteGalleryGrid"]
        let before = loaded(grid).total
        XCTAssertGreaterThan(before, 0)
        openFirst(kind: "gif", filter: "GIFs")

        let delete = app.buttons["remoteDeleteEverywhere"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 10))
        // A GIF can't be reprinted.
        XCTAssertFalse(app.buttons["remoteReprint"].exists)
        delete.tap()

        // Step 1: what goes. Nothing can be deleted from here.
        let confirm = app.descendants(matching: .any)["remoteDeleteConfirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Its copy in the iPad's Photos app"].exists)
        XCTAssertFalse(app.buttons["remoteDeleteNow"].exists)
        app.buttons["remoteDeleteContinue"].firstMatch.tap()

        // Step 2: the button waits for the word.
        let now = app.buttons["remoteDeleteNow"].firstMatch
        XCTAssertTrue(now.waitForExistence(timeout: 5))
        XCTAssertFalse(now.isEnabled, "Delete is on before the word is typed")
        let word = app.textFields["remoteDeleteWord"].firstMatch
        XCTAssertTrue(word.waitForExistence(timeout: 5))
        word.tap()
        word.typeText("DELET")
        XCTAssertFalse(now.isEnabled, "Delete is on with the wrong word")
        word.typeText("E")
        let enabled = XCTWaiter().wait(for: [expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: now)], timeout: 5)
        XCTAssertEqual(enabled, .completed)
        now.tap()

        // The booth deleted it: the viewer closes and the Gallery says so.
        XCTAssertTrue(app.descendants(matching: .any)["remoteMediaViewer"].waitForNonExistence(timeout: 30))
        expectGalleryResult("Removed everywhere", value: "deleted:0")
        let fewer = NSPredicate(format: "value CONTAINS %@", "of \(before - 1)")
        let listed = XCTWaiter().wait(for: [expectation(for: fewer, evaluatedWith: grid)], timeout: 20)
        XCTAssertEqual(listed, .completed, "the Gallery still lists it: \(grid.value ?? "nil")")
    }

    /// The booth refuses a reprint during a Session, and the Remote shows its reason as is.
    func testARefusalShowsTheBoothsReason() {
        openDemoBooth()
        let start = reveal(app.buttons["remoteStartTile.collage"].firstMatch, towardsTop: true)
        XCTAssertTrue(start.isEnabled, "Start is off")
        start.tap()
        let started = app.descendants(matching: .any).matching(identifier: "remoteActionResult")
            .matching(NSPredicate(format: "label CONTAINS 'Started'")).firstMatch
        XCTAssertTrue(started.waitForExistence(timeout: 10))

        openGallery()
        openFirst(kind: "composite", filter: "Photos")
        let reprint = app.buttons["remoteReprint"].firstMatch
        XCTAssertTrue(reprint.waitForExistence(timeout: 10))
        reprint.tap()
        chooseOneCopy()
        expectGalleryResult("Refused: A Session is in progress", value: "refused:sessionInProgress")
    }

    /// The demo booth's newest Composite was uploaded for a QR code on Review: the viewer opens its QR
    /// code page, with the link to share. A GIF has none.
    func testTheQRCodePageShowsTheShareLink() {
        openDemoBooth()
        openGallery()
        openFirst(kind: "composite", filter: "Photos")
        let button = app.buttons["remoteQRCode"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no QR code button for an uploaded Composite")
        button.tap()
        let qr = app.descendants(matching: .any)["remoteShareQR"]
        XCTAssertTrue(qr.waitForExistence(timeout: 10))
        XCTAssertEqual(qr.value as? String, "https://photos.example.com/p/PreviewQR7k")
        XCTAssertTrue(app.descendants(matching: .any)["remoteShareLink"].exists)
        XCTAssertTrue(app.buttons["remoteCopyLink"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "remote-qr-page"
        shot.lifetime = .keepAlways
        add(shot)

        app.navigationBars["QR code"].buttons.element(boundBy: 0).tap()
        let done = app.buttons["remoteViewerDone"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "Back didn't return to the viewer")
        done.tap()
        XCTAssertTrue(app.descendants(matching: .any)["remoteMediaViewer"].waitForNonExistence(timeout: 5))
        openFirst(kind: "gif", filter: "GIFs")
        XCTAssertTrue(app.buttons["remoteDeleteEverywhere"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["remoteQRCode"].exists, "a GIF has no QR code")
    }

    /// Get QR code: an older Composite has no link; the demo booth uploads it with
    /// its fake uploader and the viewer opens the QR code page.
    func testGetQRCodeUploadsAtTheBoothAndOpensTheQRCode() {
        openDemoBooth()
        openGallery()
        let segment = app.segmentedControls["remoteGalleryFilter"].buttons["Photos"]
        XCTAssertTrue(segment.waitForExistence(timeout: 15))
        segment.tap()
        let composites = app.buttons.matching(identifier: "remoteGalleryItem").matching(NSPredicate(format: "value == 'composite'"))
        XCTAssertTrue(composites.element(boundBy: 1).waitForExistence(timeout: 20))
        composites.element(boundBy: 1).tap()
        XCTAssertTrue(app.descendants(matching: .any)["remoteMediaViewer"].waitForExistence(timeout: 10))
        let get = app.buttons["remoteGetQRCode"].firstMatch
        XCTAssertTrue(get.waitForExistence(timeout: 10), "no Get QR code for a Composite without a link")
        XCTAssertFalse(app.buttons["remoteQRCode"].exists)
        get.tap()
        let qr = app.descendants(matching: .any)["remoteShareQR"]
        XCTAssertTrue(qr.waitForExistence(timeout: 15), "the QR code page didn't open after the upload")
        XCTAssertEqual(qr.value as? String, "https://photos.example.com/p/PreviewQR7k")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "remote-get-qr"
        shot.lifetime = .keepAlways
        add(shot)
        app.navigationBars["QR code"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["remoteQRCode"].firstMatch.waitForExistence(timeout: 5), "Get QR code didn't become QR code")
    }

    // MARK: - Helpers

    /// Picks "1 copy" in Reprint's menu. A tap while the menu is still opening is lost (on iPhone and
    /// iPad), so it waits for the menu to settle first.
    private func chooseOneCopy(file: StaticString = #filePath, line: UInt = #line) {
        let oneCopy = app.buttons["1 copy"].firstMatch
        XCTAssertTrue(oneCopy.waitForExistence(timeout: 5), "no copies menu:\n\(app.debugDescription)", file: file, line: line)
        Thread.sleep(forTimeInterval: 0.7)
        oneCopy.tap()
    }

    private func openDemoBooth() {
        let booth = app.buttons.matching(identifier: "pairedBooth").matching(NSPredicate(format: "label CONTAINS 'Demo booth'")).firstMatch
        XCTAssertTrue(booth.waitForExistence(timeout: 30))
        booth.tap()
        XCTAssertTrue(app.descendants(matching: .any)["remoteFreshness"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["remoteOpenGallery"].waitForExistence(timeout: 20))
    }

    /// Cancels the demo booth's seeded Prints, so a new one stands out.
    private func clearTheQueue() {
        reveal(app.buttons["remoteClearQueue"].firstMatch).tap()
        app.buttons["confirmClearQueue"].firstMatch.tap()
        XCTAssertTrue(reveal(app.staticTexts["No Prints waiting"].firstMatch).exists)
    }

    private func openGallery() {
        app.buttons["remoteOpenGallery"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Gallery"].waitForExistence(timeout: 10))
        // The first listing can miss its 10 s answer on a loaded test Mac (the booth shares this process).
        let filter = app.segmentedControls["remoteGalleryFilter"]
        let retry = app.buttons["remoteGalleryRetry"]
        let deadline = Date().addingTimeInterval(90)
        while !filter.exists, Date() < deadline {
            if retry.exists { retry.tap() }
            _ = filter.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(filter.exists, "the Gallery never listed")
    }

    /// Filters to one kind and opens its first item.
    private func openFirst(kind: String, filter title: String) {
        let segment = app.segmentedControls["remoteGalleryFilter"].buttons[title]
        XCTAssertTrue(segment.waitForExistence(timeout: 15))
        segment.tap()
        let item = app.buttons.matching(identifier: "remoteGalleryItem").matching(NSPredicate(format: "value == %@", kind)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 20))
        item.tap()
        XCTAssertTrue(app.descendants(matching: .any)["remoteMediaViewer"].waitForExistence(timeout: 10))
    }

    private func leaveGallery() {
        app.navigationBars["Gallery"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["remoteOpenGallery"].waitForExistence(timeout: 5))
    }

    private func expectGalleryResult(_ text: String, value: String, file: StaticString = #filePath, line: UInt = #line) {
        let result = app.descendants(matching: .any).matching(identifier: "remoteGalleryResult")
            .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        let shown = app.descendants(matching: .any)["remoteGalleryResult"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 30),
                      "no result \"\(text)\"; showing \"\(shown.exists ? shown.label : "nothing")\"", file: file, line: line)
        XCTAssertEqual(result.value as? String, value, file: file, line: line)
    }

    /// "loaded n of m" on the grid.
    private func loaded(_ grid: XCUIElement) -> (loaded: Int, total: Int) {
        XCTAssertTrue(grid.waitForExistence(timeout: 20))
        let numbers = ((grid.value as? String) ?? "").split(separator: " ").compactMap { Int($0) }
        return numbers.count == 2 ? (numbers[0], numbers[1]) : (-1, -1)
    }

    /// Scrolls the dashboard's lazy list until `element` is on screen.
    @discardableResult
    private func reveal(_ element: XCUIElement, towardsTop: Bool = false) -> XCUIElement {
        let list = app.collectionViews.firstMatch
        let visible = { element.exists && element.isHittable }
        for down in [towardsTop, !towardsTop] {
            var swipes = 0
            while !visible(), swipes < 8 {
                if down { list.swipeDown() } else { list.swipeUp() }
                swipes += 1
            }
        }
        XCTAssertTrue(visible(), "can't reach \(element)")
        return element
    }
}
