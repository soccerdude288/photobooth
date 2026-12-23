import XCTest

/// Every UI test launches the app through these, so every launch is in the test sandbox
/// (`-testSandbox`, `KioskLaunch.storage`): on the booth iPad a test run never reads or writes the
/// booth's Events, Print Queue, settings, Keychain items or Photos library.
///
/// Every launch also gets fake devices (`-fakeDevices`), as a simulator always has, so a run on the
/// booth iPad never reaches for the Sony, the Capture Card or the printer. Only the hardware test
/// (`CameraFlowUITests`) passes `realDevices`.
extension XCUIApplication {
    static let testSandboxArgument = "-testSandbox"
    static let fakeDevicesArgument = "-fakeDevices"

    /// Which way up the booth stands (`BoothOrientation`). Suites were written for a landscape booth, so
    /// launches get that unless they ask for another (`PortraitBoothUITests`).
    static let orientationArgument = "-orientation"

    /// The app, to launch in the test sandbox with `arguments`.
    static func booth(_ arguments: [String] = [], realDevices: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.setBoothArguments(arguments, realDevices: realDevices)
        return app
    }

    /// Replaces the launch arguments with the test sandbox, fake devices (unless `realDevices`) and `arguments`.
    func setBoothArguments(_ arguments: [String], realDevices: Bool = false) {
        let added = [Self.testSandboxArgument] + (realDevices ? [] : [Self.fakeDevicesArgument])
        let own = [Self.testSandboxArgument, Self.fakeDevicesArgument]
        let orientation = arguments.contains(Self.orientationArgument) ? [] : [Self.orientationArgument, "landscape"]
        launchArguments = added + orientation + arguments.filter { !own.contains($0) }
    }
}
