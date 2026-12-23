import XCTest

/// An upright booth (`BoothOrientation`) on an iPhone and an iPad, on fake devices.
final class PortraitBoothUITests: XCTestCase {
    private let app = XCUIApplication.booth()

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private var guestScreen: XCUIElement { app.descendants(matching: .any)["guestScreen"] }
    private var isUpright: Bool { app.windows.firstMatch.frame.height > app.windows.firstMatch.frame.width }

    /// iPadOS's windowed multitasking ignores an app's orientations: the window keeps its shape whichever
    /// way the iPad stands (the booth iPad uses Full Screen Apps). Tests of turning skip there.
    private func skipWhenWindowed() throws {
        let screen = XCUIApplication(bundleIdentifier: "com.apple.springboard").frame
        let window = app.windows.firstMatch.frame
        let fills = abs(window.width * window.height - screen.width * screen.height) < 1
        try XCTSkipUnless(fills, "The app runs in a window (iPadOS windowed multitasking), which ignores its orientations")
    }

    /// iPadOS 27 ignores an app's orientations full screen too, and honours only its lock
    /// (`OrientationLock`): the lock holds the way the iPad faces but can't turn it.
    private var ignoresOrientations: Bool {
        guard UIDevice.current.userInterfaceIdiom == .pad,
              let major = Int(UIDevice.current.systemVersion.split(separator: ".").first ?? "") else { return false }
        return major >= 27
    }

    private func launch(_ arguments: [String]) {
        app.setBoothArguments(["-skipOnboarding"] + arguments)
        app.launch()
    }

    private func waitForScreen(_ name: String, timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line) {
        let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", name), object: guestScreen)
        XCTAssertEqual(XCTWaiter().wait(for: [reached], timeout: timeout), .completed,
                       "Expected \(name), on \(guestScreen.value ?? "nothing")", file: file, line: line)
    }

    private func waitForTurn(upright: Bool, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isUpright == upright { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return isUpright == upright
    }

    /// The Main Camera's picture is whole (3:2), with every start tile below it and on screen.
    func testAttractStacksTheTilesUnderAWholeLandscapePicture() {
        launch(["-orientation", "portrait", "-screen", "attractNonstop"])
        let preview = app.descendants(matching: .any)["portraitPicture"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 15))
        XCTAssertTrue(waitForTurn(upright: true))
        XCTAssertEqual(preview.frame.width / preview.frame.height, 1.5, accuracy: 0.05)
        let window = app.windows.firstMatch.frame
        for id in ["startButton", "start-single", "start-nonstop", "start-stopMotion", "start-boomerang", "start-message"] {
            let tile = app.buttons[id]
            XCTAssertTrue(tile.exists, "\(id) is missing")
            XCTAssertGreaterThanOrEqual(tile.frame.minY, preview.frame.maxY, "\(id) covers the picture")
            XCTAssertTrue(window.contains(tile.frame.insetBy(dx: 2, dy: 2)), "\(id) is off screen: \(tile.frame)")
        }
    }

    /// The front camera's picture is upright (3:4).
    func testTheFrontCamerasPictureIsUpright() {
        launch(["-orientation", "portrait", "-screen", "countdown", "-cameraMode", "ipadCamera", "-fallbackAfter", "0.1"])
        let preview = app.descendants(matching: .any)["portraitPicture"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 15))
        XCTAssertTrue(waitForTurn(upright: true))
        XCTAssertEqual(preview.frame.width / preview.frame.height, 0.75, accuracy: 0.05)
        let digits = app.staticTexts["countdownDigits"]
        XCTAssertTrue(digits.exists)
        XCTAssertGreaterThanOrEqual(digits.frame.minY, preview.frame.maxY, "The countdown covers the picture")
    }

    /// A whole Photo Session: countdown, Review with its sheet, and Done.
    func testAPhotoSessionRunsUpright() {
        launch(["-orientation", "portrait", "-freshStore"])
        waitForScreen("attract", timeout: 20)
        XCTAssertTrue(waitForTurn(upright: true))
        app.buttons["startButton"].tap()
        waitForScreen("countdown")
        XCTAssertTrue(app.buttons["startOverButton"].exists)
        waitForScreen("review", timeout: 90)
        app.buttons["shareButton"].tap()
        XCTAssertTrue(app.buttons["shareAirDrop"].waitForExistence(timeout: 5))
        app.buttons["shareDone"].tap()
        XCTAssertTrue(app.buttons["shareAirDrop"].waitForNonExistence(timeout: 5))
        waitForScreen("review", timeout: 5)
        app.buttons["continueButton"].tap()
        waitForScreen("attract", timeout: 30)
    }

    /// The PIN pad is never under the share sheet.
    func testHoldingTheStatusLightPutsTheShareSheetAway() {
        launch(["-orientation", "portrait", "-screen", "shareOptions"])
        XCTAssertTrue(app.buttons["shareAirDrop"].waitForExistence(timeout: 15))
        let light = app.descendants(matching: .any)["statusLight"].firstMatch
        light.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 3)
        XCTAssertTrue(app.otherElements["screen.OperatorPin"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["shareAirDrop"].waitForNonExistence(timeout: 5))
    }

    /// Device & tools turns the booth.
    func testTheOperatorTurnsTheBooth() throws {
        launch(["-orientation", "saved", "-screen", "operatorDevice"])
        let picker = app.segmentedControls["boothOrientationPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 15))
        try skipWhenWindowed()
        for (name, upright) in [("Landscape", false), ("Portrait", true)] {
            picker.buttons[name].tap()
            XCTAssertTrue(picker.buttons[name].isSelected)
            let isPad = min(app.windows.firstMatch.frame.width, app.windows.firstMatch.frame.height) >= 600
            // Operator Mode stays upright on a phone, and faces the booth's way on an iPad. An iPadOS 27
            // iPad can't be turned by the app: the Operator turns it, and then it holds.
            if ignoresOrientations { XCUIDevice.shared.orientation = upright ? .portrait : .landscapeLeft }
            XCTAssertTrue(waitForTurn(upright: isPad ? upright : true), "\(name)")
            app.buttons["backToBooth"].firstMatch.tap()
            XCTAssertTrue(guestScreen.waitForExistence(timeout: 10))
            XCTAssertTrue(waitForTurn(upright: upright), "The booth isn't \(name)")
            if ignoresOrientations {
                // Held: a tilt doesn't turn a fixed booth. Read from the app, which now faces against the device.
                XCUIDevice.shared.orientation = upright ? .landscapeLeft : .portrait
                RunLoop.current.run(until: Date().addingTimeInterval(1.5))
                let layout = app.descendants(matching: .any)["guestLayout"].firstMatch
                XCTAssertEqual(layout.value as? String, upright ? "portrait" : "landscape", "A \(name) booth turned with the iPad")
                XCUIDevice.shared.orientation = upright ? .portrait : .landscapeLeft
            }
            guard name == "Landscape" else { return }
            // Back in, through the PIN.
            let light = app.descendants(matching: .any)["statusLight"].firstMatch
            light.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 3)
            for digit in ["1", "2", "3", "4"] { app.buttons["pin\(digit)"].tap() }
            XCTAssertTrue(picker.waitForExistence(timeout: 10) || openDevicePage(), "Device & tools didn't open")
        }
    }

    private func openDevicePage() -> Bool {
        let row = app.descendants(matching: .any)["operatorSection.device"].firstMatch
        guard row.waitForExistence(timeout: 5) else { return false }
        row.tap()
        return app.segmentedControls["boothOrientationPicker"].waitForExistence(timeout: 5)
    }

    /// An automatic booth turns between Sessions, never during one.
    func testAnAutomaticBoothHoldsStillDuringASession() throws {
        launch(["-orientation", "automatic", "-freshStore"])
        waitForScreen("attract", timeout: 20)
        try skipWhenWindowed()
        XCTAssertTrue(waitForTurn(upright: true))
        app.buttons["startButton"].tap()
        waitForScreen("countdown")
        XCUIDevice.shared.orientation = .landscapeLeft
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(app.descendants(matching: .any)["guestLayout"].firstMatch.value as? String, "portrait",
                       "The booth turned during a Session")
        app.buttons["startOverButton"].tap()
        waitForScreen("attract")
        XCTAssertTrue(waitForTurn(upright: false), "The booth didn't catch up on the Attract Screen")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitForTurn(upright: true))
    }
}
