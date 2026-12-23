import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// The Logo lab's backdrops. Serialized: the Protected Event test
/// shares `SealedMediaCache.shared` with the other suites' Protected Events.
@Suite(.serialized)
@MainActor
struct LogoBackdropsTests {
    static func makeStore(root: URL? = nil) -> EventStore {
        EventStore(rootURL: root ?? TestPaths.privateTemporary.appendingPathComponent("LogoBackdrops-\(UUID())"),
                   defaults: UserDefaults(suiteName: "LogoBackdrops-\(UUID())")!)
    }

    static func longEdge(_ image: CGImage) -> Int { max(image.width, image.height) }

    // MARK: Combining sources

    @Test func sourcesCombineInOrderAndDeduplicate() async throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        _ = try await OriginalShotCatalogTests.session(store, shots: 2)
        let backdrops = LogoBackdrops(store: store)
        let photo = try OriginalShotsTests.jpeg(width: 2400, height: 1600)

        let first = try await backdrops.addFromPhotos(photo)
        // The same photo again, and as a test shot: still one backdrop.
        let again = try await backdrops.addFromPhotos(photo)
        let asTestShot = try await backdrops.addVenueTestShot(photo)
        #expect(again.id == first.id)
        #expect(asTestShot.id == first.id)
        #expect(backdrops.kept().map(\.id) == [first.id])

        let all = await backdrops.all()
        #expect(Set(all.map(\.id)).count == all.count)
        let kinds = all.map { backdrop -> String in
            switch backdrop.source {
            case .eventShot: "shot"
            case .fromPhotos, .venueTestShot: "kept"
            case .sample: "sample"
            }
        }
        #expect(kinds == ["shot", "shot", "kept"] + Array(repeating: "sample", count: LogoBackdropSample.allCases.count))

        // Combining repeats keeps the first of each.
        let combined = LogoBackdrops.combine(all, Array(all.prefix(3)), LogoBackdrops.samples)
        #expect(combined.map(\.id) == all.map(\.id))
    }

    @Test func anEventWithNoShotsOffersTheSamples() async throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let all = await LogoBackdrops(store: store).all()
        #expect(all.map(\.name) == ["Dark bookcase", "White outfit", "Bright window", "Busy pattern", "Black outfit", "Grey wall"])
        #expect(all.allSatisfy { $0.image.width == 1200 && $0.image.height == 800 && !$0.isRemovable })
    }

    @Test func eventShotsAreTheLatestFewDownscaled() async throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let older = try await OriginalShotCatalogTests.session(store, shots: 3)
        let newer = try await OriginalShotCatalogTests.session(store, shots: 3)
        let shots = await LogoBackdrops(store: store).eventShots(limit: 4)
        let expected = store.originals(for: newer) + store.originals(for: older).prefix(1)
        #expect(shots.map(\.source) == expected.map { LogoBackdrop.Source.eventShot($0.id) })
        #expect(shots.allSatisfy { Self.longEdge($0.image) <= LogoBackdrops.maxPixel })
    }

    // MARK: Samples

    @Test func samplesAreTheHardCasesTheyClaimToBe() throws {
        func meanLuminance(_ image: CGImage) throws -> Double {
            let w = 60, h = 40
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            let context = try #require(CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                 space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            var total = 0.0
            for i in stride(from: 0, to: pixels.count, by: 4) {
                total += 0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1]) + 0.0722 * Double(pixels[i + 2])
            }
            return total / Double(w * h) / 255
        }
        let luminance = try Dictionary(uniqueKeysWithValues: LogoBackdropSample.allCases.map { sample in
            (sample, try meanLuminance(try #require(sample.image())))
        })
        #expect(luminance[.darkBookcase]! < 0.2)
        #expect(luminance[.blackOutfit]! < 0.25)
        #expect(luminance[.whiteOutfit]! > 0.75)
        #expect(luminance[.brightWindow]! > 0.65)
        #expect((0.4...0.6).contains(luminance[.greyWall]!))
        // Drawn from fixed seeds: every booth gets the same pixels.
        let a = try #require(LogoBackdropSample.busyPattern.image()?.dataProvider?.data as Data?)
        let b = try #require(LogoBackdropSample.busyPattern.image()?.dataProvider?.data as Data?)
        #expect(a == b)
    }

    // MARK: Kept with the Event

    @Test func pickedAndTestShotBackdropsPersistWithTheEventAndGoWithIt() async throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let backdrops = LogoBackdrops(store: store)
        let picked = try await backdrops.addFromPhotos(try OriginalShotsTests.jpeg(width: 3000, height: 2000))
        let venue = try await backdrops.addVenueTestShot(try OriginalShotsTests.jpeg(width: 800, height: 1200))
        #expect(picked.name == "From Photos" && picked.isRemovable)
        #expect(venue.name == "Venue test shot" && venue.isRemovable)
        #expect(Self.longEdge(picked.image) == LogoBackdrops.maxPixel)

        // A relaunch finds them in the Event's folder.
        let event = store.event
        let relaunched = Self.makeStore(root: store.rootURL)
        relaunched.switchToEvent(id: event.id)
        let kept = LogoBackdrops(store: relaunched).kept()
        #expect(Set(kept.map(\.id)) == [picked.id, venue.id])
        #expect(kept.first { $0.id == venue.id }?.source == .venueTestShot)
        #expect(relaunched.logoBackdropsDirectory.path.hasPrefix(relaunched.directory(forEvent: event.id).path))

        // Removable one at a time; samples aren't.
        try LogoBackdrops(store: relaunched).remove(venue)
        #expect(LogoBackdrops(store: relaunched).kept().map(\.id) == [picked.id])
        #expect(throws: LogoBackdropError.notRemovable) { try LogoBackdrops(store: relaunched).remove(LogoBackdrops.samples[0]) }

        // Another Event has its own; deleting the Event deletes them.
        relaunched.startNewEvent(named: "Next")
        #expect(LogoBackdrops(store: relaunched).kept().isEmpty)
        let folder = relaunched.directory(forEvent: event.id).appendingPathComponent(EventStore.logoBackdropsFolder)
        #expect(FileManager.default.fileExists(atPath: folder.path))
        relaunched.deleteEvent(id: event.id)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func anUnreadablePhotoIsRefused() async throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        await #expect(throws: LogoBackdropError.unreadableImage) {
            try await LogoBackdrops(store: store).addFromPhotos(Data("not a photo".utf8))
        }
        #expect(!FileManager.default.fileExists(atPath: store.logoBackdropsDirectory.path))
    }

    // MARK: Protected Events

    @Test func aProtectedEventsShotsAreUsedOnlyWhileUnlockedAndNeverWritten() async throws {
        let (h, _) = try await ProtectedEventTests.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        _ = try #require(await OriginalShotsTests.runPhoto(h))
        let backdrops = LogoBackdrops(store: h.store)

        #expect(await backdrops.eventShots().isEmpty)
        #expect(await backdrops.all().allSatisfy { if case .sample = $0.source { true } else { false } })

        try await h.store.unlock(password: ProtectedEventTests.password)
        let shots = await backdrops.eventShots()
        #expect(!shots.isEmpty)
        #expect(shots.allSatisfy { Self.longEdge($0.image) <= LogoBackdrops.maxPixel })
        // Nothing of theirs lands in the Event's folder.
        #expect(!FileManager.default.fileExists(atPath: h.store.logoBackdropsDirectory.path))

        h.store.lock()
        #expect(await backdrops.eventShots().isEmpty)
        let leaks = ProtectedEventTests.plainMedia(in: [h.store.rootURL], allowing: { _ in false })
        #expect(leaks.isEmpty, "Plain media left behind: \(leaks)")
    }

    // MARK: Venue test shot

    @Test func aVenueTestShotUsesTheBoothCameraAndIsKept() async throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let clock = TestClock()
        // The simulator's booth camera.
        let camera = FakeMainCamera(clock: clock)
        camera.shotSize = CGSize(width: 1800, height: 1200)
        camera.rendersInBackground = false
        camera.shotDelay = .milliseconds(900)
        let defaults = UserDefaults(suiteName: "LogoBackdrops-\(UUID())")!
        let venue = VenueTestShot(camera: camera, clock: clock, defaults: defaults)
        let backdrops = LogoBackdrops(store: store)

        let task = Task { try await venue.take(into: backdrops) }
        #expect(await clock.advance(until: { venue.test.phase == .done }, limit: .seconds(10)))
        let backdrop = try #require(try await task.value)
        #expect(camera.shotStartTimes.count == 1)
        #expect(backdrop.source == .venueTestShot)
        #expect(Self.longEdge(backdrop.image) == LogoBackdrops.maxPixel)
        #expect(backdrops.kept().map(\.id) == [backdrop.id])
    }

    @Test func aFailedVenueTestShotKeepsNothing() async throws {
        let store = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let clock = TestClock()
        let camera = FakeMainCamera(clock: clock)
        camera.shotSize = CGSize(width: 60, height: 40)
        camera.rendersInBackground = false
        camera.failNextShot = true
        let venue = VenueTestShot(camera: camera, clock: clock, defaults: UserDefaults(suiteName: "LogoBackdrops-\(UUID())")!)
        let backdrops = LogoBackdrops(store: store)

        let task = Task { try await venue.take(into: backdrops) }
        #expect(await clock.advance(until: { venue.test.phase == .failed }, limit: .seconds(10)))
        await #expect(throws: VenueTestShot.Failure.shotFailed) { try await task.value }
        #expect(backdrops.kept().isEmpty)
    }
}
