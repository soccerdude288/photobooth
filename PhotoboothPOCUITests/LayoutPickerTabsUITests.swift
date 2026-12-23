import XCTest

/// The Layout pickers on Layouts & Overlay, which group Layouts into a tab per Look, Classic and Mine.
final class LayoutPickerTabsUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication.booth(["-screen", "eventLayoutPicker"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    /// Scrolls the page, down and then back up, until `element` is on screen.
    private func scrollTo(_ element: XCUIElement) {
        for swipe in 0..<24 {
            if element.waitForExistence(timeout: 1), element.isHittable { break }
            if swipe < 12 { app.swipeUp() } else { app.swipeDown() }
        }
        XCTAssertTrue(element.exists && element.isHittable, "the element never scrolled into view")
    }

    func testSwitchingTabsShowsThatTabsLayoutsAndOneCanBeSelected() {
        // The sample Event uses Hero and two, so the picker opens on Classic.
        let classic = element("layoutTab.collage.classic")
        XCTAssertTrue(app.navigationBars["Collage Layout"].waitForExistence(timeout: 20))
        // On a phone the Operator sidebar opens over the list.
        let hideSidebar = app.buttons["Hide Sidebar"]
        if hideSidebar.waitForExistence(timeout: 3) { hideSidebar.tap() }
        scrollTo(classic)
        XCTAssertTrue(classic.isSelected)
        XCTAssertTrue(element("layout.heroAndTwo").exists)
        XCTAssertFalse(element("layout.neonParty-collage").exists)

        let neon = element("layoutTab.collage.look.neonParty")
        // The tab bar scrolls sideways; on an iPhone an earlier Look's tab starts off its left edge.
        let bar = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: classic.frame.midY))
        for _ in 0..<8 where !(neon.exists && neon.isHittable) {
            bar.press(forDuration: 0.05, thenDragTo: bar.withOffset(CGVector(dx: 120, dy: 0)))
        }
        neon.tap()
        XCTAssertTrue(neon.isSelected)
        let template = element("layout.neonParty-collage")
        XCTAssertTrue(template.waitForExistence(timeout: 3))
        XCTAssertFalse(element("layout.heroAndTwo").exists)

        scrollTo(template)
        template.tap()
        XCTAssertTrue(template.isSelected, "tapping a Layout in a non-default tab selects it")
    }
}
