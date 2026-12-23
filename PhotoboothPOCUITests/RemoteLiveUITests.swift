import XCTest

/// The Remote's Live screen against the in-app demo booth (`-remoteDemoBooth`), over real TLS: a
/// camera frame arrives, and Take a photo starts the booth's countdown.
final class RemoteLiveUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication.booth(["-role", "remote", "-remoteDemoBooth"])
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft
        app.launch()
    }

    func testCameraFrameAndTakeAPhoto() {
        let booth = app.buttons.matching(identifier: "pairedBooth").matching(NSPredicate(format: "label CONTAINS 'Demo booth'")).firstMatch
        XCTAssertTrue(booth.waitForExistence(timeout: 15))
        booth.tap()
        XCTAssertTrue(app.descendants(matching: .any)["remoteFreshness"].waitForExistence(timeout: 15))

        app.buttons["remoteOpenLive"].firstMatch.tap()
        let picture = app.descendants(matching: .any)["remoteLivePicture"].firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 10))
        let showsFrame = NSPredicate(format: "value == 'frame'")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: showsFrame, evaluatedWith: picture)], timeout: 15), .completed,
                       "no camera frame; it says \(picture.value as? String ?? "nothing")")

        let take = app.buttons["remoteTakePhoto"].firstMatch
        let enabled = NSPredicate(format: "enabled == true")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: enabled, evaluatedWith: take)], timeout: 15), .completed)
        take.tap()
        let result = app.staticTexts["remoteTakePhotoResult"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        XCTAssertEqual(result.value as? String, "ok", result.label)
        // The booth is counting down now, and Take a photo waits for the Session to end.
        let now = app.staticTexts["remoteLiveNow"].firstMatch
        let counting = NSPredicate(format: "label CONTAINS 'Countdown'")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: counting, evaluatedWith: now)], timeout: 10), .completed,
                       "the booth isn't counting down: \(now.label)")
        XCTAssertFalse(take.isEnabled)
    }
}
