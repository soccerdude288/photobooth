import XCTest

final class RemotePageUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testRemotePageShowsThePairingCodeAndResetDisconnectsRemotes() {
        let app = XCUIApplication.booth(["-screen", "operatorRemote"])
        // Like the other Operator tests: the booth's landscape, whatever an earlier test left.
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["remotePairingQR"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "connectedRemote").count, 2)

        let reset = app.buttons["resetRemotePairing"]
        // The Remote page's list: on iPad, Operator Mode's sidebar is the first collection view.
        let form = app.collectionViews.containing(.any, identifier: "remotePairingQR").firstMatch
        for _ in 0..<10 where !(reset.exists && reset.isHittable) { form.swipeUp(velocity: .slow) }
        reset.tap()
        let confirm = app.buttons["confirmResetRemotePairing"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.descendants(matching: .any)["noRemotesConnected"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "connectedRemote").count, 0)
    }
}
