import XCTest

/// The Gallery's Retaken filter: `-screen gallery` has two sample Sessions
/// and no filter; `-screen galleryRetaken` adds a Retaken Composite and opens on the filter. Run on an
/// iPhone and an iPad.
final class GalleryRetakenUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication.booth()
    }

    private func launch(_ screen: String) {
        app.setBoothArguments(["-screen", screen, "-printQueuePaused"])
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private var tiles: XCUIElementQuery { app.buttons.matching(identifier: "savedComposite") }

    func testWithoutRetakenItemsThereIsNoFilter() {
        launch("gallery")
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 15), "The Gallery is empty")
        XCTAssertEqual(tiles.count, 2, "the two sample Sessions")
        XCTAssertFalse(element("galleryFilter").exists, "a filter with nothing retaken")
        XCTAssertFalse(app.staticTexts["Retaken"].exists)
        attach("gallery")
    }

    func testTheRetakenFilterShowsOnlyRetakenItemsWithABadgeAndTheUsualActions() {
        launch("galleryRetaken")
        let filter = element("galleryFilter")
        XCTAssertTrue(filter.waitForExistence(timeout: 15), "No Retaken filter")
        XCTAssertTrue(app.buttons["Retaken (1)"].exists, "The filter doesn't show its count")
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(tiles.count, 1, "Retaken shows only the Retaken Composite")
        attach("gallery-retaken")

        // The detail badges it and offers Reprint, Share and Delete everywhere as usual.
        tiles.firstMatch.tap()
        XCTAssertTrue(element("retakenBadge").waitForExistence(timeout: 5), "No Retaken badge in the detail")
        XCTAssertTrue(element("reprint").exists, "No Reprint")
        XCTAssertTrue(element("shareComposite").waitForExistence(timeout: 5), "No Share")
        XCTAssertTrue(element("deleteEverywhere").exists, "No Delete everywhere")
        attach("gallery-retaken-detail")
        // Reprint works as for any Composite (the queue is paused, so nothing prints).
        element("reprint").tap()
        XCTAssertTrue(element("reprintNotice").waitForExistence(timeout: 5), "Reprint didn't reach the Print Queue")

        // Photos, the default, leaves it out.
        app.buttons["Photos"].firstMatch.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(tiles.count, 2, "Photos lists only the two kept Sessions")
        XCTAssertFalse(app.staticTexts["Retaken"].exists, "a Retaken Composite under Photos")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
