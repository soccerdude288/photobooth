import XCTest

/// QR code on Review: the fake uploader stands in for photos.example.com, so
/// nothing here reaches the network.
final class ReviewQRCodeUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication.booth()
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    /// The pinned Review: the QR code holds the share page's address.
    func testPinnedReviewShowsTheQRCode() {
        app.setBoothArguments(["-screen", "reviewQRCode"])
        app.launch()
        XCTAssertTrue(app.images["reviewComposite"].waitForExistence(timeout: 15))
        let qr = element("reviewQRCode")
        XCTAssertTrue(qr.waitForExistence(timeout: 10), "no QR code after the upload")
        XCTAssertEqual(qr.value as? String, "https://photos.example.com/p/PreviewQR7k")
        XCTAssertTrue(app.staticTexts["Send it to your phone"].exists)
        attach("review-qr")
    }

    /// The Event doesn't offer it (the default): no QR code.
    func testNoQRCodeWhenTheEventDoesNotOfferIt() {
        app.setBoothArguments(["-screen", "review"])
        app.launch()
        XCTAssertTrue(app.images["reviewComposite"].waitForExistence(timeout: 15))
        XCTAssertFalse(element("reviewQRCode").waitForExistence(timeout: 3), "a QR code with the setting off")
    }

    /// A real Photo Session on fake devices: Review shows the QR code once the upload is back.
    func testASessionsReviewShowsTheQRCode() {
        launchSession(qrCode: "ready")
        XCTAssertTrue(element("reviewQRCode").waitForExistence(timeout: 10), "no QR code on a Session's Review")
        attach("session-qr")
    }

    /// The upload fails (offline, a refused token): Review carries on with no QR code.
    func testAFailedUploadShowsNoQRCode() {
        launchSession(qrCode: "fail")
        XCTAssertTrue(app.buttons["continueButton"].exists, "Review's Done should still be there")
        XCTAssertFalse(element("reviewQRCode").waitForExistence(timeout: 4), "a QR code after a failed upload")
    }

    /// Printing & saving's toggle, off for a new Event.
    func testTheEventToggle() {
        app.setBoothArguments(["-screen", "eventPrinting"])
        app.launch()
        XCTAssertTrue(app.navigationBars["Printing & saving"].waitForExistence(timeout: 20))
        let hideSidebar = app.buttons["Hide Sidebar"]
        if hideSidebar.waitForExistence(timeout: 3) { hideSidebar.tap() }
        let toggle = element("qrCodeOnReview")
        for _ in 0..<10 where !(toggle.exists && toggle.isHittable) { app.swipeUp() }
        XCTAssertTrue(toggle.isHittable)
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        XCTAssertEqual(toggle.value as? String, "1")
        attach("event-toggle-on")
    }

    // MARK: - Helpers

    private func launchSession(qrCode: String) {
        app.setBoothArguments(["-fakeDevices", "-skipOnboarding", "-freshStore", "-qrCode", qrCode])
        app.launch()
        let start = app.buttons["startButton"]
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        start.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.Review"].waitForExistence(timeout: 90))
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
