import XCTest

/// The grey frame mask on the Photo countdown (`countdown-frame-mask`), on fake devices.
final class FrameMaskUITests: XCTestCase {
    private let app = XCUIApplication.booth()

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func mask() -> XCUIElement { app.descendants(matching: .any)["frameMask"] }

    /// A portrait slot's window is narrower than the screen, so the Countdown greys the sides.
    func testCountdownGreysOutsideAPortraitSlot() {
        app.setBoothArguments(["-skipOnboarding", "-screen", "countdown", "-collageLayout", "editorialPortrait"])
        app.launch()
        XCTAssertTrue(app.otherElements["screen.Countdown"].waitForExistence(timeout: 15))
        XCTAssertTrue(mask().waitForExistence(timeout: 5))
        let value = mask().value as? String ?? ""
        XCTAssertTrue(value.hasPrefix("x "), "The mask should describe its window, got \(value)")
    }

    /// The Shot moment keeps the mask over the Shot just taken.
    func testShotMomentKeepsTheMask() {
        app.setBoothArguments(["-skipOnboarding", "-screen", "shotMoment", "-collageLayout", "editorialPortrait"])
        app.launch()
        XCTAssertTrue(app.otherElements["screen.ShotMoment"].waitForExistence(timeout: 15))
        XCTAssertTrue(mask().waitForExistence(timeout: 5))
    }

    /// A GIF countdown is not a framing countdown: there is no mask.
    func testGifCountdownHasNoMask() {
        app.setBoothArguments(["-skipOnboarding", "-screen", "gifCountdown", "-collageLayout", "editorialPortrait"])
        app.launch()
        XCTAssertTrue(app.otherElements["screen.GifCapture"].waitForExistence(timeout: 15)
                      || app.descendants(matching: .any)["livePreview"].waitForExistence(timeout: 15))
        XCTAssertFalse(mask().waitForExistence(timeout: 2), "A GIF countdown showed the frame mask")
    }
}
