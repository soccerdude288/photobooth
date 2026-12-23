import XCTest

/// The Layout builder on whatever simulator runs it: the iPad split or the iPhone's compact shell.
/// The canvas reports its selection (kind, size and position in canvas pixels) as its value.
final class LayoutBuilderUITests: XCTestCase {
    private var app: XCUIApplication!
    private var canvas: XCUIElement { app.descendants(matching: .any)["builderCanvas"] }

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication.booth(["-screen", "layoutBuilder"])
        // Operator Mode, which holds the builder, is portrait on a phone (OrientationPolicy).
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft
        app.launch()
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
    }

    /// A point on the 1800×1200 canvas, which is centred and aspect-fitted inside the canvas element.
    private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        let frame = canvas.frame
        let scale = min(frame.width / 1800, frame.height / 1200)
        let origin = CGVector(dx: (frame.width - 1800 * scale) / 2, dy: (frame.height - 1200 * scale) / 2)
        return canvas.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: origin.dx + x * scale, dy: origin.dy + y * scale))
    }

    private var summary: String { canvas.value as? String ?? "" }

    private func waitForSummary(_ predicate: @escaping (String) -> Bool, _ message: String) {
        let deadline = Date().addingTimeInterval(3)
        while !predicate(summary), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        XCTAssertTrue(predicate(summary), "\(message): \(summary)")
    }

    func testDraggingAPhotoMovesItAndUndoPutsItBack() {
        // The hero photo of Hero and two is 1140×760 at 40, 40.
        point(600, 420).tap()
        waitForSummary({ $0 == "Photo selected, 1140 by 760 at 40, 40" }, "tap selects the hero photo")
        point(600, 420).press(forDuration: 0.2, thenDragTo: point(760, 560))
        waitForSummary({ $0.hasPrefix("Photo selected, 1140 by 760 at") && !$0.hasSuffix("at 40, 40") }, "drag moves it")
        app.buttons["builderUndo"].tap()
        waitForSummary({ $0 == "Photo selected, 1140 by 760 at 40, 40" }, "undo puts it back")
    }

    func testDraggingACornerHandleResizesThePhoto() {
        point(600, 420).tap()
        waitForSummary({ $0 == "Photo selected, 1140 by 760 at 40, 40" }, "tap selects the hero photo")
        // Bottom-right handle at 1180, 800; drag it up and in.
        point(1180, 800).press(forDuration: 0.2, thenDragTo: point(900, 620))
        waitForSummary({ $0.hasPrefix("Photo selected,") && $0.hasSuffix("at 40, 40") && !$0.contains("1140 by 760") },
                       "the corner resizes it and the opposite corner stays put")
    }

    func testInspectorIsAlwaysReachable() {
        let inspector = app.descendants(matching: .any)["builderInspector"]
        XCTAssertTrue(inspector.waitForExistence(timeout: 5))
        let toggle = app.buttons["builderInspectorToggle"]
        guard toggle.exists else { return } // The regular split has no toggle: the inspector stays put.
        toggle.tap()
        XCTAssertTrue(inspector.waitForNonExistence(timeout: 3))
        app.buttons["backgroundTool"].tap()
        XCTAssertTrue(inspector.waitForExistence(timeout: 3))
    }
}
