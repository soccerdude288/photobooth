import CoreGraphics
import Testing
import UIKit
@testable import PhotoboothPOC

/// Smart crop's geometry (`SmartCrop.rect`) and a Shot's focus from saliency (`ShotFocus`).
struct SmartCropTests {
    /// A 3:2 Shot, as the Main Camera's thumbnail.
    static let shot = CGSize(width: 1500, height: 1000)
    /// A tall slot: aspect-fill keeps the full height and half the Shot's width (500 × 1000).
    static let tall = CGRect(x: 100, y: 50, width: 400, height: 800)

    static func centreCrop(shot: CGSize, photo: CGRect) -> CGRect {
        // Today's crop (`CompositeRenderer.draw` before smart crop): aspect-fill, centred.
        let fill = max(photo.width / shot.width, photo.height / shot.height)
        let size = CGSize(width: photo.width / fill, height: photo.height / fill)
        return CGRect(x: (shot.width - size.width) / 2, y: (shot.height - size.height) / 2, width: size.width, height: size.height)
    }

    static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.01 && abs(a.minY - b.minY) < 0.01 && abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01
    }

    @Test func focusAtTheLeftEdgeOfATallSlotPansLeftAndStaysInside() {
        let focus = NormalisedRect(x: 0.03, y: 0.12, width: 0.3, height: 0.88)
        let crop = SmartCrop.rect(shotSize: Self.shot, photoRect: Self.tall, focus: focus)
        let centre = Self.centreCrop(shot: Self.shot, photo: Self.tall)
        #expect(crop.minX < centre.minX)
        #expect(crop.minX >= 0 && crop.maxX <= Self.shot.width && crop.minY >= 0 && crop.maxY <= Self.shot.height)
        // The guest (x 45–495) is in frame; the centre crop (x 500–1000) misses them entirely.
        #expect(crop.contains(focus.rect(in: Self.shot)))
        #expect(!centre.intersects(focus.rect(in: Self.shot)))

        // Hard against the edge: clamped to the Shot, not past it.
        let edge = SmartCrop.rect(shotSize: Self.shot, photoRect: Self.tall, focus: NormalisedRect(x: 0, y: 0.2, width: 0.08, height: 0.5))
        #expect(edge.minX == 0)
        let right = SmartCrop.rect(shotSize: Self.shot, photoRect: Self.tall, focus: NormalisedRect(x: 0.95, y: 0.2, width: 0.05, height: 0.5))
        #expect(abs(right.maxX - Self.shot.width) < 0.01)
    }

    @Test func noFocusIsTodaysCentreCrop() {
        let slots = [Self.tall, CGRect(x: 0, y: 0, width: 600, height: 600), CGRect(x: 10, y: 10, width: 1200, height: 400),
                     CGRect(x: 0, y: 0, width: 1800, height: 1200)]
        for slot in slots {
            #expect(Self.close(SmartCrop.rect(shotSize: Self.shot, photoRect: slot, focus: nil),
                               Self.centreCrop(shot: Self.shot, photo: slot)))
        }
    }

    @Test func focusBiggerThanTheCropCentresOnIt() {
        // 0.1–0.7 of the width is 900 px, wider than the 500 px crop: centred on its centre (x 600).
        let focus = NormalisedRect(x: 0.1, y: 0, width: 0.6, height: 1)
        let crop = SmartCrop.rect(shotSize: Self.shot, photoRect: Self.tall, focus: focus)
        #expect(abs(crop.midX - 600) < 0.01)
        // A small focus that fits is centred on too.
        let small = SmartCrop.rect(shotSize: Self.shot, photoRect: Self.tall, focus: NormalisedRect(x: 0.6, y: 0.3, width: 0.1, height: 0.2))
        #expect(abs(small.midX - 975) < 0.01)
    }

    @Test func scaleNeverChanges() {
        let foci: [NormalisedRect?] = [nil, NormalisedRect(x: 0, y: 0, width: 0.1, height: 0.1),
                                       NormalisedRect(x: 0.4, y: 0.4, width: 0.6, height: 0.6),
                                       NormalisedRect(x: 0, y: 0, width: 1, height: 1),
                                       NormalisedRect(x: 0.9, y: 0.05, width: 0.1, height: 0.9)]
        let slots = [Self.tall, CGRect(x: 0, y: 0, width: 600, height: 600), CGRect(x: 0, y: 0, width: 1200, height: 300)]
        for slot in slots {
            let size = Self.centreCrop(shot: Self.shot, photo: slot).size
            for focus in foci {
                let crop = SmartCrop.rect(shotSize: Self.shot, photoRect: slot, focus: focus)
                #expect(abs(crop.width - size.width) < 0.01 && abs(crop.height - size.height) < 0.01)
                #expect(crop.minX >= -0.01 && crop.maxX <= Self.shot.width + 0.01)
                #expect(crop.minY >= -0.01 && crop.maxY <= Self.shot.height + 0.01)
            }
        }
    }

    @Test func aWideSlotPansUpAndDown() {
        // A 4:1 slot crops 1500 × 375 from the 3:2 Shot: a focus near the top pans up.
        let wide = CGRect(x: 0, y: 0, width: 1200, height: 300)
        let crop = SmartCrop.rect(shotSize: Self.shot, photoRect: wide, focus: NormalisedRect(x: 0.4, y: 0.05, width: 0.2, height: 0.2))
        #expect(crop.minY == 0)
        #expect(abs(crop.width - Self.shot.width) < 0.01)
    }

    @Test func normalisedRectFromVisionFlipsToTopLeft() {
        let rect = NormalisedRect(vision: CGRect(x: 0.1, y: 0.6, width: 0.2, height: 0.3))
        #expect(abs(rect.y - 0.1) < 0.0001)
        #expect(rect.x == 0.1 && rect.width == 0.2 && abs(rect.height - 0.3) < 0.0001)
    }

    // MARK: Saliency on sample Shots

    /// Vision's saliency doesn't run in a simulator, so this
    /// is the booth iPad's check. The thresholds (`ShotFocus.minimumConfidence`, `maximumArea`) were
    /// chosen without it.
    @Test(.deviceOnly("Vision saliency fails in the simulator (\"Failed to create espresso context\"); on the CPU it returns the same box for every image"))
    func theFocusLandsOnThePersonAndAPlainWallHasNone() async throws {
        let guest = SmartCropSamples.personRect
        let left = try #require(await ShotFocus.compute(SmartCropSamples.offCentrePerson))
        #expect(guest.contains(CGPoint(x: left.cgRect.midX, y: left.cgRect.midY)), "focus \(left)")
        let right = try #require(await ShotFocus.compute(SmartCropSamples.offCentrePersonRight))
        #expect(right.cgRect.midX > 0.5, "focus \(right)")
        #expect(await ShotFocus.compute(SmartCropSamples.emptyWall) == nil)
    }

    @Test func focusIsTheUnionOfConfidentObjects() {
        let objects = [ShotFocus.SalientObject(rect: NormalisedRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), confidence: 0.9),
                       ShotFocus.SalientObject(rect: NormalisedRect(x: 0.5, y: 0.5, width: 0.1, height: 0.1), confidence: 0.8),
                       ShotFocus.SalientObject(rect: NormalisedRect(x: 0.8, y: 0.8, width: 0.2, height: 0.2), confidence: 0.1)]
        let focus = ShotFocus.focus(of: objects)
        #expect(focus.map { abs($0.x - 0.1) < 0.0001 && abs($0.width - 0.5) < 0.0001 && abs($0.height - 0.5) < 0.0001 } == true)
        // Weak, empty or everything: no focus, so the centre crop.
        #expect(ShotFocus.focus(of: [objects[2]]) == nil)
        #expect(ShotFocus.focus(of: []) == nil)
        #expect(ShotFocus.focus(of: [.init(rect: NormalisedRect(x: 0, y: 0, width: 1, height: 1), confidence: 1)]) == nil)
    }
}
