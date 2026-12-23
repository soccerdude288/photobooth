import XCTest

/// Operator Mode's manual photo print flow: source chooser in Status and Printer, and the
/// crop/resize editor with multi-size paper selection, orientation toggle, Fit/Fill, copies and Print.
final class ManualPhotoPrintUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testManualPrintEntryPointsExistOnStatusAndPrinter() {
        let app = XCUIApplication.booth(["-screen", "operatorStatus", "-printQueuePaused"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()

        let status = app.collectionViews["screen.OperatorStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        let statusButton = app.buttons["statusPrintManualPhoto"]
        for _ in 0..<8 where !statusButton.isHittable { status.swipeUp() }
        XCTAssertTrue(statusButton.exists)

        // Open Printer settings and verify its Manual print menu exposes Photo Library and Files.
        app.openOperatorPage("Printer")
        let printerSettings = app.descendants(matching: .any)["screen.PrinterSettings"].firstMatch
        XCTAssertTrue(printerSettings.waitForExistence(timeout: 10))
        let printerButton = app.buttons["printerPrintManualPhoto"]
        XCTAssertTrue(printerButton.waitForExistence(timeout: 5))
        printerButton.tap()
        XCTAssertTrue(app.buttons["Photo Library"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Files"].exists)
    }

    func testCropEditorSwitchesPaperSizeOrientationCopiesAndQueuesPrint() {
        let app = XCUIApplication.booth(["-screen", "manualPhotoPrint", "-printQueuePaused"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()

        let editor = app.descendants(matching: .any)["screen.ManualPhotoPrint"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 15))
        XCTAssertTrue(app.descendants(matching: .any)["manualPrintCropCanvas"].waitForExistence(timeout: 5))

        // Switch from 4×6 to 5×7.
        let size5x7 = app.buttons["manualPrintSize.5x7"]
        XCTAssertTrue(size5x7.waitForExistence(timeout: 5))
        size5x7.tap()
        XCTAssertTrue(size5x7.isSelected)

        // Toggle orientation (Landscape -> Portrait).
        let orientation = app.buttons["manualPrintOrientation"]
        XCTAssertTrue(orientation.waitForExistence(timeout: 5))
        orientation.tap()

        // Toggle Fit / Fill and Reset.
        let fitFill = app.buttons["manualPrintFitFill"]
        if fitFill.waitForExistence(timeout: 2) {
            fitFill.tap()
            let reset = app.buttons["manualPrintReset"]
            XCTAssertTrue(reset.isEnabled)
            reset.tap()
        }

        // Increase copies to 2.
        let plus = app.buttons["manualPrintCopiesPlus"]
        XCTAssertTrue(plus.waitForExistence(timeout: 5))
        plus.tap()
        XCTAssertEqual(app.staticTexts["manualPrintCopiesValue"].label, "2 copies")

        // Submit Print -> editor dismisses and confirmation notice shows on Printer settings.
        let submit = app.buttons["manualPrintSubmit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 5))
        submit.tap()

        let notice = app.descendants(matching: .any)["manualPrintNotice"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertFalse(editor.exists)
    }
}
