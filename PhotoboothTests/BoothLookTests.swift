import Foundation
import SwiftUI
import Testing
@testable import PhotoboothPOC

struct BoothLookTests {
    @Test func oldThemeIdsMapToTheNearestLook() throws {
        let map = ["goldenHour": BoothLookID.weddingEditorial, "garden": .weddingEditorial, "neonNight": .neonParty,
                   "classicBlack": .blackTie, "confetti": .kidsPop]
        for (old, look) in map {
            let event = try JSONDecoder().decode(Event.self, from: Data(#"{"name":"x","themeID":"\#(old)"}"#.utf8))
            #expect(event.themeID == look)
        }
    }

    /// An Event saved by a newer build, with a Look this build doesn't have, opens in the fallback
    /// Look and keeps everything else.
    @Test func anUnknownLookFallsBackAndTheRestOfTheEventIsIntact() throws {
        let json = #"""
        {"id":"6A8F0B5E-0000-4000-8000-0000000000A1","name":"Spooky Night","themeID":"someFutureLook",
         "customAccent":"#FF7A1F","customLogoText":"SN","copiesPerSession":2,"printingEnabled":true,
         "firstShotCountdown":7,"singleLayoutID":"blackTie-single","layoutID":"blackTie-collage"}
        """#
        let event = try JSONDecoder().decode(Event.self, from: Data(json.utf8))
        #expect(event.themeID == BoothLookID.fallback)
        #expect(event.id == UUID(uuidString: "6A8F0B5E-0000-4000-8000-0000000000A1"))
        #expect(event.name == "Spooky Night")
        #expect(event.customAccent == "#FF7A1F")
        #expect(event.customLogoText == "SN")
        #expect(event.copiesPerSession == 2)
        #expect(event.printingEnabled)
        #expect(event.firstShotCountdown == 7)
        #expect(event.singleLayoutID == "blackTie-single" && event.layoutID == "blackTie-collage")
    }

    /// The id decodes on its own wherever it appears (a field, a list), not only through `Event`'s
    /// forgiving `try?`. No Remote message carries a Look today; this is what one would get.
    @Test func anUnknownLookIdDecodesOnItsOwn() throws {
        struct Carrier: Codable { var look: BoothLookID; var looks: [BoothLookID] }
        let json = #"{"look":"someFutureLook","looks":["neonParty","anotherFutureLook","confetti"]}"#
        let carrier = try JSONDecoder().decode(Carrier.self, from: Data(json.utf8))
        #expect(carrier.look == BoothLookID.fallback)
        #expect(carrier.looks == [.neonParty, BoothLookID.fallback, .kidsPop])
        // A value that isn't a string at all still fails, so corrupt data isn't silently accepted.
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Carrier.self, from: Data(#"{"look":7,"looks":[]}"#.utf8))
        }
    }

    @Test func everyLookKeepsItsTextAndAccentLegible() {
        for id in BoothLookID.allCases {
            let look = BoothLook.resolve(id: id)
            #expect(ContrastGuard.ratio(look.ink, look.ground) >= 7)
            #expect(ContrastGuard.ratio(look.ink, look.card) >= 7)
            #expect(ContrastGuard.ratio(look.accent, look.ground) >= ContrastGuard.textMinimum)
            #expect(ContrastGuard.ratio(look.accentInk, look.accent) >= 4.5)
        }
    }

    @Test func customAccentIsClampedOnTheGround() {
        for id in BoothLookID.allCases {
            for hex in ["#000000", "#101040", "#221133", "#FFFFFF", "#FF0000"] {
                let look = BoothLook.resolve(id: id, customAccent: hex)
                #expect(ContrastGuard.ratio(look.accent, look.ground) >= ContrastGuard.textMinimum)
                #expect(ContrastGuard.ratio(look.accentInk, look.accent) >= 4.5)
            }
        }
    }

    @Test func aPassingAccentIsLeftAlone() {
        let ground = Color(white: 0.05)
        let bright = Color(red: 1, green: 0.8, blue: 0.2)
        #expect(ContrastGuard.clamp(bright, on: ground, minimum: 4.5) == bright)
    }
}

@MainActor
struct HalloweenLookTests {
    @Test func halloweenIsALookOfItsOwn() throws {
        let id = try #require(BoothLookID(storedValue: "halloween"))
        #expect(id == .halloween)
        #expect(id.name == "Halloween")
        #expect(!id.tagline.isEmpty)
        // After the seven older Looks, so they keep their places in the picker.
        #expect(BoothLookID.allCases.firstIndex(of: .halloween) == 8)
        let look = BoothLook.resolve(id: .halloween)
        #expect(look.groundTreatment == .moonlitNight)
        #expect(look.motif == .hauntedNight)
        #expect(look.buttonShape == .arch)
        #expect(look.displayFace.family == "DM Serif Display" && look.bodyFace.family == "Josefin Sans")
        #expect(look.displayDesign == .serif)
    }

    /// Pumpkin buttons with black type, and bone text on the plum ground, well past the minimums.
    @Test func halloweenStaysLegibleOnItsDarkGround() {
        let look = BoothLook.resolve(id: .halloween)
        #expect(ContrastGuard.ratio(look.ink, look.ground) >= 12)
        #expect(ContrastGuard.ratio(look.accent, look.ground) >= 7)
        #expect(look.accentInk == .black)
        #expect(ContrastGuard.ratio(look.accentInk, look.accent) >= 7)
        // The digits are white on the live preview, haloed in the Look's glow.
        #expect(ContrastGuard.ratio(.white, look.ground) >= 15)
    }

    /// Eyes stay on the camera: the countdown eases rather than snapping or bouncing, and the idle
    /// pulse is a slow breath.
    @Test func halloweenMovesCalmly() {
        let motion = BoothLook.resolve(id: .halloween).motion
        #expect(motion.countdown == .easeInOut(duration: 0.45))
        #expect(motion.pulseScale <= 1.025)
        #expect(motion.pulsePeriod >= 3)
    }

    @Test func halloweenSurvivesEventPersistence() throws {
        let event = Event(name: "Spooky Night", themeID: .halloween)
        let restored = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(restored.themeID == .halloween)
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(event)) as? [String: Any])
        #expect(object["themeID"] as? String == "halloween")
        // Optional design artefact: the Look picker's poster, as `RefinedCollectionTests` writes them.
        if let path = ProcessInfo.processInfo.environment["LAYOUT_SHOTS_DIR"] {
            let root = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let poster = ImageRenderer(content: LookPosterPreview(look: event.look, eventName: event.name, width: 1194))
            try poster.uiImage?.pngData()?.write(to: root.appendingPathComponent("look-halloween.png"))
        }
    }

    @Test func archButtonsHaveRoundShouldersAndASquarerFoot() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 120)
        let path = ArchedRectangle(foot: 12).path(in: rect)
        // The top corners are cut away by a 60 pt radius; the bottom ones only by 12.
        #expect(!path.contains(CGPoint(x: 8, y: 8)))
        #expect(path.contains(CGPoint(x: 8, y: 112)))
        #expect(path.contains(CGPoint(x: 200, y: 2)))
    }
}

@MainActor
struct FallLookTests {
    @Test func fallIsALookOfItsOwn() throws {
        let id = try #require(BoothLookID(storedValue: "fall"))
        #expect(id == .fall)
        #expect(id.name == "Fall")
        #expect(!id.tagline.isEmpty)
        // After Halloween, so the other Looks keep their places (Vintage Harvest Tea follows it).
        #expect(BoothLookID.allCases.firstIndex(of: .fall) == BoothLookID.allCases.firstIndex(of: .halloween)! + 1)
        #expect(BoothLookID.allCases.firstIndex(of: .fall) == 9)
        let look = BoothLook.resolve(id: .fall)
        #expect(look.groundTreatment == .harvestGlow)
        #expect(look.motif == .fallingLeaves)
        #expect(look.buttonShape == .leaf)
        #expect(look.displayFace.family == "Superclarendon-Bold" && look.bodyFace.family == "Jost")
        // The wide slab is for headings; buttons set their labels in Jost so they fit beside the Recently card.
        #expect(look.labelsInBodyFace && !BoothLook.resolve(id: .halloween).labelsInBodyFace)
        #expect(look.displayDesign == .serif)
    }

    /// Not Halloween and not Olive at a glance: its own ground, motif, buttons and display face.
    @Test func fallDoesNotBorrowAnotherLooksDress() {
        let fall = BoothLook.resolve(id: .fall)
        for other in BoothLookID.allCases where other != .fall {
            let look = BoothLook.resolve(id: other)
            #expect(look.groundTreatment != fall.groundTreatment, "\(other)")
            #expect(look.motif != fall.motif, "\(other)")
            #expect(look.buttonShape != fall.buttonShape, "\(other)")
            #expect(look.displayFace.family != fall.displayFace.family, "\(other)")
        }
    }

    /// Superclarendon is one of iOS's own fonts, not bundled: the guest screens and prints both
    /// need it to resolve by its PostScript name, or prints would quietly fall back to New York.
    @Test func fallsFacesAreInstalled() {
        let look = BoothLook.resolve(id: .fall)
        #expect(UIFont(name: look.displayFace.family, size: 40)?.familyName == "Superclarendon")
        #expect(!UIFont.fontNames(forFamilyName: look.bodyFace.family).isEmpty)
        #expect(PrintLook(look: look).displayFont(size: 40).familyName == "Superclarendon")
    }

    /// Black type on mustard buttons, cream text on the chestnut ground, white countdown digits.
    @Test func fallStaysLegibleOnItsWarmGround() {
        let look = BoothLook.resolve(id: .fall)
        #expect(ContrastGuard.ratio(look.ink, look.ground) >= 12)
        #expect(ContrastGuard.ratio(look.ink, look.card) >= 10)
        #expect(ContrastGuard.ratio(look.accent, look.ground) >= 7)
        #expect(look.accentInk == .black)
        #expect(ContrastGuard.ratio(look.accentInk, look.accent) >= 7)
        #expect(ContrastGuard.ratio(.white, look.ground) >= 15)
    }

    @Test func fallMovesCalmly() {
        let motion = BoothLook.resolve(id: .fall).motion
        #expect(motion.countdown == .easeInOut(duration: 0.5))
        #expect(motion.pulseScale <= 1.025)
        #expect(motion.pulsePeriod >= 3)
    }

    /// Slow and sparse, on the booth and on a phone's wider design canvas: a handful of leaves, none
    /// faster than 40 pt a second, none over the middle where faces are, and none in the Status
    /// Light's corner while it can be seen.
    @Test func fallingLeavesAreSlowSparseAndStayOutOfTheWay() {
        #expect(FallMotif.fallingLeaves.count <= 8)
        for size in [GuestMetrics.designSize, CGSize(width: 1813, height: 834)] {
            let zone = FallMotif.statusLightZone(in: size)
            for leaf in FallMotif.fallingLeaves {
                var visible = 0
                for step in 0..<1200 {
                    let t = Double(step) * 0.1
                    let now = FallMotif.placement(of: leaf, at: t, in: size)
                    let next = FallMotif.placement(of: leaf, at: t + 0.1, in: size)
                    // Skip the step where a leaf loops back to the top.
                    if next.centre.y > now.centre.y {
                        let speed = hypot(next.centre.x - now.centre.x, next.centre.y - now.centre.y) / 0.1
                        #expect(speed <= 40, "\(leaf.kind) at \(t)")
                    }
                    guard now.opacity > 0.02 else { continue }
                    visible += 1
                    let box = CGRect(x: now.centre.x - leaf.size / 2, y: now.centre.y - leaf.size / 2, width: leaf.size, height: leaf.size)
                    #expect(!box.intersects(zone), "\(leaf.kind) in the Status Light's corner at \(t)")
                    #expect(abs(now.centre.x - size.width / 2) > size.width * 0.2, "\(leaf.kind) over the faces at \(t)")
                    // Faded out before the motif's edge, which is inset on a phone.
                    #expect(now.centre.y < size.height - 30)
                }
                #expect(visible > 600, "\(leaf.kind) is hardly ever seen")
            }
        }
    }

    /// Still leaves (Reduce Motion, a pinned preview, the poster) are drawn at time zero, the same
    /// every time; moving ones really move.
    @Test func fallingLeavesHangStillAtTimeZero() {
        let size = GuestMetrics.designSize
        for leaf in FallMotif.fallingLeaves {
            #expect(FallMotif.placement(of: leaf, at: 0, in: size) == FallMotif.placement(of: leaf, at: 0, in: size))
            #expect(FallMotif.placement(of: leaf, at: 0, in: size).centre != FallMotif.placement(of: leaf, at: 2, in: size).centre)
        }
    }

    @Test func fallSurvivesEventPersistence() throws {
        let event = Event(name: "Harvest Supper", themeID: .fall)
        let restored = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(restored.themeID == .fall)
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(event)) as? [String: Any])
        #expect(object["themeID"] as? String == "fall")
        // Optional design artefact: the Look picker's poster.
        if let path = ProcessInfo.processInfo.environment["LAYOUT_SHOTS_DIR"] {
            let root = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let poster = ImageRenderer(content: LookPosterPreview(look: event.look, eventName: event.name, width: 1194))
            try poster.uiImage?.pngData()?.write(to: root.appendingPathComponent("look-fall.png"))
        }
    }

    @Test func leafButtonsSweepTwoCornersAndSquareTheOthers() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 120)
        let path = LeafRectangle(corner: 10).path(in: rect)
        // Top-leading and bottom-trailing are cut by a 60 pt radius; the other two only by 10.
        #expect(!path.contains(CGPoint(x: 8, y: 8)))
        #expect(!path.contains(CGPoint(x: 392, y: 112)))
        #expect(path.contains(CGPoint(x: 6, y: 114)))
        #expect(path.contains(CGPoint(x: 394, y: 6)))
    }

    @Test func leavesAreClosedShapesOfTheirSize() {
        for kind in LeafArt.Kind.allCases {
            let leaf = LeafArt.leaf(kind, size: 100)
            let box = leaf.outline.boundingBox
            #expect(box.height > 70 && box.height <= 100, "\(kind)")
            #expect(box.width > 40 && box.width <= 100, "\(kind)")
            #expect(leaf.outline.contains(CGPoint(x: 0, y: -10)), "\(kind)")
            #expect(!leaf.veins.isEmpty && !leaf.stem.isEmpty)
        }
    }
}

@MainActor
struct VintageHarvestTeaLookTests {
    @Test func theLookIsLastInThePickerWithItsOwnName() throws {
        let id = try #require(BoothLookID(storedValue: "vintageHarvestTea"))
        #expect(id == .vintageHarvestTea)
        #expect(id.name == "Vintage Harvest Tea")
        #expect(!id.tagline.isEmpty)
        #expect(BoothLookID.allCases.firstIndex(of: .vintageHarvestTea) == 10)
        let look = BoothLook.resolve(id: .vintageHarvestTea)
        #expect(look.groundTreatment == .teaTable)
        #expect(look.motif == .wildflowerLace)
        #expect(look.buttonShape == .scallop)
        #expect(look.displayFace.family == "Baskerville-SemiBoldItalic" && look.bodyFace.family == "Jost")
        #expect(look.displayDesign == .serif)
    }

    /// Its own ground, motif, buttons and display face, not Wedding Editorial's candlelight or Fall's leaves.
    @Test func itDoesNotBorrowAnotherLooksDress() {
        let tea = BoothLook.resolve(id: .vintageHarvestTea)
        for other in BoothLookID.allCases where other != .vintageHarvestTea {
            let look = BoothLook.resolve(id: other)
            #expect(look.groundTreatment != tea.groundTreatment, "\(other)")
            #expect(look.motif != tea.motif, "\(other)")
            #expect(look.buttonShape != tea.buttonShape, "\(other)")
            #expect(look.displayFace.family != tea.displayFace.family, "\(other)")
        }
    }

    /// Baskerville is one of iOS's own fonts, not bundled: the guest screens and the prints both need
    /// it to resolve by its PostScript name, or prints would quietly fall back to New York.
    @Test func itsFacesAreInstalled() {
        let look = BoothLook.resolve(id: .vintageHarvestTea)
        #expect(UIFont(name: look.displayFace.family, size: 40)?.familyName == "Baskerville")
        #expect(!UIFont.fontNames(forFamilyName: look.bodyFace.family).isEmpty)
        #expect(PrintLook(look: look).displayFont(size: 40).familyName == "Baskerville")
    }

    /// Black type on amber buttons, ivory text on the burgundy ground, white countdown digits.
    @Test func itStaysLegibleOnItsWineGround() {
        let look = BoothLook.resolve(id: .vintageHarvestTea)
        #expect(ContrastGuard.ratio(look.ink, look.ground) >= 12)
        #expect(ContrastGuard.ratio(look.ink, look.card) >= 9)
        #expect(ContrastGuard.ratio(look.accent, look.ground) >= 6)
        #expect(look.accentInk == .black)
        #expect(ContrastGuard.ratio(look.accentInk, look.accent) >= 7)
        #expect(ContrastGuard.ratio(.white, look.ground) >= 15)
    }

    @Test func itMovesCalmly() {
        let motion = BoothLook.resolve(id: .vintageHarvestTea).motion
        #expect(motion.countdown == .easeInOut(duration: 0.5))
        #expect(motion.pulseScale <= 1.025)
        #expect(motion.pulsePeriod >= 3)
    }

    /// Slow and sparse, on the booth and on a phone's wider design canvas: a handful of petals, none
    /// faster than 40 pt a second, none over the middle where faces are, and none in the Status
    /// Light's corner while it can be seen.
    @Test func fallingPetalsAreSlowSparseAndStayOutOfTheWay() {
        #expect(TeaMotif.fallingPetals.count <= 8)
        for size in [GuestMetrics.designSize, CGSize(width: 1813, height: 834)] {
            let zone = TeaMotif.statusLightZone(in: size)
            for petal in TeaMotif.fallingPetals {
                var visible = 0
                for step in 0..<1200 {
                    let t = Double(step) * 0.1
                    let now = TeaMotif.placement(of: petal, at: t, in: size)
                    let next = TeaMotif.placement(of: petal, at: t + 0.1, in: size)
                    // Skip the step where a petal loops back to the top.
                    if next.centre.y > now.centre.y {
                        let speed = hypot(next.centre.x - now.centre.x, next.centre.y - now.centre.y) / 0.1
                        #expect(speed <= 40, "petal \(petal.colour) at \(t)")
                    }
                    guard now.opacity > 0.02 else { continue }
                    visible += 1
                    let box = CGRect(x: now.centre.x - petal.size / 2, y: now.centre.y - petal.size / 2, width: petal.size, height: petal.size)
                    #expect(!box.intersects(zone), "petal \(petal.colour) in the Status Light's corner at \(t)")
                    #expect(abs(now.centre.x - size.width / 2) > size.width * 0.2, "petal \(petal.colour) over the faces at \(t)")
                    #expect(now.centre.y < size.height - 30)
                }
                #expect(visible > 600, "petal \(petal.colour) is hardly ever seen")
            }
        }
    }

    /// Still petals (Reduce Motion, a pinned preview, the poster) are drawn at time zero, the same
    /// every time; moving ones really move.
    @Test func petalsHangStillAtTimeZero() {
        let size = GuestMetrics.designSize
        for petal in TeaMotif.fallingPetals {
            #expect(TeaMotif.placement(of: petal, at: 0, in: size) == TeaMotif.placement(of: petal, at: 0, in: size))
            #expect(TeaMotif.placement(of: petal, at: 0, in: size).centre != TeaMotif.placement(of: petal, at: 2, in: size).centre)
        }
    }

    /// The candles stand above the Attract Screen's "Or try" row and clear of the Status Light, on both canvases.
    @Test func candlesStandOnTheLeftAboveTheFoot() {
        for size in [GuestMetrics.designSize, CGSize(width: 1813, height: 834)] {
            for spec in TeaMotif.candleSpecs(in: size) {
                #expect(spec.base.x < size.width * 0.15)
                #expect(spec.base.y <= size.height - 200)
                #expect(spec.base.y - spec.height > 0)
            }
            #expect(!TeaMotif.statusLightZone(in: size).contains(TeaMotif.votiveSpec(in: size).base))
        }
    }

    @Test func survivesEventPersistence() throws {
        let event = Event(name: "Ten Years", themeID: .vintageHarvestTea)
        let restored = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(restored.themeID == .vintageHarvestTea)
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(event)) as? [String: Any])
        #expect(object["themeID"] as? String == "vintageHarvestTea")
        // Optional design artefact: the Look picker's poster.
        if let path = ProcessInfo.processInfo.environment["LAYOUT_SHOTS_DIR"] {
            let root = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let poster = ImageRenderer(content: LookPosterPreview(look: event.look, eventName: event.name, width: 1194))
            try poster.uiImage?.pngData()?.write(to: root.appendingPathComponent("look-vintageHarvestTea.png"))
        }
    }

    @Test func lacePathsAreScallopedOnTopAndBottomOnly() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 120)
        let path = ScallopedRectangle(depth: 8, corner: 40, scallop: 30).path(in: rect)
        // The scallops bulge into the top and bottom margins; the ends stay inside the rect.
        #expect(path.contains(CGPoint(x: 200, y: 60)))
        #expect(path.boundingRect.minY < 8 && path.boundingRect.minY >= 0)
        #expect(path.boundingRect.maxY > 112 && path.boundingRect.maxY <= 120)
        #expect(path.boundingRect.minX >= 0 && path.boundingRect.maxX <= 400)
    }

    @Test func wildflowersAndCandlesAreClosedShapesOfTheirSize() {
        let flower = TeaArt.blossom(size: 100)
        #expect(flower.petals.boundingBox.width > 70 && flower.petals.boundingBox.width <= 102)
        #expect(flower.petals.boundingBox.height > 70 && flower.petals.boundingBox.height <= 102)
        #expect(flower.petals.contains(CGPoint(x: 0, y: -30)) && !flower.centre.isEmpty && !flower.veins.isEmpty)
        let candle = TeaArt.candle(height: 100)
        #expect(candle.flame.boundingBox.minY >= -100.5 && candle.holder.boundingBox.maxY <= 0.5)
        #expect(candle.wax.boundingBox.minY > candle.flame.boundingBox.minY)
        let sprig = TeaArt.sprig(length: 100)
        #expect(sprig.tip.y == -100 && sprig.side.y < sprig.tip.y * -0.5 + 1 && !sprig.leaves.isEmpty)
        let doily = TeaArt.doily(radius: 100)
        #expect(doily.body.boundingBox.width > 180 && doily.body.boundingBox.width <= 200.5)
    }
}

@MainActor
struct ToileLookTests {
    @Test func toileIsLastInThePickerWithItsOwnIdentity() throws {
        let id = try #require(BoothLookID(storedValue: "toile"))
        #expect(id == .toile)
        #expect(id.name == "Toile")
        #expect(!id.tagline.isEmpty)
        #expect(BoothLookID.allCases.last == .toile)
        #expect(BoothLookID.allCases.firstIndex(of: .toile) == 11)
        let look = BoothLook.resolve(id: .toile)
        #expect(look.isLightGround)
        #expect(look.groundTreatment == .cottonPaper)
        #expect(look.motif == .engravedGarden)
        #expect(look.buttonShape == .placeCard)
        #expect(look.displayFace.family == "Cormorant Garamond" && look.bodyFace.family == "Cormorant Garamond")
        #expect(look.signatureFace?.family == "Ms Madi")
        #expect(look.labelsInBodyFace)
        #expect(look.displayDesign == .serif)
    }

    @Test func toileDoesNotBorrowAnotherLooksDress() {
        let toile = BoothLook.resolve(id: .toile)
        for other in BoothLookID.allCases where other != .toile {
            let look = BoothLook.resolve(id: other)
            #expect(look.groundTreatment != toile.groundTreatment, "\(other)")
            #expect(look.motif != toile.motif, "\(other)")
            #expect(look.buttonShape != toile.buttonShape, "\(other)")
            #expect(look.displayFace.family != toile.displayFace.family, "\(other)")
        }
    }

    @Test func toilesBundledFontsAndBotanicalCuttingsAreInstalled() {
        let look = BoothLook.resolve(id: .toile)
        #expect(!UIFont.fontNames(forFamilyName: look.displayFace.family).isEmpty)
        #expect(!UIFont.fontNames(forFamilyName: look.signatureFace!.family).isEmpty)
        let style = PrintLook(look: look)
        #expect(style.displayFont(size: 48).familyName == "Cormorant Garamond")
        #expect(style.signatureFont(size: 64).familyName == "Ms Madi")
        for cutting in ToileArt.Cutting.allCases {
            let image = ToileArt.cuttingImage(cutting)
            #expect(image != nil && image!.size.width >= 800, "\(cutting.rawValue)")
        }
    }

    @Test func toileStaysLegibleOnItsIvoryPaperAndOverVideo() {
        let look = BoothLook.resolve(id: .toile)
        #expect(look.isLightGround)
        #expect(ContrastGuard.ratio(look.ink, look.ground) >= 10)
        #expect(ContrastGuard.ratio(look.ink, look.card) >= 10)
        #expect(ContrastGuard.ratio(look.accent, look.ground) >= 6)
        #expect(look.accentInk == .white)
        #expect(ContrastGuard.ratio(look.accentInk, look.accent) >= 7)
        // Video scrims use midnight indigo, never ivory, so white countdown numerals stay crisp.
        #expect(ContrastGuard.ratio(.white, look.scrim) >= 10)
    }

    @Test func toileMovesCalmlyAndKeepsStatusLightClear() {
        let motion = BoothLook.resolve(id: .toile).motion
        #expect(motion.countdown == .easeInOut(duration: 0.5))
        #expect(motion.pulseScale <= 1.025)
        #expect(motion.pulsePeriod >= 3)
        #expect(ToileMotif.swayDegrees(at: 0) == 0)
        for step in 1...100 {
            #expect(abs(ToileMotif.swayDegrees(at: Double(step) * 0.2)) <= 1.1)
        }
        for size in [GuestMetrics.designSize, CGSize(width: 1813, height: 834)] {
            let zone = ToileMotif.statusLightZone(in: size)
            #expect(!ToileMotif.topLeftCluster(in: size).intersects(zone))
            #expect(!ToileMotif.bottomRightCluster(in: size).intersects(zone))
        }
    }

    @Test func signatureParserSplitsCouplesAndFamilyNames() {
        #expect(ToileArt.parseSignature("Caroline + Jordan") == .couple(first: "caroline", second: "jordan"))
        #expect(ToileArt.parseSignature("Alex & Morgan") == .couple(first: "alex", second: "morgan"))
        #expect(ToileArt.parseSignature("The Spencers") == .theFamily(article: "The", family: "Spencers"))
        #expect(ToileArt.parseSignature("Winter Reception") == .single("Winter Reception"))
    }

    @Test func notchedPlateAndArchGeometryAreWellFormed() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 120)
        let plate = NotchedPlate(radius: 14).path(in: rect)
        #expect(plate.contains(CGPoint(x: 200, y: 60)))
        #expect(!plate.contains(CGPoint(x: 2, y: 2)))
        #expect(!plate.contains(CGPoint(x: 398, y: 118)))

        let arch = ArchedFrame(rise: 120).path(in: CGRect(x: 0, y: 0, width: 400, height: 500))
        #expect(arch.contains(CGPoint(x: 200, y: 10)))
        #expect(!arch.contains(CGPoint(x: 10, y: 10)))
        #expect(arch.contains(CGPoint(x: 10, y: 490)))
    }

    @Test func toileSurvivesEventPersistence() throws {
        let event = Event(name: "Caroline + Jordan", themeID: .toile)
        let restored = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(restored.themeID == .toile)
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(event)) as? [String: Any])
        #expect(object["themeID"] as? String == "toile")
        if let path = ProcessInfo.processInfo.environment["LAYOUT_SHOTS_DIR"] {
            let root = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let poster = ImageRenderer(content: LookPosterPreview(look: event.look, eventName: event.name, width: 1194))
            try poster.uiImage?.pngData()?.write(to: root.appendingPathComponent("look-toile.png"))
        }
    }
}

@MainActor
struct RefinedCollectionTests {
    @Test func newLooksSurviveEventPersistence() throws {
        for id in [BoothLookID.editorial, .studio, .olive] {
            let event = Event(name: "Alex & Morgan", themeID: id)
            let restored = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
            #expect(restored.themeID == id)
            // Optional design artifacts, rendered with the same SwiftUI and UIKit as the app.
            if let path = ProcessInfo.processInfo.environment["LAYOUT_SHOTS_DIR"] {
                let root = URL(fileURLWithPath: path)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let poster = ImageRenderer(content: LookPosterPreview(look: event.look, eventName: event.name, width: 900))
                try poster.uiImage?.pngData()?.write(to: root.appendingPathComponent("look-\(id.rawValue).png"))
                for example in HostLogoExample.allCases {
                    let image = example.image(eventName: event.name, ink: .black)
                    try image.pngData()?.write(to: root.appendingPathComponent("logo-\(example.id).png"))
                }
            }
        }
    }

    @Test func bundledArtworkSurvivesAnEditableCopy() throws {
        let copy = BuiltInLayouts.oliveTriptych.copy(named: "Olive wedding")
        let restored = try JSONDecoder().decode(Layout.self, from: JSONEncoder().encode(copy))
        let name = try #require(restored.background.imageFileName)
        let image = try #require(LayoutImages.none.image(named: name))
        #expect(image.size.width >= 1500)
        #expect(!restored.isBuiltIn)
    }
}

struct CustomLogoTextTests {
    @Test func customTextIsLiteralForEveryLogoStyle() {
        for style in HostLogoExample.allCases {
            #expect(style.text(eventName: "Alex & Morgan", customText: "AM") == "AM")
            #expect(style.text(eventName: "Event", customText: "  Studio   24\n") == "Studio 24")
        }
    }

    @Test func blankTextRestoresEventNameAndInitials() {
        #expect(HostLogoExample.wordmark.text(eventName: "Alex & Morgan", customText: "  ") == "Alex & Morgan")
        #expect(HostLogoExample.signature.text(eventName: "Alex & Morgan") == "Alex & Morgan")
        #expect(HostLogoExample.monogram.text(eventName: "Alex & Morgan", customText: "\n") == "AM")
    }

    @Test func logoTextPersistsIndependentlyOfEventName() throws {
        var event = Event(name: "Wedding", customLogoText: "A + M")
        event.name = "Reception"
        let restored = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(restored.customLogoText == "A + M")
        #expect(restored.name == "Reception")
        let legacy = try JSONDecoder().decode(Event.self, from: Data(#"{"name":"Wedding"}"#.utf8))
        #expect(legacy.customLogoText == nil)
    }
}
