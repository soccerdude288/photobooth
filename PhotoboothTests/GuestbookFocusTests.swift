import AVFoundation
import Foundation
import Testing
@testable import PhotoboothPOC

/// Guestbook Messages hold the Main Camera's half-press through the recording (`guestbook-focus` 01).
/// Operator Mode reaches the flow through `KioskRouter` → `flow.cancelSession()`, so the cancel tests
/// cover it. The fake camera records `prepareShot()` (true) and `cancelPreparedShot()` (false) in order;
/// these tests stamp each call with the manual clock.
@MainActor
struct GuestbookFocusTests {
    /// When each press (true) and release (false) happened, polled every 250 ms.
    struct Calls {
        var all: [(at: Duration, press: Bool)] = []
        var seen = 0
        /// Presses and releases must alternate, starting with a press.
        var alternates: Bool { all.enumerated().allSatisfy { $0.element.press == ($0.offset % 2 == 0) } }
        var presses: [Duration] { all.filter(\.press).map(\.at) }
        var releases: [Duration] { all.filter { !$0.press }.map(\.at) }
        /// Longest press → release.
        var longestHold: Duration {
            var longest = Duration.zero
            var pressedAt: Duration?
            for call in all {
                if call.press { pressedAt = call.at } else if let start = pressedAt { longest = max(longest, call.at - start); pressedAt = nil }
            }
            return longest
        }
    }

    private func step(_ h: FlowHarness, _ calls: inout Calls, by duration: Duration = .milliseconds(250)) async {
        await h.clock.advance(by: duration)
        let now = h.camera.focusCalls
        for press in now[calls.seen...] { calls.all.append((h.clock.elapsed, press)) }
        calls.seen = now.count
    }

    private func close(_ a: Duration, _ b: Duration, within: Duration = .milliseconds(750)) -> Bool {
        (a > b ? a - b : b - a) <= within
    }

    @Test func aLongMessageHoldsFocusAndRepressesUnderTheHoldLimit() async {
        let h = FlowHarness()
        h.flow.startGuestbook()
        var calls = Calls()
        await h.clock.settle()
        calls.all = h.camera.focusCalls.map { (h.clock.elapsed, $0) }
        calls.seen = calls.all.count
        // Pressed at Get ready, before the first countdown digit has gone.
        #expect(calls.all.count == 1)
        #expect(h.flow.screen == .getReady(remaining: 3))
        for _ in 0..<(60 * 4) { await step(h, &calls) }
        #expect(calls.alternates)
        // Press, then a release+press near 15 s and 30 s, then the final release at the 30 s limit.
        #expect(calls.presses.count == 3)
        #expect(close(calls.presses[1], .seconds(15)))
        #expect(close(calls.presses[2], .seconds(30)))
        #expect(calls.releases.count == 3)
        #expect(close(calls.releases[2], .seconds(33.2), within: .seconds(1)))
        // Never held anywhere near CameraController's 20 s focusHoldLimit.
        #expect(calls.longestHold < .seconds(20))
        #expect(h.flow.currentGuestbookMessage?.duration == 30)
        #expect(h.camera.refocusCount == 0)
    }

    @Test func doneReleasesTheHalfPressBeforePlayback() async {
        let h = FlowHarness()
        h.flow.startGuestbook()
        var calls = Calls()
        var releasedBeforePlayback: Bool?
        for _ in 0..<(40 * 4) {
            await step(h, &calls)
            if h.flow.screen == .recording(elapsed: 4) { h.flow.finishRecording() }
            if h.flow.screen == .playback, releasedBeforePlayback == nil {
                releasedBeforePlayback = h.camera.focusCalls == [true, false]
            }
        }
        #expect(releasedBeforePlayback == true)
        #expect(h.camera.focusCalls == [true, false])
        #expect(h.flow.screen == .attract)
    }

    @Test func cancelDuringRecordingReleasesAtOnceAndNeverPressesAgain() async {
        let h = FlowHarness()
        h.flow.startGuestbook()
        var calls = Calls()
        for _ in 0..<(10 * 4) { await step(h, &calls) }
        #expect(h.flow.screen.name == GuestScreen.recording(elapsed: 0).name)
        #expect(h.camera.focusCalls == [true])
        // Operator Mode and the Remote both end the Session with cancelSession().
        h.flow.cancelSession()
        #expect(h.camera.focusCalls == [true, false])
        for _ in 0..<(40 * 4) { await step(h, &calls) }
        #expect(h.camera.focusCalls == [true, false])
    }

    @Test func cancelBetweenReleaseAndRepressStaysReleased() async {
        let h = FlowHarness()
        h.flow.startGuestbook()
        var calls = Calls()
        // The release at ~14.5 s, then 250 ms into the pause before the press.
        while h.camera.focusCalls.count < 2 { await step(h, &calls) }
        h.flow.cancelSession()
        for _ in 0..<(10 * 4) { await step(h, &calls) }
        // The cancel releases again (harmless on the camera, which ignores a release when nothing is held).
        #expect(h.camera.focusCalls == [true, false, false])
    }

    @Test func cancelDuringGetReadyReleasesTheHalfPress() async {
        let h = FlowHarness()
        h.flow.startGuestbook()
        await h.clock.advance(by: .seconds(1))
        #expect(h.camera.focusCalls == [true])
        h.flow.cancelSession()
        await h.clock.advance(by: .seconds(30))
        #expect(h.camera.focusCalls == [true, false])
    }

    @Test func aRecorderThatWontStartNeverTouchesFocus() async {
        let h = FlowHarness()
        h.recorder.failNextPrepare = true
        h.flow.startGuestbook()
        _ = await h.trace(for: .seconds(20))
        #expect(h.camera.focusCalls.isEmpty)
    }

    @Test func aFailedRecordingStartStillReleasesTheHalfPress() async {
        let h = FlowHarness()
        h.recorder.failNextStart = true
        h.flow.startGuestbook()
        _ = await h.trace(for: .seconds(20))
        #expect(h.camera.focusCalls == [true, false])
    }
}

/// The front camera asks for continuous autofocus (`guestbook-focus` 01).
@MainActor
struct FrontCameraFocusTests {
    private final class StandIn: FocusConfigurable {
        var focusMode: AVCaptureDevice.FocusMode = .locked
        var supported: Set<AVCaptureDevice.FocusMode> = [.locked, .autoFocus, .continuousAutoFocus]
        var isSmoothAutoFocusSupported = true
        var isSmoothAutoFocusEnabled = false
        var automaticallyAdjustsFaceDrivenAutoFocusEnabled = false
        var lockFails = false
        private(set) var locked = false
        private(set) var lockCount = 0
        func isFocusModeSupported(_ mode: AVCaptureDevice.FocusMode) -> Bool { supported.contains(mode) }
        func lockForConfiguration() throws {
            if lockFails { throw KioskError.recorderUnavailable }
            locked = true
            lockCount += 1
        }
        func unlockForConfiguration() { locked = false }
    }

    @Test func continuousAutoFocusWhenSupported() {
        let device = StandIn()
        #expect(ContinuousFocus.configure(device))
        #expect(device.focusMode == .continuousAutoFocus)
        #expect(device.isSmoothAutoFocusEnabled)
        #expect(device.automaticallyAdjustsFaceDrivenAutoFocusEnabled)
        #expect(!device.locked)
    }

    @Test func aDeviceWithoutContinuousFocusKeepsItsMode() {
        let device = StandIn()
        device.supported = [.locked, .autoFocus]
        device.focusMode = .autoFocus
        device.isSmoothAutoFocusSupported = false
        #expect(!ContinuousFocus.configure(device))
        #expect(device.focusMode == .autoFocus)
        #expect(!device.isSmoothAutoFocusEnabled)
        #expect(!device.locked)
    }

    @Test func aDeviceThatCantBeLockedIsLeftAlone() {
        let device = StandIn()
        device.lockFails = true
        #expect(!ContinuousFocus.configure(device))
        #expect(device.focusMode == .locked)
        #expect(!device.isSmoothAutoFocusEnabled)
    }
}
