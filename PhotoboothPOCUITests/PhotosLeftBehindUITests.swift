import XCTest

/// Status → Photos items left behind, on sample entries and the in-memory Photos library (`PreviewPhotosLibrary`).
final class PhotosLeftBehindUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testOperatorDeletesOneEntryFromPhotosAndKeepsTheOther() {
        let app = XCUIApplication.booth(["-screen", "operatorStatus", "-photosLeftBehindSamples"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let status = app.collectionViews["screen.OperatorStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        let link = app.descendants(matching: .any)["photosLeftBehindLink"]
        for _ in 0..<10 where !link.isHittable { status.swipeUp() }
        XCTAssertTrue(link.isHittable)
        link.tap()

        let page = app.collectionViews["screen.PhotosLeftBehind"]
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "backToBooth").count, 1)
        let items = app.descendants(matching: .any).matching(identifier: "photosLeftBehindItem")
        XCTAssertTrue(items.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(items.count, 2)
        XCTAssertTrue(app.staticTexts["3 copies still in the Photos app"].exists)
        XCTAssertTrue(app.staticTexts["1 copy still in the Photos app"].exists)

        app.buttons["deleteLeftBehindFromPhotos"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Deleted from the Photos app."].waitForExistence(timeout: 5))
        XCTAssertTrue(items.element(boundBy: 1).waitForNonExistence(timeout: 5))
        XCTAssertEqual(items.count, 1)

        app.buttons["keepLeftBehind"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Kept in the Photos app."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Nothing left behind"].waitForExistence(timeout: 5))

        // Status stops pointing at the page once nothing is left.
        app.navigationBars["Photos items left behind"].buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(link.waitForNonExistence(timeout: 5))
    }
}
