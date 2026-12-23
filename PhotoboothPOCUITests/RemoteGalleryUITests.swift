import XCTest

/// The Remote's Gallery against the in-app demo booth (`-remoteDemoBooth`) over real TLS: 150 extra
/// Composites (`-remoteDemoGallery`) listed 20 a page, plus its seeded Composites, GIF and
/// Guestbook Message.
final class RemoteGalleryUITests: XCTestCase {
    private var app: XCUIApplication!
    /// 150 extras, the three Composites behind the seeded Prints, a GIF and a Guestbook Message.
    private let galleryTotal = 155

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication.booth(["-role", "remote", "-remoteDemoBooth",
                                       "-remoteDemoGallery", "150", "-remoteGalleryPageSize", "20"])
        // The Remote turns a phone portrait; on an iPad it stays landscape like the booth.
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft
        app.launch()
    }

    func testTheGridPagesInAsTheOperatorScrolls() {
        openGallery()
        XCTAssertTrue(app.buttons.matching(identifier: "remoteGalleryItem").firstMatch.waitForExistence(timeout: 30))
        let grid = app.descendants(matching: .any)["remoteGalleryGrid"]
        let first = loaded(grid)
        XCTAssertEqual(first.total, galleryTotal)
        XCTAssertLessThan(first.loaded, galleryTotal, "everything was listed before scrolling")
        XCTAssertEqual(first.loaded % 20, 0, "pages are 20 items")

        var swipes = 0
        while loaded(grid).loaded < galleryTotal, swipes < 40 {
            grid.swipeUp(velocity: .fast)
            swipes += 1
        }
        XCTAssertEqual(loaded(grid).loaded, galleryTotal, "scrolling to the end listed every page")
        let end = app.staticTexts["\(galleryTotal) items"]
        for _ in 0..<5 where !end.exists { grid.swipeUp(velocity: .fast) }
        XCTAssertTrue(end.waitForExistence(timeout: 10), "no end of the Gallery")
    }

    func testACompositeOpensFullSizeWithTheShareSheetAndLeavesNothingBehind() {
        openGallery()
        filter("Photos", showsOnly: "composite")
        let photo = app.buttons.matching(identifier: "remoteGalleryItem").matching(NSPredicate(format: "value == 'composite'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 15))
        photo.tap()

        XCTAssertTrue(app.descendants(matching: .any)["remoteMediaViewer"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["remoteViewerImage"].waitForExistence(timeout: 20), "the full-size file never came")
        let share = app.descendants(matching: .any)["remoteShare"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        XCTAssertTrue(shareSheet().waitForExistence(timeout: 10), "no share sheet:\n\(app.debugDescription)")
        closeShareSheet()

        app.buttons["remoteViewerDone"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["remoteMediaViewer"].waitForNonExistence(timeout: 5))
        leaveGallery()
        expectNoDownloadsOnThePhone()
    }

    func testAGifOpensFullSize() {
        openGallery()
        filter("GIFs", showsOnly: "gif")
        let gif = app.buttons.matching(identifier: "remoteGalleryItem").firstMatch
        XCTAssertTrue(gif.waitForExistence(timeout: 15))
        gif.tap()
        XCTAssertTrue(app.descendants(matching: .any)["remoteViewerImage"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.descendants(matching: .any)["remoteShare"].firstMatch.exists)
        // Swiping the viewer away also deletes the file.
        app.descendants(matching: .any)["remoteMediaViewer"].swipeDown(velocity: .fast)
        if app.buttons["remoteViewerDone"].exists { app.buttons["remoteViewerDone"].firstMatch.tap() }
        XCTAssertTrue(app.descendants(matching: .any)["remoteMediaViewer"].waitForNonExistence(timeout: 5))
        leaveGallery()
        expectNoDownloadsOnThePhone()
    }

    func testAGuestbookMessageOffersNoFullSize() {
        openGallery()
        filter("Messages", showsOnly: "message")
        let message = app.buttons.matching(identifier: "remoteGalleryItem").firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 20))
        message.tap()

        XCTAssertTrue(app.staticTexts["remoteMessageAtTheIPad"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["remoteMessageAtTheIPad"].label, "Get this one at the iPad")
        // No viewer, download, save or share.
        XCTAssertFalse(app.descendants(matching: .any)["remoteMediaViewer"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["remoteViewerProgress"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["remoteShare"].exists)
        app.buttons["remoteMessageDone"].tap()
        XCTAssertTrue(app.staticTexts["remoteMessageAtTheIPad"].waitForNonExistence(timeout: 5))
        leaveGallery()
        expectNoDownloadsOnThePhone()
    }

    // MARK: - Helpers

    private func openGallery() {
        let booth = app.buttons.matching(identifier: "pairedBooth").matching(NSPredicate(format: "label CONTAINS 'Demo booth'")).firstMatch
        XCTAssertTrue(booth.waitForExistence(timeout: 30))
        booth.tap()
        let open = app.buttons["remoteOpenGallery"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.tap()
        XCTAssertTrue(app.navigationBars["Gallery"].waitForExistence(timeout: 10))
        // The first listing can miss its 10 s answer on a loaded test Mac (the booth shares this
        // process); the screen then offers Try again, as it would to the Operator.
        let filter = app.segmentedControls["remoteGalleryFilter"]
        let retry = app.buttons["remoteGalleryRetry"]
        let deadline = Date().addingTimeInterval(90)
        while !filter.exists, Date() < deadline {
            if retry.exists { retry.tap() }
            _ = filter.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(filter.exists, "the Gallery never listed")
    }

    /// Picks a filter and waits until the grid shows only that kind.
    private func filter(_ title: String, showsOnly kind: String) {
        let segment = app.segmentedControls["remoteGalleryFilter"].buttons[title]
        XCTAssertTrue(segment.waitForExistence(timeout: 15))
        segment.tap()
        let others = app.buttons.matching(identifier: "remoteGalleryItem").matching(NSPredicate(format: "value != %@", kind))
        let filtered = XCTWaiter().wait(for: [expectation(for: NSPredicate(format: "count == 0"), evaluatedWith: others)], timeout: 10)
        XCTAssertEqual(filtered, .completed, "\(title) still shows other kinds")
    }

    private func leaveGallery() {
        app.navigationBars["Gallery"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["remoteOpenGallery"].waitForExistence(timeout: 5))
    }

    /// The demo booth's readout of `tmp/RemoteDownloads` on this phone.
    private func expectNoDownloadsOnThePhone() {
        let readout = app.buttons["remoteDemoGallery"].firstMatch
        XCTAssertTrue(readout.waitForExistence(timeout: 5))
        let none = NSPredicate(format: "value == '0 downloads on this phone'")
        let result = XCTWaiter().wait(for: [expectation(for: none, evaluatedWith: readout)], timeout: 10)
        XCTAssertEqual(result, .completed, "files left on the phone: \(readout.value ?? "nil")")
    }

    /// "loaded n of m" on the grid.
    private func loaded(_ grid: XCUIElement) -> (loaded: Int, total: Int) {
        let numbers = ((grid.value as? String) ?? "").split(separator: " ").compactMap { Int($0) }
        return numbers.count == 2 ? (numbers[0], numbers[1]) : (-1, -1)
    }

    /// The system share sheet, as iOS 26 and 27 show it.
    private func shareSheet() -> XCUIElement {
        let ids = ["ActivityListView", "UIActivityContentView", "Share"]
        let labels = ["Save Image", "Save to Files", "AirDrop", "Copy"]
        return app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@ OR label IN %@", ids, labels)).firstMatch
    }

    private func closeShareSheet() {
        let close = app.buttons.matching(NSPredicate(format: "identifier == 'Close' OR label == 'Close'")).firstMatch
        if close.exists {
            close.tap()
        } else {
            // iPad popover: a tap outside it.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.buttons["remoteViewerDone"].waitForExistence(timeout: 5))
        let gone = XCTWaiter().wait(for: [expectation(for: NSPredicate(format: "isHittable == true"),
                                                      evaluatedWith: app.buttons["remoteViewerDone"].firstMatch)], timeout: 5)
        XCTAssertEqual(gone, .completed, "the share sheet didn't close")
    }
}
