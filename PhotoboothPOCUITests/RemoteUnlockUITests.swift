import XCTest

/// Unlocking a Protected Event from the Remote's Gallery against the in-app demo
/// booth (`-remoteDemoBooth -remoteDemoProtected`) over real TLS. The demo booth's current Event is a
/// locked Protected Event holding two Composites and a GIF.
final class RemoteUnlockUITests: XCTestCase {
    private var app: XCUIApplication!
    /// `RemoteDemoBooth.protectedPassword`, a test value.
    private let password = "demo-party-password"

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication.booth(["-role", "remote", "-remoteDemoBooth", "-remoteDemoProtected"])
        // The Remote turns a phone portrait; on an iPad it stays landscape like the booth.
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft
        app.launch()
    }

    /// Locked → a wrong password says so with the tries left → the right one lists the Gallery, and a
    /// Composite reprints.
    func testTheRightPasswordUnlocksTheGalleryAndAWrongOneSaysSo() {
        openGallery()
        let locked = app.descendants(matching: .any)["remoteGalleryLocked"]
        XCTAssertTrue(locked.waitForExistence(timeout: 90), "the Gallery never showed the locked Event:\n\(app.debugDescription)")

        let unlock = app.buttons["remoteGalleryUnlock"].firstMatch
        XCTAssertTrue(unlock.waitForExistence(timeout: 5))
        unlock.tap()
        let field = app.secureTextFields["remoteUnlockPassword"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no password prompt:\n\(app.debugDescription)")
        let submit = app.buttons["remoteUnlockSubmit"].firstMatch
        XCTAssertFalse(submit.isEnabled, "Unlock is on with no password")

        enter("not the password", in: field)
        submit.tap()
        let error = app.descendants(matching: .any)["remoteUnlockError"].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 30), "no wrong-password message")
        XCTAssertTrue(error.label.contains("4 tries left"), "said: \(error.label)")
        XCTAssertEqual(error.value as? String, "wrongPassword")
        // The field was cleared as it went.
        XCTAssertFalse(submit.isEnabled)

        enter(password, in: field)
        submit.tap()
        XCTAssertTrue(app.descendants(matching: .any)["remoteUnlockSheet"].waitForNonExistence(timeout: 60), "the prompt never closed")
        let grid = app.descendants(matching: .any)["remoteGalleryGrid"]
        XCTAssertTrue(grid.waitForExistence(timeout: 30), "the Gallery never listed after unlocking")
        XCTAssertEqual(grid.value as? String, "loaded 3 of 3")

        // Its Gallery works: a Composite opens and reprints.
        let segment = app.segmentedControls["remoteGalleryFilter"].buttons["Photos"]
        XCTAssertTrue(segment.waitForExistence(timeout: 10))
        segment.tap()
        let photo = app.buttons.matching(identifier: "remoteGalleryItem").matching(NSPredicate(format: "value == 'composite'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 20))
        photo.tap()
        let reprint = app.buttons["remoteReprint"].firstMatch
        XCTAssertTrue(reprint.waitForExistence(timeout: 20))
        reprint.tap()
        let oneCopy = app.buttons["1 copy"].firstMatch
        XCTAssertTrue(oneCopy.waitForExistence(timeout: 5))
        oneCopy.tap()
        let result = app.descendants(matching: .any).matching(identifier: "remoteGalleryResult")
            .matching(NSPredicate(format: "label CONTAINS 'Sent 1 copy'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 30), "the reprint wasn't accepted")
        XCTAssertEqual(result.value as? String, "ok")
    }

    private func openGallery() {
        let booth = app.buttons.matching(identifier: "pairedBooth").matching(NSPredicate(format: "label CONTAINS 'Demo booth'")).firstMatch
        XCTAssertTrue(booth.waitForExistence(timeout: 30))
        booth.tap()
        let open = app.buttons["remoteOpenGallery"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.tap()
        XCTAssertTrue(app.navigationBars["Gallery"].waitForExistence(timeout: 10))
        // The first listing can miss its 10 s answer on a loaded test Mac (the booth shares this process).
        let locked = app.descendants(matching: .any)["remoteGalleryLocked"]
        let retry = app.buttons["remoteGalleryRetry"]
        let deadline = Date().addingTimeInterval(90)
        while !locked.exists, Date() < deadline {
            if retry.exists, !locked.exists { retry.tap() }
            _ = locked.waitForExistence(timeout: 3)
        }
    }

    private func enter(_ text: String, in field: XCUIElement) {
        field.tap()
        field.typeText(text)
    }
}
