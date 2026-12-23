import XCTest

/// Every Remote action against the in-app demo booth (`-remoteDemoBooth`): a booth on fake devices
/// listening on loopback with real TLS, standing in for a second device.
final class RemoteDashboardUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication.booth(["-role", "remote", "-remoteDemoBooth"])
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft
        app.launch()
    }

    func testEveryActionRoundTripsWithItsResultShown() {
        openDemoBooth()

        tap("remotePauseQueue")
        expectResult("Printing paused")
        tap("remoteResumeQueue")
        expectResult("Printing resumed")

        // Cancel the last waiting Print, after confirming.
        let cancels = app.buttons.matching(identifier: "remoteCancelPrint")
        reveal(cancels.element(boundBy: cancels.count - 1)).tap()
        app.buttons["confirmCancelPrint"].firstMatch.tap()
        expectResult("Print cancelled")

        tap("remoteRetryPrint")
        expectResult("Retrying the Print")

        tap("remoteClearQueue")
        app.buttons["confirmClearQueue"].firstMatch.tap()
        expectResult("Waiting Prints cleared")

        // A Test Session from its tile, on the Attract Screen.
        XCTAssertTrue(reveal(button("remoteTestTile.photo"), towardsTop: true).isEnabled, "Test Session is off: \(blockerText())")
        tap("remoteTestTile.photo")
        expectResult("Started a Photo Test Session")
        // The booth leaves a Test Session to finish at the booth.
        XCTAssertTrue(reveal(app.staticTexts["remoteFinishBlocker"].firstMatch, towardsTop: true)
            .waitForExistence(timeout: 5))
    }

    /// A queued Print's photo opens large, and chosen Prints are cancelled together.
    func testPreviewAndCancelChosenPrints() {
        openDemoBooth()

        let thumbnail = app.descendants(matching: .any).matching(identifier: "remotePrintThumbnail").element(boundBy: 1)
        reveal(thumbnail)
        wait(for: [expectation(for: NSPredicate(format: "value == 'image'"), evaluatedWith: thumbnail)], timeout: 15)
        thumbnail.tap()
        let large = app.descendants(matching: .any)["remotePrintPreviewImage"]
        XCTAssertTrue(large.waitForExistence(timeout: 5))
        wait(for: [expectation(for: NSPredicate(format: "value == 'image'"), evaluatedWith: large)], timeout: 15)
        app.buttons["closeRemotePrintPreview"].tap()
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 5))

        tap("remoteSelectPrints")
        let checks = app.buttons.matching(identifier: "remoteSelectPrint")
        XCTAssertTrue(checks.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(checks.count, 3)
        XCTAssertFalse(app.buttons["remoteCancelPrint"].exists, "single Cancel hides while choosing")
        reveal(checks.element(boundBy: 1)).tap()
        reveal(checks.element(boundBy: 2)).tap()
        let cancelChosen = reveal(button("remoteCancelSelectedPrints"))
        XCTAssertEqual(cancelChosen.label, "Cancel 2 Prints")
        cancelChosen.tap()
        app.buttons["confirmCancelSelectedPrints"].firstMatch.tap()
        expectResult("2 Prints cancelled")
        // The failed Print wasn't chosen, so it stays.
        XCTAssertTrue(reveal(button("remoteRetryPrint")).exists)
        XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN {'remotePrint', 'remoteFailedPrint'}")).count, 1)
    }

    /// A Preset tile starts a Photo Session; Finish on Review is the guest's Done, so the Print is queued.
    func testFinishOnReviewQueuesThePrint() {
        openDemoBooth()
        clearTheQueue()
        XCTAssertTrue(reveal(button("remoteStartTile.collage"), towardsTop: true).isEnabled, "Start is off: \(blockerText())")
        tap("remoteStartTile.collage")
        expectResult("Started a Collage Session")
        // Every start tile waits for the Session to end, with the reason.
        XCTAssertTrue(app.staticTexts["remoteSessionBlocker"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(button("remoteStartTile.collage").isEnabled)
        XCTAssertFalse(button("remoteTestTile.photo").isEnabled)

        waitForNow(containing: "Review", timeout: 90)
        finishSession()
        // The Print the guest's Done queues.
        let print = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN {'remotePrint', 'remoteFailedPrint'}")).firstMatch
        XCTAssertTrue(reveal(print).exists)
        XCTAssertFalse(app.staticTexts["No Prints waiting"].exists)
        // It shows the photo it prints, asked of the booth like a Gallery thumbnail.
        let thumbnail = print.descendants(matching: .any)["remotePrintThumbnail"]
        wait(for: [expectation(for: NSPredicate(format: "value == 'image'"), evaluatedWith: thumbnail)], timeout: 15)

        // Back on the Attract Screen the tiles are on again.
        let enabled = NSPredicate(format: "enabled == true")
        // The list is scrolled down to the Print Queue: bring the tiles back (it unloads rows off screen).
        reveal(button("remoteStartTile.collage"), towardsTop: true)
        wait(for: [expectation(for: enabled, evaluatedWith: button("remoteStartTile.collage"))], timeout: 15)
        XCTAssertTrue(button("remoteTestTile.photo").isEnabled)
    }

    /// Finish during the Countdown is Start over: nothing is saved or printed.
    func testFinishDuringCountdownKeepsNothing() {
        openDemoBooth()
        clearTheQueue()
        let before = galleryPhotos()
        tap("remoteStartTile.collage")
        expectResult("Started a Collage Session")
        waitForNow(containing: "Countdown", timeout: 15)
        finishSession(confirm: "Cancel Session")
        waitForNow(containing: "Attract Screen", timeout: 10)
        // Wait past the cancelled Shot, then inspect the booth's actual Gallery.
        // Its three seeded Composites stay; the cancelled Session must add nothing.
        sleep(5)
        XCTAssertTrue(reveal(app.staticTexts["No Prints waiting"].firstMatch).exists)
        XCTAssertTrue(reveal(button("remoteStartTile.collage"), towardsTop: true).isEnabled)
        let after = galleryPhotos()
        XCTAssertEqual(after.count, before.count, "Finish during Countdown saved a Composite")
        XCTAssertEqual(after.newest, before.newest, "Finish during Countdown saved a Composite")
    }

    private func galleryPhotos() -> (count: Int, newest: String?) {
        app.buttons["remoteDemoGallery"].tap()
        XCTAssertTrue(app.navigationBars["Gallery"].waitForExistence(timeout: 5))
        let photos = app.buttons.matching(identifier: "savedComposite")
        XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 5))
        let result = (count: photos.count, newest: photos.firstMatch.label)
        app.buttons["closeDemoGallery"].tap()
        XCTAssertTrue(app.buttons["remoteDemoGallery"].waitForExistence(timeout: 5))
        return result
    }

    private func openDemoBooth() {
        let booth = app.buttons.matching(identifier: "pairedBooth").matching(NSPredicate(format: "label CONTAINS 'Demo booth'")).firstMatch
        XCTAssertTrue(booth.waitForExistence(timeout: 15))
        booth.tap()
        XCTAssertTrue(app.descendants(matching: .any)["remoteFreshness"].waitForExistence(timeout: 15))
        XCTAssertTrue(reveal(button("remoteRetryPrint")).waitForExistence(timeout: 15),
                      "the demo booth's first Print should fail")
    }

    /// Cancels the demo booth's seeded Prints, so a new one stands out.
    private func clearTheQueue() {
        tap("remoteClearQueue")
        app.buttons["confirmClearQueue"].firstMatch.tap()
        expectResult("Waiting Prints cleared")
        XCTAssertTrue(reveal(app.staticTexts["No Prints waiting"].firstMatch).exists)
    }

    /// After Review the tap sends at once ("Finish → Attract", no dialog); before Review it is "Cancel Session"
    /// and asks first (`confirm`).
    private func finishSession(confirm: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let finish = reveal(button("remoteFinishSession"), towardsTop: true)
        XCTAssertTrue(finish.isEnabled, "Finish is off", file: file, line: line)
        XCTAssertEqual(finish.label, confirm ?? "Finish → Attract", file: file, line: line)
        finish.tap()
        let confirmButton = app.buttons["confirmFinishSession"].firstMatch
        if let confirm {
            XCTAssertTrue(confirmButton.waitForExistence(timeout: 5), file: file, line: line)
            XCTAssertEqual(confirmButton.label, confirm, file: file, line: line)
            confirmButton.tap()
        } else {
            XCTAssertFalse(confirmButton.waitForExistence(timeout: 1), "Finish asked first", file: file, line: line)
        }
        expectResult("Session finished", file: file, line: line)
    }

    private func waitForNow(containing text: String, timeout: TimeInterval, file: StaticString = #filePath, line: UInt = #line) {
        let now = app.descendants(matching: .any)["remoteNow"].firstMatch
        reveal(now, towardsTop: true)
        let shows = NSPredicate(format: "label CONTAINS %@", text)
        let result = XCTWaiter().wait(for: [expectation(for: shows, evaluatedWith: now)], timeout: timeout)
        XCTAssertEqual(result, .completed, "Now never showed \"\(text)\"; it says \"\(now.label)\"", file: file, line: line)
    }

    private func blockerText() -> String {
        let blocker = app.staticTexts["remoteSessionBlocker"].firstMatch
        return blocker.exists ? blocker.label : "no reason shown"
    }

    private func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }

    private func tap(_ id: String) {
        let towardsTop = id.hasPrefix("remoteStartTile.") || id.hasPrefix("remoteTestTile.")
        reveal(button(id), towardsTop: towardsTop).tap()
    }

    /// Scrolls the lazy list until `element` is on screen.
    @discardableResult
    private func reveal(_ element: XCUIElement, towardsTop: Bool = false) -> XCUIElement {
        let list = app.collectionViews.firstMatch
        let visible = { element.exists && element.isHittable }
        // Each query is slow while the dashboard updates live, so stop as soon as it shows.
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

    private func expectResult(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let result = app.descendants(matching: .any).matching(identifier: "remoteActionResult")
            .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        let shown = app.descendants(matching: .any)["remoteActionResult"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10),
                      "no result \"\(text)\"; showing \"\(shown.exists ? shown.label : "nothing")\"", file: file, line: line)
        XCTAssertEqual(result.value as? String, "ok", file: file, line: line)
    }
}
