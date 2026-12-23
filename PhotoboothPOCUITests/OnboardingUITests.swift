import XCTest

final class OnboardingUITests: XCTestCase {
    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    func testWalkingThroughSetupOpensTheBoothWithTheHint() {
        let app = XCUIApplication.booth(["-screen", "onboarding"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()

        XCTAssertTrue(element("screen.Onboarding", in: app).waitForExistence(timeout: 10))
        let next = app.buttons["onboardingContinue"]
        // Welcome, Event, Sessions, Look, Printing, Camera position.
        for _ in 0..<6 {
            XCTAssertTrue(next.waitForExistence(timeout: 5))
            next.tap()
        }

        // A half-typed or mismatched PIN can't be saved; empty keeps the current one.
        let entry = app.secureTextFields["onboardingPIN"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        entry.typeText("24")
        XCTAssertFalse(next.isEnabled)
        entry.typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(next.isEnabled)
        next.tap()

        XCTAssertTrue(element("onboardingPracticeLight", in: app).waitForExistence(timeout: 5))
        next.tap()

        let guest = element("guestScreen", in: app)
        XCTAssertTrue(guest.waitForExistence(timeout: 5))
        XCTAssertEqual(guest.value as? String, "attract")
        let dismiss = app.buttons["operatorHoldHintDismiss"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5))
        dismiss.tap()
        XCTAssertFalse(element("operatorHoldHint", in: app).waitForExistence(timeout: 2))
    }
}
