import Foundation
import XCTest
@testable import PhotoboothPOC

/// The unit-test bundle's principal class (`NSPrincipalClass` in project.yml). The test host must be
/// launched with `-testSandbox` (the scheme passes it), and the booth's own data, everything outside
/// `TestSandbox/` (`BoothFootprint`), must stay as it was while the suite runs. Either failure
/// crashes the host with a message naming what changed: on the booth iPad a test must never write
/// the booth's Events, settings or Keychain items, and a quiet warning would be missed.
///
/// The footprint is checked every second while tests run, so the crash lands mid-run and the run
/// fails. Xcode ignores a crash after the last test has reported, so a write in the run's last
/// second is caught only by the final check, which still stops the host and prints what changed.
@objc(PhotoboothSandboxGuard)
final class SandboxGuard: NSObject, XCTestObservation {
    private let queue = DispatchQueue(label: "SandboxGuard")
    private var timer: DispatchSourceTimer?
    private var before: BoothFootprint?
    private var leftovers: Leftovers?

    override init() {
        super.init()
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    func testBundleWillStart(_ testBundle: Bundle) {
        guard KioskLaunch.testSandbox, KioskLaunch.storage.isSandbox else {
            fatalError("[SandboxGuard] The unit tests ran without -testSandbox: they could write the booth's data. "
                       + "Run them through the PhotoboothPOC scheme, which passes it to the test host.")
        }
        let before = BoothFootprint.take(of: .booth)
        self.before = before
        leftovers = Leftovers()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { Self.check(since: before) }
        timer.resume()
        self.timer = timer
        print("[SandboxGuard] watching the booth's data outside TestSandbox/")
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        timer?.cancel()
        guard let before else { return }
        queue.sync { Self.check(since: before) }
        print("[SandboxGuard] the booth's data is unchanged")
        leftovers?.clean()
    }

    /// The throwaway defaults suites (`EventStoreTests-<uuid>` and the like) and tmp roots the unit
    /// tests make outside the sandbox. They aren't the booth's data, but on the booth iPad a run would
    /// leave hundreds of plists in `Library/Preferences` and folders in tmp, so whatever appeared
    /// during the run is removed at its end. Never the booth's own domain, its named suites, its tmp
    /// folders, or anything that was there before the run.
    private struct Leftovers {
        let plists = Self.plistNames()
        let tmp = Self.tmpNames()

        static let keptTmp: Set<String> = ["Kiosk-Recovery", "RemoteDownloads", "SessionScratch", "Unlocked"]

        static func plistNames() -> Set<String> {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: BoothStorage.preferencesURL.path)) ?? []
            return Set(files.filter { $0.hasSuffix(".plist") }.map { String($0.dropLast(".plist".count)) })
        }

        static func tmpNames() -> Set<String> {
            Set((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? [])
        }

        func clean() {
            // The booth's domain and named suites (a change to those already stopped the run above).
            let kept = Set([Bundle.main.bundleIdentifier ?? "com.example.photobooth"] + BoothStorage.namedSuites)
            // cfprefsd writes a suite's plist (an empty one after removePersistentDomain) a moment
            // after the test that used it, so the files are removed (not the domains, which would
            // write them again) until none has appeared for a second.
            var suites = Set<String>(), quiet = 0, rounds = 0
            while quiet < 4, rounds < 40 {
                rounds += 1
                let new = Self.plistNames().subtracting(plists).filter { !kept.contains($0) && !$0.hasPrefix("com.apple") }
                for name in new {
                    try? FileManager.default.removeItem(at: BoothStorage.preferencesURL.appendingPathComponent("\(name).plist"))
                }
                quiet = new.isEmpty ? quiet + 1 : 0
                suites.formUnion(new)
                Thread.sleep(forTimeInterval: 0.25)
            }
            let roots = Self.tmpNames().subtracting(tmp).filter { name in
                !name.hasPrefix(".") && !name.hasPrefix("com.apple") && !Self.keptTmp.contains(name)
            }
            for name in roots {
                try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(name))
            }
            print("[SandboxGuard] removed \(suites.count) throwaway defaults suites and \(roots.count) tmp items the tests made")
        }
    }

    private static func check(since before: BoothFootprint) {
        let changes = BoothFootprint.take(of: .booth).changes(since: before)
        guard changes.isEmpty else {
            fatalError("[SandboxGuard] A unit test changed the booth's data outside TestSandbox/:\n"
                       + changes.joined(separator: "\n"))
        }
    }
}
