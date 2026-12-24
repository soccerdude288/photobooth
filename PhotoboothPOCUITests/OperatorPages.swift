import XCTest

/// Operator Mode's pages, as UI tests reach them: from the sidebar (iPad) or the page list (a collapsed
/// split view on iPhone), by page title.
extension XCUIApplication {
    private static let operatorSections = [
        "Events": "events", "Status": "status", "Gallery": "gallery", "Test Session": "testSession",
        "Start screen": "startScreen", "Name & Look": "nameAndLook", "Layouts & Overlay": "layouts", "Session": "session",
        "Printing & saving": "printing", "Camera": "camera", "Printer": "printer", "Remote": "remote", "Device & tools": "device",
    ]

    /// Every page title, in the sidebar's order.
    static let operatorPageTitles = ["Events", "Status", "Gallery", "Test Session", "Start screen", "Name & Look",
                                     "Layouts & Overlay", "Session", "Printing & saving", "Camera", "Printer", "Remote", "Device & tools"]

    /// The page that holds an Event setting's switch.
    static func operatorPage(forSwitch id: String) -> String {
        switch id {
        case "printingEnabled", "printsOnRequest", "saveToPhotos", "keepOriginals": return "Printing & saving"
        case "allowRetake", "poseHints": return "Session"
        case "layoutCycle", "guestLayoutSwitch", "smartCrop": return "Layouts & Overlay"
        default: return "Start screen"
        }
    }

    /// A page's row in the sidebar.
    func operatorRow(_ page: String) -> XCUIElement {
        guard let section = Self.operatorSections[page] else {
            XCTFail("No Operator Mode page is called \(page)")
            return staticTexts[page].firstMatch
        }
        // The identifier is on the row's icon and its title; only the title takes a tap.
        let title = staticTexts.matching(identifier: "operatorSection.\(section)").firstMatch
        return title.exists ? title : descendants(matching: .any).matching(identifier: "operatorSection.\(section)").firstMatch
    }

    /// Opens a page, first going back to the list when it's covered (iPhone, or a pushed page).
    func openOperatorPage(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let row = operatorRow(title)
        let back = navigationBars.buttons["BackButton"].firstMatch
        func showing() -> Bool {
            guard row.exists, row.isHittable else { return false }
            let bar = navigationBars.firstMatch
            return !bar.exists || row.frame.minY >= bar.frame.maxY - 1
        }
        // A test may have hidden the sidebar.
        let showSidebar = buttons["Show Sidebar"].firstMatch
        if !row.waitForExistence(timeout: 3), showSidebar.exists { showSidebar.tap() }
        for _ in 0..<3 where !showing() && back.exists {
            back.tap()
            _ = row.waitForExistence(timeout: 2)
        }
        let list = collectionViews.firstMatch
        if !showing() { list.swipeDown() }
        if !showing() { list.swipeUp() }
        XCTAssertTrue(row.exists, "\(title) isn't in the sidebar", file: file, line: line)
        row.tap()
        // The page already chosen, with one pushed over it: its Back leads to it.
        if !navigationBars[title].waitForExistence(timeout: 2), back.exists { back.tap() }
        XCTAssertTrue(navigationBars[title].waitForExistence(timeout: 10), "\(title) did not open", file: file, line: line)
    }
}
