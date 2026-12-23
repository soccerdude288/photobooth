import Testing
import XCTest

/// Canaries for the `SimulatorOnly` skip (`TestSupport/SimulatorOnly.swift`): each runs only in a
/// simulator and fails if it ever runs on a device, so a device run shows both forms skipping with
/// their reason (or fails if the skip stopped working).
struct SimulatorOnlyTests {
    @Test(.simulatorOnly("canary: proves the Swift Testing form skips on a device"))
    func theSwiftTestingFormRunsOnlyInASimulator() {
        #expect(SimulatorOnly.isSimulator, "a SimulatorOnly test ran on a device")
    }
}

final class SimulatorOnlyXCTests: XCTestCase {
    func testTheXCTestFormRunsOnlyInASimulator() throws {
        try SimulatorOnly.skipOnDevice("canary: proves the XCTest form skips on a device")
        XCTAssertTrue(SimulatorOnly.isSimulator, "a SimulatorOnly test ran on a device")
    }
}
