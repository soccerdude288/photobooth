import Foundation
import Testing
@testable import PhotoboothPOC

private final class FakeRotationConnection: FrontRotationConnection {
    var videoRotationAngle: CGFloat = 0
    var isVideoMirroringSupported = true
    var automaticallyAdjustsVideoMirroring = true
    var isVideoMirrored = true
    var supportedAngles: Set<CGFloat> = [0, 180]

    func isVideoRotationAngleSupported(_ angle: CGFloat) -> Bool { supportedAngles.contains(angle) }
}

@MainActor
struct SwitchingMainCameraTests {
    @Test func frontCaptureUsesEitherLandscapeAngleWithoutMirroring() {
        let connection = FakeRotationConnection()
        FrontCameraRotation.capture(connection, angle: 0)
        #expect(connection.videoRotationAngle == 0)
        #expect(!connection.isVideoMirrored)
        connection.isVideoMirrored = true
        FrontCameraRotation.capture(connection, angle: 180)
        #expect(connection.videoRotationAngle == 180)
        #expect(!connection.automaticallyAdjustsVideoMirroring)
        #expect(!connection.isVideoMirrored)
    }

    @Test func frontCaptureKeepsTheAngleWhenTheCoordinatorHasNoneOrItIsUnsupported() {
        let connection = FakeRotationConnection()
        connection.videoRotationAngle = 180
        FrontCameraRotation.capture(connection, angle: nil)
        #expect(connection.videoRotationAngle == 180)
        FrontCameraRotation.capture(connection, angle: 90)
        #expect(connection.videoRotationAngle == 180)
    }

    @Test func frontCaptureLeavesMirroringAloneWhereUnsupported() {
        let connection = FakeRotationConnection()
        connection.isVideoMirroringSupported = false
        FrontCameraRotation.capture(connection, angle: 0)
        #expect(connection.automaticallyAdjustsVideoMirroring)
    }

    @MainActor private struct Rig {
        let clock = TestClock()
        let sony = FakeMainCamera()
        let front = FakeFallbackCamera()
        let defaults: UserDefaults
        let camera: SwitchingMainCamera

        init(suite: String = "SwitchingMainCameraTests-\(UUID().uuidString)") {
            defaults = UserDefaults(suiteName: suite)!
            camera = SwitchingMainCamera(primary: sony, fallback: front, fallbackAfter: .seconds(60), firstFallbackAfter: .seconds(60), clock: clock, defaults: defaults)
        }

        /// A second camera over the same saved mode, as after a relaunch.
        func relaunched() -> SwitchingMainCamera {
            SwitchingMainCamera(primary: FakeMainCamera(), fallback: FakeFallbackCamera(), clock: clock, defaults: defaults)
        }
    }

    @Test func forwardsToTheMainCameraWhileItIsConnected() async {
        let rig = Rig()
        await rig.camera.evaluate()
        #expect(rig.camera.connection == .connected)
        #expect(rig.camera.isFallbackCamera == false)
        #expect(rig.camera.displayName == "ILCE-7M3")
        #expect(rig.front.activations == 0)
    }

    @Test func guestbookReleasesAndRestoresTheFrontCamera() async {
        let rig = Rig()
        await rig.camera.setMode(.ipadCamera)
        #expect(rig.front.connection == .connected)
        await rig.camera.reserveFrontCamera()
        #expect(rig.front.connection == .gone)
        let activations = rig.front.activations
        await rig.camera.evaluate()
        #expect(rig.front.activations == activations)
        await rig.camera.releaseFrontCamera()
        #expect(rig.front.connection == .connected)
        #expect(rig.camera.isFallbackCamera)
    }

    @Test func guestbookLeavesAnIdleFallbackOff() async {
        let rig = Rig()
        await rig.camera.evaluate()
        await rig.camera.reserveFrontCamera()
        await rig.camera.releaseFrontCamera()
        #expect(rig.front.activations == 0)
        #expect(rig.camera.connection == .connected)
    }

    /// While the Guestbook has the front camera, a dropped Main Camera doesn't start the fallback.
    @Test func noFallbackWhileTheGuestbookHasTheFrontCamera() async {
        let rig = Rig()
        await rig.camera.evaluate()
        await rig.camera.reserveFrontCamera()
        rig.sony.simulateDrop()
        await rig.camera.evaluate()
        await rig.clock.advance(by: .seconds(90))
        await rig.camera.evaluate()
        #expect(rig.front.activations == 0)
        #expect(!rig.camera.isFallbackActive)
        await rig.camera.releaseFrontCamera()
        await rig.camera.evaluate()
        await rig.clock.advance(by: .seconds(61))
        await rig.camera.evaluate()
        #expect(rig.camera.isFallbackActive)
    }

    @Test func fallbackTakesOverOnlyAfterSixtySecondsGone() async {
        let rig = Rig()
        rig.sony.simulateDrop()
        await rig.camera.evaluate()
        #expect(rig.camera.connection == .gone)
        await rig.clock.advance(by: .seconds(59))
        await rig.camera.evaluate()
        #expect(rig.camera.isFallbackActive == false)
        #expect(rig.camera.connection == .gone)
        await rig.clock.advance(by: .seconds(1))
        await rig.camera.evaluate()
        #expect(rig.camera.isFallbackActive)
        #expect(rig.camera.connection == .connected)
        #expect(rig.camera.isFallbackCamera)
    }

    /// Launch gives the Main Camera three seconds, on both iPhone and iPad.
    @Test func aMainCameraThatNeverConnectedHandsOverAtThreeSecondsInAuto() async {
        let clock = TestClock(), sony = FakeMainCamera(), front = FakeFallbackCamera()
        let defaults = UserDefaults(suiteName: "SwitchingLaunch-\(UUID().uuidString)")!
        let camera = SwitchingMainCamera(primary: sony, fallback: front, clock: clock, defaults: defaults)
        sony.simulateDrop()
        await camera.evaluate()
        await clock.advance(by: .milliseconds(2999))
        await camera.evaluate()
        #expect(!camera.isFallbackActive)
        await clock.advance(by: .milliseconds(1))
        await camera.evaluate()
        #expect(camera.isFallbackCamera)
        #expect(camera.mode == .auto)
        #expect(!camera.isFallbackForced)
        let relaunched = SwitchingMainCamera(primary: sony, fallback: front, defaults: defaults)
        #expect(relaunched.mode == .auto)
    }

    @Test func aMainCameraReadyDuringLaunchStaysInUseAndLaterGetsTheFullMinute() async {
        let clock = TestClock(), sony = FakeMainCamera(), front = FakeFallbackCamera()
        let camera = SwitchingMainCamera(primary: sony, fallback: front, clock: clock,
                                         defaults: UserDefaults(suiteName: "SwitchingReady-\(UUID().uuidString)")!)
        sony.simulateDrop()
        await camera.evaluate()
        await clock.advance(by: .seconds(2))
        sony.simulateReconnect()
        await camera.evaluate()
        await clock.advance(by: .seconds(2))
        await camera.evaluate()
        #expect(camera.connection == .connected)
        #expect(front.activations == 0)

        sony.simulateDrop()
        await camera.evaluate()
        await clock.advance(by: .seconds(59))
        await camera.evaluate()
        #expect(!camera.isFallbackActive)
        await clock.advance(by: .seconds(1))
        await camera.evaluate()
        #expect(camera.isFallbackCamera)
    }

    @Test func aLateMainCameraHandsBackOnlyOnAttract() async {
        let clock = TestClock(), sony = FakeMainCamera(), front = FakeFallbackCamera()
        let camera = SwitchingMainCamera(primary: sony, fallback: front, clock: clock,
                                         defaults: UserDefaults(suiteName: "SwitchingLate-\(UUID().uuidString)")!)
        var onAttract = true
        camera.isSessionRunning = { !onAttract }
        sony.simulateDrop()
        await camera.evaluate()
        await clock.advance(by: .seconds(3))
        await camera.evaluate()
        #expect(camera.isFallbackCamera)
        onAttract = false
        sony.simulateReconnect()
        await camera.evaluate()
        #expect(camera.isFallbackCamera)
        onAttract = true
        await camera.evaluate()
        #expect(!camera.isFallbackActive)
        #expect(camera.connection == .connected)
    }

    @Test func mainCameraModeGetsNoFallbackAfterTheLaunchCheck() async {
        let clock = TestClock(), sony = FakeMainCamera(), front = FakeFallbackCamera()
        let defaults = UserDefaults(suiteName: "SwitchingLaunchMain-\(UUID().uuidString)")!
        defaults.set(CameraMode.mainCamera.rawValue, forKey: SwitchingMainCamera.modeKey)
        let camera = SwitchingMainCamera(primary: sony, fallback: front, clock: clock, defaults: defaults)
        sony.simulateDrop()
        await camera.evaluate()
        await clock.advance(by: .seconds(10))
        await camera.evaluate()
        #expect(front.activations == 0)
        #expect(camera.connection == .gone)
    }

    // MARK: - Launch splash

    @Test func theSplashLiftsAtOnceWhenTheMainCameraIsReady() async {
        let camera = SwitchingMainCamera(primary: FakeMainCamera(), fallback: FakeFallbackCamera(), clock: TestClock(),
                                         defaults: UserDefaults(suiteName: "SplashReady-\(UUID().uuidString)")!)
        #expect(LaunchSplash.isDone(camera: camera, elapsed: .zero))
    }

    @Test func theSplashLiftsWhenTheFallbackTakesOver() async {
        let clock = TestClock(), sony = FakeMainCamera()
        let camera = SwitchingMainCamera(primary: sony, fallback: FakeFallbackCamera(), clock: clock,
                                         defaults: UserDefaults(suiteName: "SplashFallback-\(UUID().uuidString)")!)
        sony.simulateDrop()
        await camera.evaluate()
        #expect(!LaunchSplash.isDone(camera: camera, elapsed: .seconds(2)))
        await clock.advance(by: SwitchingMainCamera.launchCheck)
        await camera.evaluate()
        #expect(LaunchSplash.isDone(camera: camera, elapsed: SwitchingMainCamera.launchCheck))
    }

    /// With no fallback coming ("Main Camera" mode), time alone lifts it, at about three seconds.
    @Test func theSplashNeverOutlastsItsLimit() async {
        let sony = FakeMainCamera()
        let defaults = UserDefaults(suiteName: "SplashLimit-\(UUID().uuidString)")!
        defaults.set(CameraMode.mainCamera.rawValue, forKey: SwitchingMainCamera.modeKey)
        let camera = SwitchingMainCamera(primary: sony, fallback: FakeFallbackCamera(), clock: TestClock(), defaults: defaults)
        sony.simulateDrop()
        await camera.evaluate()
        #expect(!LaunchSplash.isDone(camera: camera, elapsed: .seconds(3)))
        #expect(LaunchSplash.isDone(camera: camera, elapsed: LaunchSplash.limit))
        #expect(LaunchSplash.limit <= .milliseconds(3500))
        #expect(LaunchSplash.isDone(camera: nil, elapsed: .zero), "no camera to wait for")
    }

    /// Once the Sony has been seen, a drop gets the full minute to come back, as on the booth.
    @Test func aMainCameraThatWasConnectedGetsTheFullWait() async {
        let clock = TestClock(), sony = FakeMainCamera(), front = FakeFallbackCamera()
        let camera = SwitchingMainCamera(primary: sony, fallback: front, fallbackAfter: .seconds(60), firstFallbackAfter: .seconds(5),
                                         clock: clock, defaults: UserDefaults(suiteName: "SwitchingFirst-\(UUID().uuidString)")!)
        await camera.evaluate()
        sony.simulateDrop()
        await camera.evaluate()
        await clock.advance(by: .seconds(30))
        await camera.evaluate()
        #expect(camera.isFallbackActive == false)
    }

    @Test func aFallbackThatErrorsIsRestarted() async {
        let rig = Rig()
        rig.sony.simulateDrop()
        await rig.camera.evaluate()
        await rig.clock.advance(by: .seconds(60))
        await rig.camera.evaluate()
        rig.front.simulateError()
        await rig.camera.evaluate()
        #expect(rig.camera.connection == .gone, "waits before restarting")
        await rig.clock.advance(by: .seconds(5))
        await rig.camera.evaluate()
        #expect(rig.camera.connection == .connected)
        #expect(rig.camera.isFallbackCamera)
    }

    @Test func anInterruptedFallbackWaitsForTheInterruptionToEnd() async {
        let rig = Rig()
        await rig.camera.setMode(.ipadCamera)
        rig.front.simulateInterruption()
        await rig.clock.advance(by: .seconds(30))
        await rig.camera.evaluate()
        #expect(rig.camera.connection == .gone)
        #expect(rig.camera.isFallbackActive)
        rig.front.simulateInterruptionEnded()
        #expect(rig.camera.connection == .connected)
    }

    @Test func aBriefReconnectRestartsTheSixtySeconds() async {
        let rig = Rig()
        rig.sony.simulateDrop()
        await rig.camera.evaluate()
        await rig.clock.advance(by: .seconds(50))
        rig.sony.simulateReconnect()
        await rig.camera.evaluate()
        rig.sony.simulateDrop()
        await rig.camera.evaluate()
        await rig.clock.advance(by: .seconds(30))
        await rig.camera.evaluate()
        #expect(rig.camera.isFallbackActive == false)
    }

    @Test func shotsComeFromTheFallbackWhileItIsActive() async throws {
        let rig = Rig()
        rig.front.shotSize = CGSize(width: 60, height: 40)
        rig.sony.simulateDrop()
        await rig.camera.evaluate()
        await rig.clock.advance(by: .seconds(60))
        await rig.camera.evaluate()
        _ = try await rig.camera.takeShot()
        #expect(rig.front.shotsTaken == 1)
        #expect(rig.sony.shotsTaken == 0)
    }

    @Test func switchesBackWhenIdleButNotMidSession() async {
        let rig = Rig()
        var sessionRunning = true
        rig.camera.isSessionRunning = { sessionRunning }
        rig.sony.simulateDrop()
        await rig.camera.evaluate()
        await rig.clock.advance(by: .seconds(60))
        await rig.camera.evaluate()
        #expect(rig.camera.isFallbackActive)

        rig.sony.simulateReconnect()
        await rig.camera.evaluate()
        #expect(rig.camera.isFallbackActive, "stays on the iPad camera during a Session")
        #expect(rig.camera.isFallbackCamera)

        sessionRunning = false
        await rig.camera.evaluate()
        #expect(rig.camera.isFallbackActive == false)
        #expect(rig.camera.isFallbackCamera == false)
        #expect(rig.front.connection == .gone, "front camera session is stopped")
        #expect(rig.camera.connection == .connected)
    }

    @Test func staysOnFallbackWhileTheMainCameraIsStillGone() async {
        let rig = Rig()
        rig.sony.simulateDrop()
        await rig.camera.evaluate()
        await rig.clock.advance(by: .seconds(60))
        await rig.camera.evaluate()
        await rig.clock.advance(by: .seconds(600))
        await rig.camera.evaluate()
        #expect(rig.camera.isFallbackActive)
        #expect(rig.front.activations == 1)
    }

    @Test func noFrontCameraMeansNoCameraNotAFallback() async {
        let rig = Rig()
        rig.front.isAvailable = false
        rig.sony.simulateDrop()
        await rig.camera.evaluate()
        await rig.clock.advance(by: .seconds(60))
        await rig.camera.evaluate()
        #expect(rig.camera.connection == .gone)
        #expect(rig.camera.isFallbackCamera == false)
    }

    @Test func monitorSwitchesOnItsOwn() async {
        let rig = Rig()
        rig.sony.simulateDrop()
        rig.camera.start()
        let switched = await rig.clock.advance(until: { rig.camera.isFallbackCamera }, step: .seconds(1), limit: .seconds(90))
        #expect(switched)
        #expect(rig.clock.elapsed >= .seconds(60))
        rig.sony.simulateReconnect()
        let back = await rig.clock.advance(until: { !rig.camera.isFallbackActive }, step: .seconds(1), limit: .seconds(10))
        #expect(back)
    }

    @Test func statusIsYellowOnFallbackAndRedWithoutAnyCamera() {
        var health = DeviceHealth(takenAt: Date(), camera: .connected, fallbackCameraInUse: true)
        #expect(StatusRules.level(for: health) == .yellow)
        health.camera = .gone
        health.fallbackCameraInUse = false
        #expect(StatusRules.level(for: health) == .red)
    }

    // MARK: - Camera mode

    @Test func autoIsTheDefault() {
        let rig = Rig()
        #expect(rig.camera.mode == .auto)
        #expect(rig.camera.isModePending == false)
    }

    @Test func iPadModeSwitchesNowEvenWithTheMainCameraFine() async {
        let rig = Rig()
        await rig.camera.setMode(.ipadCamera)
        #expect(rig.camera.isFallbackCamera)
        #expect(rig.camera.isFallbackForced)
        #expect(rig.sony.connection == .connected)
        _ = try? await rig.camera.takeShot()
        #expect(rig.front.shotsTaken == 1)
        #expect(rig.sony.shotsTaken == 0)
        // The Main Camera coming back (or staying) never pulls it back while forced.
        await rig.clock.advance(by: .seconds(300))
        await rig.camera.evaluate()
        #expect(rig.camera.isFallbackCamera)
        #expect(rig.front.activations == 1)
    }

    @Test func mainCameraModeNeverUsesTheiPadCamera() async {
        let rig = Rig()
        await rig.camera.setMode(.mainCamera)
        rig.sony.simulateDrop()
        await rig.camera.evaluate()
        await rig.clock.advance(by: .seconds(600))
        await rig.camera.evaluate()
        #expect(rig.camera.isFallbackActive == false)
        #expect(rig.camera.connection == .gone)
        #expect(rig.front.activations == 0)
    }

    @Test func mainCameraModeReturnsFromTheiPadCameraEvenWithTheSonyGone() async {
        let rig = Rig()
        rig.sony.simulateDrop()
        await rig.camera.evaluate()
        await rig.clock.advance(by: .seconds(60))
        await rig.camera.evaluate()
        #expect(rig.camera.isFallbackCamera)
        await rig.camera.setMode(.mainCamera)
        #expect(rig.camera.isFallbackActive == false)
        #expect(rig.front.connection == .gone)
        #expect(rig.camera.connection == .gone)
    }

    @Test func switchingBackToAutoHandsBackToTheMainCamera() async {
        let rig = Rig()
        await rig.camera.setMode(.ipadCamera)
        await rig.camera.setMode(.auto)
        #expect(rig.camera.isFallbackActive == false)
        #expect(rig.camera.connection == .connected)
        #expect(rig.front.connection == .gone)
    }

    @Test func aModeChangeWaitsForTheSessionToEnd() async {
        let rig = Rig()
        var sessionRunning = true
        rig.camera.isSessionRunning = { sessionRunning }
        await rig.camera.setMode(.ipadCamera)
        #expect(rig.camera.mode == .ipadCamera)
        #expect(rig.camera.isModePending)
        #expect(rig.camera.isFallbackActive == false, "never switches mid-Session")
        #expect(rig.front.activations == 0)

        sessionRunning = false
        await rig.camera.evaluate()
        #expect(rig.camera.isModePending == false)
        #expect(rig.camera.isFallbackCamera)
    }

    @Test func leavingiPadModeMidSessionWaitsToo() async {
        let rig = Rig()
        await rig.camera.setMode(.ipadCamera)
        var sessionRunning = true
        rig.camera.isSessionRunning = { sessionRunning }
        await rig.camera.setMode(.mainCamera)
        #expect(rig.camera.isFallbackCamera, "keeps the iPad camera for the running Session")
        #expect(rig.camera.isModePending)
        sessionRunning = false
        await rig.camera.evaluate()
        #expect(rig.camera.isFallbackActive == false)
        #expect(rig.camera.isModePending == false)
    }

    @Test func theModeSurvivesARelaunch() async {
        let rig = Rig()
        await rig.camera.setMode(.ipadCamera)
        let relaunched = rig.relaunched()
        #expect(relaunched.mode == .ipadCamera)
        #expect(relaunched.isModePending == false)
        await relaunched.evaluate()
        #expect(relaunched.isFallbackCamera)
        await relaunched.setMode(.mainCamera)
        #expect(rig.relaunched().mode == .mainCamera)
    }

    @Test func aForcediPadCameraIsYellowWithItsOwnMessage() {
        let health = DeviceHealth(takenAt: Date(), camera: .connected, fallbackCameraInUse: true, fallbackCameraForced: true)
        #expect(StatusRules.level(for: health) == .yellow)
        #expect(StatusRules.reasons(for: health).first?.message.contains("Front camera") == true)
    }
}
