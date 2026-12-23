import XCTest

/// Hardware smoke test: run on an iPad with a Sony camera plugged in (USB Connection = PC Remote).
///   xcodebuild test -project PhotoboothPOC.xcodeproj -scheme PhotoboothPOC \
///     -destination id=<device id> -allowProvisioningUpdates -resultBundlePath build/uitest.xcresult
/// Screenshots land in the result bundle; the app's command log is in its Documents/camera-log.txt.
final class CameraFlowUITests: XCTestCase {
    private let app = XCUIApplication.booth(realDevices: true)
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUpWithError() throws {
        // The POC screen's ImageCaptureCore raises in a simulator (DiagnosticsView): the app can crash
        // within seconds of launch, so every test here runs only on a device.
        try SimulatorOnly.skipInSimulator("the POC screen's ImageCaptureCore crashes in a simulator; needs the kit")
        continueAfterFailure = true
        // The POC screen; without it the app opens the kiosk. The real camera and Capture Card.
        app.setBoothArguments(["-diagnostics"], realDevices: true)
    }

    /// Fails without the camera on USB (it never reaches Live); the others skip without the kit.
    func testLiveViewAndCapture() {
        app.launch()
        snapshot("1-launched")

        let status = app.staticTexts["status"]
        let live = waitFor(timeout: 90, "status Live") {
            self.acceptSystemAlerts()
            return status.exists && status.label == "Live"
        }
        snapshot("2-after-connect (status: \(status.exists ? status.label : "?"))")
        guard live else {
            XCTFail("Camera never reached Live. Status: \(status.exists ? status.label : "missing")")
            return
        }

        // With an HDMI capture card connected the HDMI feed replaces the USB live view.
        XCTAssertTrue(waitFor(timeout: 20, "live view frame") {
            self.app.images["liveView"].exists || self.app.descendants(matching: .any)["hdmiPreview"].exists
        }, "No preview shown")
        sleep(2)
        snapshot("3-live-view")

        app.buttons["shutter"].tap()
        let gotPhoto = waitFor(timeout: 60, "captured photo") {
            self.acceptSystemAlerts()
            return self.app.images["lastPhoto"].exists
        }
        snapshot("4-after-capture (status: \(status.exists ? status.label : "?"))")
        XCTAssertTrue(gotPhoto, "No photo arrived after pressing the shutter")

        let saveStatus = app.staticTexts["saveStatus"]
        let saved = waitFor(timeout: 30, "photo saved") {
            self.acceptSystemAlerts()
            return saveStatus.exists && saveStatus.label != "Saving photo…"
        }
        snapshot("5-after-save (\(saveStatus.exists ? saveStatus.label : "no status"))")
        XCTAssertTrue(saved && saveStatus.label == "Photo saved to Photos", "Photo not saved: \(saveStatus.exists ? saveStatus.label : "no status")")
    }

    /// Needs an HDMI capture card on the iPad; skipped otherwise.
    func testHDMIVideoRecording() throws {
        if ProcessInfo.processInfo.environment["PREFER_HDMI_AUDIO"] == "1" { app.launchArguments.append("-preferHDMIAudio") }
        app.launch()
        let hdmiDevice = app.descendants(matching: .any)["hdmiDevice"]
        let found = waitFor(timeout: 20, "HDMI device") {
            self.acceptSystemAlerts()
            return hdmiDevice.exists
        }
        snapshot("v1-launched")
        try XCTSkipUnless(found, "No HDMI capture device connected")
        sleep(2)
        snapshot("v2-hdmi-preview")

        app.segmentedControls["mode"].buttons["Video"].tap()
        app.buttons["shutter"].tap()
        let recording = waitFor(timeout: 10, "recording badge") {
            self.acceptSystemAlerts()
            return self.app.descendants(matching: .any)["recordingBadge"].exists
        }
        XCTAssertTrue(recording, "Recording didn't start")
        sleep(5)
        snapshot("v3-recording")
        app.buttons["shutter"].tap()

        let saveStatus = app.staticTexts["saveStatus"]
        let saved = waitFor(timeout: 30, "video saved") {
            self.acceptSystemAlerts()
            return saveStatus.exists
        }
        snapshot("v4-after-stop (\(saveStatus.exists ? saveStatus.label : "no status"))")
        XCTAssertTrue(saved && saveStatus.label == "Video saved to Photos", "Video not saved: \(saveStatus.exists ? saveStatus.label : "no status")")
    }

    /// Photo → video → photo → video in one app session (needs camera USB + HDMI capture card).
    func testSwitchBetweenPhotoAndVideo() throws {
        app.launch()
        let status = app.staticTexts["status"]
        let counts = app.staticTexts["counts"]
        let hdmiDevice = app.descendants(matching: .any)["hdmiDevice"]
        let ready = waitFor(timeout: 60, "camera Live + HDMI") {
            self.acceptSystemAlerts()
            return status.exists && status.label == "Live" && hdmiDevice.exists
        }
        snapshot("s0-ready")
        try XCTSkipUnless(ready, "Needs the camera on USB (Live) and an HDMI capture card")

        func expectCounts(_ photos: Int, _ videos: Int, _ step: String) {
            let label = "Photos: \(photos) · Videos: \(videos) · GIFs: 0"
            let ok = waitFor(timeout: 45, step) {
                self.acceptSystemAlerts()
                return counts.exists && counts.label == label
            }
            snapshot("\(step) (\(counts.exists ? counts.label : "no counts"))")
            XCTAssertTrue(ok, "\(step): expected \(label), got \(counts.exists ? counts.label : "nothing")")
        }

        func takePhoto(expect photos: Int, _ videos: Int, _ step: String) {
            app.segmentedControls["mode"].buttons["Photo"].tap()
            app.buttons["shutter"].tap()
            expectCounts(photos, videos, step)
        }

        func recordVideo(expect photos: Int, _ videos: Int, _ step: String) {
            app.segmentedControls["mode"].buttons["Video"].tap()
            app.buttons["shutter"].tap()
            let started = waitFor(timeout: 10, "recording") { self.app.descendants(matching: .any)["recordingBadge"].exists }
            XCTAssertTrue(started, "\(step): recording didn't start")
            sleep(4)
            snapshot("\(step)-recording")
            app.buttons["shutter"].tap()
            expectCounts(photos, videos, step)
        }

        takePhoto(expect: 1, 0, "s1-photo")
        recordVideo(expect: 1, 1, "s2-video")
        takePhoto(expect: 2, 1, "s3-photo")
        recordVideo(expect: 2, 2, "s4-video")
    }

    /// GIF mode: ~2.5 s of the preview feed (HDMI if connected, else USB live view) → boomerang GIF.
    func testGIF() throws {
        app.launch()
        let status = app.staticTexts["status"]
        let hdmiDevice = app.descendants(matching: .any)["hdmiDevice"]
        let ready = waitFor(timeout: 60, "a preview source") {
            self.acceptSystemAlerts()
            return hdmiDevice.exists || (status.exists && status.label == "Live")
        }
        try XCTSkipUnless(ready, "Needs the camera on USB or an HDMI capture card")
        sleep(2)
        app.segmentedControls["mode"].buttons["GIF"].tap()
        app.buttons["shutter"].tap()
        let capturing = waitFor(timeout: 5, "GIF badge") { self.app.descendants(matching: .any)["gifBadge"].exists }
        snapshot("g1-capturing")
        XCTAssertTrue(capturing, "GIF capture didn't start")

        let counts = app.staticTexts["counts"]
        let saved = waitFor(timeout: 45, "GIF saved") {
            self.acceptSystemAlerts()
            return counts.exists && counts.label.hasSuffix("GIFs: 1")
        }
        let saveStatus = app.staticTexts["saveStatus"]
        snapshot("g2-done (\(saveStatus.exists ? saveStatus.label : "no status"))")
        XCTAssertTrue(saved, "GIF not saved: \(saveStatus.exists ? saveStatus.label : "no status")")
    }

    // MARK: - Helpers

    /// Taps through permission prompts (camera control, photo library, local network…).
    private func acceptSystemAlerts() {
        for container in [springboard, app] {
            let alert = container.alerts.firstMatch
            guard alert.exists else { continue }
            for title in ["Allow", "OK", "Allow Full Access", "Continue", "Allow While Using App"] {
                let button = alert.buttons[title]
                if button.exists {
                    snapshot("alert-\(alert.label)")
                    button.tap()
                    return
                }
            }
        }
    }

    private func waitFor(timeout: TimeInterval, _ what: String, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return condition()
    }

    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
