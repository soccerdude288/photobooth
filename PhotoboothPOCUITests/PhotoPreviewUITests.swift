import XCTest

final class PhotoPreviewUITests: XCTestCase {
    func testReviewShowsCapturedComposite() {
        let app = XCUIApplication.booth(["-screen", "review"])
        app.launch()
        XCTAssertTrue(app.images["reviewComposite"].waitForExistence(timeout: 10),
                      "Review must show the captured composite, not a placeholder")
        for shot in 1...3 {
            XCTAssertTrue(app.images["reviewShot\(shot)"].exists,
                          "Review must show Shot \(shot) separately")
        }
    }
}
