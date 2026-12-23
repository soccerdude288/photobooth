import XCTest

/// QR codes from the Gallery, after the fact. `-screen gallery` has two
/// sample Sessions without a link, a placeholder token and the fake uploader, so nothing reaches the
/// network. Run on an iPhone and an iPad.
final class GalleryQRUploadUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication.booth()
    }

    private func launch(qrCode: String = "ready") {
        app.setBoothArguments(["-screen", "gallery", "-printQueuePaused", "-qrCode", qrCode])
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private var tiles: XCUIElementQuery { app.buttons.matching(identifier: "savedComposite") }

    /// Get QR code uploads the photo and opens its QR code; the grid then marks it.
    func testGetQRCodeShowsTheQRCodePage() {
        launch()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 15), "The Gallery is empty")
        XCTAssertFalse(element("qrCodeTag").exists, "a sample photo already has a link")
        tiles.firstMatch.tap()
        let get = element("getQRCode")
        XCTAssertTrue(get.waitForExistence(timeout: 5), "No Get QR code in the viewer")
        get.tap()
        let qr = element("remoteShareQR")
        XCTAssertTrue(qr.waitForExistence(timeout: 10), "No QR code page after the upload")
        XCTAssertEqual(qr.value as? String, "https://photos.example.com/p/PreviewQR7k")
        XCTAssertTrue(element("remoteShareLink").exists, "No Share link")
        attach("gallery-qr-page")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element("galleryQRCode").waitForExistence(timeout: 5), "Get QR code didn't become QR code")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(element("qrCodeTag").waitForExistence(timeout: 5), "The grid doesn't mark the uploaded photo")
    }

    /// A failed upload says why and leaves Get QR code to try again.
    func testAFailedUploadSaysWhy() {
        launch(qrCode: "fail")
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 15))
        tiles.firstMatch.tap()
        let get = element("getQRCode")
        XCTAssertTrue(get.waitForExistence(timeout: 5))
        get.tap()
        XCTAssertTrue(app.alerts["Couldn't get a QR code"].waitForExistence(timeout: 10), "No failure alert")
        attach("gallery-qr-failed")
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(element("getQRCode").waitForExistence(timeout: 5), "Get QR code gone after a failure")
    }

    /// Upload all uploads both sample photos and reports it.
    func testUploadAllReportsItsResult() {
        launch()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 15))
        let all = element("uploadAllQR")
        XCTAssertTrue(all.waitForExistence(timeout: 5), "No Upload all")
        all.tap()
        let notice = element("reprintNotice")
        XCTAssertTrue(notice.waitForExistence(timeout: 15), "No summary after Upload all")
        XCTAssertTrue(app.staticTexts["Uploaded 2 photos."].exists, "Unexpected summary")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "qrCodeTag").count, 2)
        XCTAssertFalse(element("uploadAllQR").exists, "Upload all with nothing left to upload")
        attach("gallery-upload-all")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
