import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// Smart crop through a Photo Session, Review's Layout switch, Original Shots and collages.
/// The focus is set by the test, not Vision, so a simulator and a
/// device agree. Serialized: Protected Events share `SealedMediaCache.shared`.
@Suite(.serialized)
@MainActor
struct SmartCropFlowTests {
    /// Somebody at the far left of every Shot.
    static let focus = NormalisedRect(x: 0, y: 0.1, width: 0.2, height: 0.8)
    /// Three Shots in tall-ish slots (520 × 650), so a 3:2 Shot's crop has room to pan.
    static let layoutID = BuiltInLayouts.oliveTriptych.id

    static func harness(configure: (inout Event) -> Void = { _ in }) -> FlowHarness {
        let h = FlowHarness {
            $0.layoutID = layoutID
            $0.guestLayoutSwitch = true
            configure(&$0)
        }
        h.flow.shotFocus = { _ in focus }
        return h
    }

    /// The image's pixels, for comparing renders exactly.
    static func pixels(_ image: UIImage?) -> Data? {
        image?.cgImage?.dataProvider?.data as Data?
    }

    /// `layout` drawn the way the flow draws it, from the Session's Shots and `focuses`.
    static func render(_ h: FlowHarness, layout: Layout, shots: [Data], focuses: [NormalisedRect?]) -> UIImage {
        h.flow.compositeRecipe(for: layout, event: h.store.event)
            .render(shots: shots.compactMap { UIImage(data: $0) }, focuses: focuses)
    }

    @Test func aSessionsCompositeItsLayoutSwitchAndACollageOfItsOriginalShotsCropAlike() async throws {
        let h = Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.start(.collage)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        let layout = h.flow.currentLayout
        #expect(layout.id == Self.layoutID)
        #expect(h.flow.shots.count == 3)
        #expect(h.flow.shots.allSatisfy { $0.focus == Self.focus })
        let shots = h.flow.shots.map(\.imageData)
        let focused = Self.render(h, layout: layout, shots: shots, focuses: Array(repeating: Self.focus, count: 3))
        let centred = Self.render(h, layout: layout, shots: shots, focuses: [])
        let session = Self.pixels(h.flow.compositeImage)
        #expect(session == Self.pixels(focused))
        #expect(session != Self.pixels(centred), "the focus moved the crop")

        // Review's switch away and back re-renders the same crop.
        let other = try #require(h.flow.layoutChoices.first { $0.id != layout.id })
        h.flow.switchLayout(to: other)
        await h.clock.settle()
        #expect(h.flow.currentLayout.id == other.id)
        #expect(Self.pixels(h.flow.compositeImage) == Self.pixels(Self.render(h, layout: other, shots: shots,
                                                                              focuses: Array(repeating: Self.focus, count: 3))))
        h.flow.switchLayout(to: layout)
        await h.clock.settle()
        #expect(Self.pixels(h.flow.compositeImage) == session)

        // The Original Shots keep the focus, and a collage of them in the same Layout matches.
        let composite = try #require(h.flow.currentComposite)
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(30)))
        await h.flow.originalsSave?.value
        let originals = h.store.originals(for: composite)
        #expect(originals.count == 3)
        #expect(originals.allSatisfy { $0.focus == Self.focus })
        let builder = CollageBuilder(store: h.store, printQueue: h.queue, savePhoto: { _ in }, photosIndex: h.photosIndex)
        let collageShots = try originals.map { CollageShot($0, jpeg: try Data(contentsOf: $0.fileURL)) }
        let collage = try await builder.render(layout: layout, shots: collageShots)
        #expect(Self.pixels(collage.image) == session)
    }

    @Test func aFocusThatIsntReadyInTimeLeavesItsShotCentred() async throws {
        let h = Self.harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        // Saliency that never finishes: the Composite waits `focusWait` on the clock, then renders centred.
        h.flow.shotFocus = { _ in
            try? await Task.sleep(for: .seconds(3600))
            return Self.focus
        }
        h.flow.start(.collage)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        #expect(h.flow.shots.count == 3)
        #expect(h.flow.shots.allSatisfy { $0.focus == nil })
        let shots = h.flow.shots.map(\.imageData)
        #expect(Self.pixels(h.flow.compositeImage) == Self.pixels(Self.render(h, layout: h.flow.currentLayout, shots: shots, focuses: [])))
    }

    @Test func oldOriginalShotMetadataWithoutAFocusDecodesAndRendersCentred() throws {
        let original = OriginalShot(compositeID: UUID(), position: 1, takenAt: Date(timeIntervalSince1970: 1_800_000_000),
                                    cardFilename: "DSC00001.JPG", size: .large, fileURL: URL(fileURLWithPath: "/tmp/a.jpg"),
                                    focus: Self.focus)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        #expect(json["focus"] != nil)
        json["focus"] = nil
        let old = try JSONDecoder().decode(OriginalShot.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.focus == nil)
        #expect(old.id == original.id && old.cardFilename == "DSC00001.JPG")

        let jpeg = PartyScene.shotJPEG(size: CGSize(width: 300, height: 200), variant: 1)
        let shot = CollageShot(old, jpeg: jpeg)
        #expect(shot.focus == nil)
        let renderer = CompositeRenderer(), layout = BuiltInLayouts.oliveTriptych
        let image = try #require(UIImage(data: jpeg))
        let centred = renderer.render(shots: [image, image, image], layout: layout, overlay: nil)
        let fromOld = renderer.render(shots: [image, image, image], layout: layout, overlay: nil, focuses: [shot.focus, shot.focus, shot.focus])
        let focused = renderer.render(shots: [image, image, image], layout: layout, overlay: nil, focuses: [Self.focus, nil, nil])
        #expect(Self.pixels(fromOld) == Self.pixels(centred))
        #expect(Self.pixels(focused) != Self.pixels(centred))
    }

    @Test func aProtectedEventKeepsTheFocusSealed() async throws {
        let (h, _) = try await ProtectedEventTests.protectedHarness { $0.layoutID = Self.layoutID }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.shotFocus = { _ in Self.focus }
        let composite = try #require(await OriginalShotsTests.runPhoto(h))
        let folder = OriginalShotsTests.originalsFolder(h)
        let files = ProtectedEventTests.files(in: folder)
        #expect(files.count == 3)
        // Only sealed files: no plaintext metadata carries the focus.
        #expect(files.allSatisfy { $0.pathExtension == SealedFile.fileExtension })
        for file in files {
            let bytes = try Data(contentsOf: file)
            #expect(bytes.range(of: Data("\"focus\"".utf8)) == nil)
        }
        #expect(h.store.originals(for: composite).isEmpty)

        try await h.store.unlock(password: ProtectedEventTests.password)
        let originals = h.store.originals(for: composite)
        #expect(originals.count == 3)
        #expect(originals.allSatisfy { $0.focus == Self.focus })
    }

    // MARK: The Event's toggle

    @Test func newEventsHaveSmartCropOnAndOldOnesDecodeOff() throws {
        #expect(Event(name: "New").smartCrop)
        let old = #"{"id":"6A8F0B5E-0000-4000-8000-000000000005","name":"Old","layoutID":"heroAndTwo"}"#
        #expect(try !JSONDecoder().decode(Event.self, from: Data(old.utf8)).smartCrop)
        for value in [true, false] {
            var event = Event(name: "Round trip")
            event.smartCrop = value
            let decoded = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
            #expect(decoded.smartCrop == value)
            #expect(decoded == event)
        }
    }

    @Test func turnedOffTheSessionAndACollageAreCentredThoughTheFocusIsKept() async throws {
        let h = Self.harness { $0.smartCrop = false }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.start(.collage)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        let layout = h.flow.currentLayout
        #expect(h.flow.shots.allSatisfy { $0.focus == Self.focus })
        let shots = h.flow.shots.map(\.imageData)
        let centred = Self.render(h, layout: layout, shots: shots, focuses: [])
        let smart = CompositeRecipe(layout: layout, overlay: nil, caption: FooterCaption(eventName: h.store.event.name),
                                    images: h.store.layouts.images, logo: h.store.logoImage(for: .corner),
                                    paperLogo: h.store.logoImage(for: .paper), smartCrop: true)
            .render(shots: shots.compactMap { UIImage(data: $0) }, focuses: Array(repeating: Self.focus, count: 3))
        let session = Self.pixels(h.flow.compositeImage)
        #expect(session == Self.pixels(centred))
        #expect(session != Self.pixels(smart))

        // The Original Shots keep their focus (turning it back on uses it), but a collage is centred.
        let composite = try #require(h.flow.currentComposite)
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(30)))
        await h.flow.originalsSave?.value
        let originals = h.store.originals(for: composite)
        #expect(originals.count == 3 && originals.allSatisfy { $0.focus == Self.focus })
        let builder = CollageBuilder(store: h.store, printQueue: h.queue, savePhoto: { _ in }, photosIndex: h.photosIndex)
        let collageShots = try originals.map { CollageShot($0, jpeg: try Data(contentsOf: $0.fileURL)) }
        #expect(Self.pixels(try await builder.render(layout: layout, shots: collageShots).image) == session)
        h.store.event.smartCrop = true
        #expect(Self.pixels(try await builder.render(layout: layout, shots: collageShots).image) == Self.pixels(smart))
    }

    /// Writes `<layout>-before.png` (centre crop) and `<layout>-after.png` (smart crop) of guests standing
    /// off-centre to `SMART_CROP_SHOTS_DIR`. The focus is the drawn guest's rect: Vision doesn't run here.
    @Test(arguments: [BuiltInLayouts.heroAndTwo, BuiltInLayouts.stripOfThree, BuiltInLayouts.oliveTriptych,
                      BuiltInLayouts.galleryFour])
    func writesBeforeAndAfter(layout: Layout) throws {
        guard let path = ProcessInfo.processInfo.environment["SMART_CROP_SHOTS_DIR"] else { return }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let left = SmartCropSamples.offCentrePerson, right = SmartCropSamples.offCentrePersonRight
        let guest = NormalisedRect(SmartCropSamples.personRect)
        let mirrored = NormalisedRect(x: 1 - guest.x - guest.width, y: guest.y, width: guest.width, height: guest.height)
        let shots = [left, right, left, right], focuses = [guest, mirrored, guest, mirrored]
        let caption = FooterCaption(eventName: "Jess's 30th", date: Date(timeIntervalSince1970: 1_791_000_000))
        let renderer = CompositeRenderer()
        let before = renderer.render(shots: shots, layout: layout, overlay: nil, caption: caption)
        let after = renderer.render(shots: shots, layout: layout, overlay: nil, caption: caption, focuses: focuses)
        try before.pngData()?.write(to: directory.appendingPathComponent("\(layout.id)-before.png"))
        try after.pngData()?.write(to: directory.appendingPathComponent("\(layout.id)-after.png"))
    }
}
