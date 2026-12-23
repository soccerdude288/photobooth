import XCTest

extension XCUIApplication {
    /// Hides the software keyboard if it shows a Hide key (the iPad's). While it's up on iPad, the
    /// next tap outside it is swallowed, so tap a button only after this. Nothing on iPhone.
    func hideKeyboard() {
        let hide = keyboards.buttons["Hide keyboard"]
        guard hide.exists else { return }
        hide.tap()
        // A tap while it's still sliding away is lost too.
        _ = keyboards.firstMatch.waitForNonExistence(timeout: 3)
        Thread.sleep(forTimeInterval: 0.5)
    }
}

extension XCUIElement {
    /// Replaces a text field's text with `text`. A busy simulator can repeat a key while typing, so it
    /// checks the result and types again (up to three times).
    func replaceText(with text: String, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<3 {
            tap()
            let current = value as? String ?? ""
            if !current.isEmpty {
                typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2))
            }
            typeText(text)
            if value as? String == text { return }
        }
        XCTAssertEqual(value as? String, text, "couldn't type into \(self)", file: file, line: line)
    }
}
