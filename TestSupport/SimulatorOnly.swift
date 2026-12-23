import Foundation
import XCTest
#if canImport(Testing)
import Testing
#endif

/// The one way to mark a test that can pass only in a simulator, or only on a device.
/// The test skips elsewhere with a reason starting
/// "SimulatorOnly:" or "DeviceOnly:". Mark a test this way instead of deleting it; say why in the reason.
///
/// - Swift Testing: `@Test(.simulatorOnly("reason"))` or `@Test(.deviceOnly("reason"))`.
/// - XCTest: `try SimulatorOnly.skipOnDevice("reason")` or `try SimulatorOnly.skipInSimulator("reason")`
///   at the top of the test.
///
/// Compiled into both test bundles (`TestSupport/` in project.yml).
enum SimulatorOnly {
    /// Starts the reason of a test skipped on a device.
    static let marker = "SimulatorOnly"
    /// Starts the reason of a test skipped in a simulator.
    static let deviceMarker = "DeviceOnly"
    /// `PHOTOBOOTH_REHEARSE_DEVICE=1` in the test process: a simulator run skips as a device run would.
    static let rehearseDeviceVariable = "PHOTOBOOTH_REHEARSE_DEVICE"

    /// In a simulator, unless rehearsing a device run.
    static var isSimulator: Bool {
        if ProcessInfo.processInfo.environment[rehearseDeviceVariable] == "1" { return false }
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    static func reason(_ reason: String) -> String { "\(marker): \(reason)" }
    static func deviceReason(_ reason: String) -> String { "\(deviceMarker): \(reason)" }

    /// XCTest: skips this test on a device; it can only pass in a simulator.
    static func skipOnDevice(_ reason: String) throws {
        if !isSimulator { throw XCTSkip(Self.reason(reason)) }
    }

    /// XCTest: skips this test in a simulator; it needs the device (and usually the kit).
    static func skipInSimulator(_ reason: String) throws {
        if isSimulator { throw XCTSkip(deviceReason(reason)) }
    }
}

#if canImport(Testing)
extension Trait where Self == ConditionTrait {
    /// Swift Testing: skips this test on a device; it can only pass in a simulator.
    static func simulatorOnly(_ reason: String) -> Self {
        .enabled(if: SimulatorOnly.isSimulator, Comment(rawValue: SimulatorOnly.reason(reason)))
    }

    /// Swift Testing: skips this test in a simulator; it needs the device.
    static func deviceOnly(_ reason: String) -> Self {
        .disabled(if: SimulatorOnly.isSimulator, Comment(rawValue: SimulatorOnly.deviceReason(reason)))
    }
}
#endif
