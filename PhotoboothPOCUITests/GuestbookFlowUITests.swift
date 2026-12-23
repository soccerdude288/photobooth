import XCTest

final class GuestbookFlowUITests: XCTestCase {
    /// Attract → Leave a message → Get ready → Recording → Done → Playback → Thank you, on fake devices.
    func testGuestbookSessionRunsEndToEnd() {
        let app = XCUIApplication.booth(["-fakeDevices", "-skipOnboarding"])
        app.launch()

        let leave = app.buttons["start-message"]
        XCTAssertTrue(leave.waitForExistence(timeout: 15), "Attract offers Leave a message when the Capture Card is up")
        leave.tap()

        XCTAssertTrue(app.otherElements["screen.GetReady"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.otherElements["screen.Recording"].waitForExistence(timeout: 10))
        let done = app.buttons["doneButton"]
        XCTAssertTrue(done.exists)
        sleep(2)
        done.tap()

        XCTAssertTrue(app.otherElements["screen.Playback"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.otherElements["screen.ThankYou"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.otherElements["screen.Attract"].waitForExistence(timeout: 15))
    }

    /// A muted Playback (the Event's default) says "Tap for sound" by the mute button until the
    /// guest turns the sound on.
    func testMutedPlaybackHintsAtSoundUntilUnmuted() {
        let app = XCUIApplication.booth(["-screen", "playback"])
        app.launch()

        let hint = app.descendants(matching: .any)["tapForSound"]
        XCTAssertTrue(hint.waitForExistence(timeout: 10))
        let mute = app.buttons["playbackMuteButton"]
        XCTAssertEqual(mute.label, "Sound off")
        mute.tap()
        XCTAssertTrue(hint.waitForNonExistence(timeout: 3))
        XCTAssertEqual(mute.label, "Sound on")
    }
}
