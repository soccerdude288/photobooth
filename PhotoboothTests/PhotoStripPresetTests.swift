import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// Photo strip as its own Preset, beside Single and Collage, with its own Layout.
@Suite(.serialized)
@MainActor
struct PhotoStripPresetTests {
    @Test func aPhotoStripSessionUsesTheStripLayout() async {
        let h = FlowHarness(configure: { $0.primarySession = .strip; $0.extraSessions = [.collage, .single] })
        h.flow.start(.strip)
        #expect(h.flow.photoStyle == .strip)
        #expect(h.flow.activePreset == .strip)
        #expect(h.flow.eventLayout.id == BuiltInLayouts.stripPair.id)
        #expect(h.flow.shotCount == 3)
        h.flow.cancelSession()
        h.flow.start(.collage)
        #expect(h.flow.activePreset == .collage)
        #expect(h.flow.eventLayout.id == BuiltInLayouts.defaultCollageID)
    }

    @Test func theStripLayoutIsAlwaysOneThePrinterCuts() {
        let h = FlowHarness(configure: { $0.stripLayoutID = BuiltInLayouts.defaultCollageID })
        #expect(h.store.stripLayout.id == BuiltInLayouts.stripPair.id)
        h.store.event.stripLayoutID = BuiltInLayouts.wideBorderStrips.id
        #expect(h.store.stripLayout.id == BuiltInLayouts.wideBorderStrips.id)
    }

    @Test func anOldEventWhoseCollageWasAStripBecomesAPhotoStrip() throws {
        let data = Data(#"{"name":"Old","primarySession":"collage","extraSessions":["boomerang"],"layoutID":"stripPair"}"#.utf8)
        let event = try JSONDecoder().decode(Event.self, from: data)
        #expect(event.primarySession == .strip)
        #expect(event.extraSessions == [.boomerang])
        #expect(event.stripLayoutID == "stripPair")
        #expect(event.layoutID == "stripPair", "the Collage Layout stays, so the Overlay still fits")
        let extra = Data(#"{"name":"Old","primarySession":"single","extraSessions":["collage"],"layoutID":"wideBorderStrips"}"#.utf8)
        #expect(try JSONDecoder().decode(Event.self, from: extra).extraSessions == [.strip])
    }

    @Test func anOldEventWithACollageKeepsIt() throws {
        let data = Data(#"{"name":"Old","primarySession":"collage","layoutID":"heroAndTwo"}"#.utf8)
        let event = try JSONDecoder().decode(Event.self, from: data)
        #expect(event.primarySession == .collage)
        #expect(event.stripLayoutID == BuiltInLayouts.defaultStripID)
        let saved = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(saved.stripLayoutID == event.stripLayoutID)
        #expect(saved.primarySession == .collage)
    }

    @Test func reviewSwitchesAStripOnlyToAnotherStrip() {
        let strips = GuestLayoutChoices.qualifying(current: BuiltInLayouts.stripPair, all: BuiltInLayouts.all)
        #expect(!strips.isEmpty)
        #expect(strips.allSatisfy { $0.printsAsStrips })
        let portraitThree = BuiltInLayouts.all.first { !$0.printsAsStrips && $0.isPortrait && $0.shotCount == 3 }
        if let portraitThree {
            #expect(!GuestLayoutChoices.qualifying(current: portraitThree, all: BuiltInLayouts.all).contains { $0.printsAsStrips })
        }
    }

    @Test func aV6PhoneSeesAPhotoStripAsACollage() {
        #expect(SessionPreset.strip.v6StandIn == .collage)
        var now = BoothSnapshot.Now(screen: "countdown", session: .photo, preset: nil, isTest: false, shot: 1)
        now.setPreset(.strip)
        #expect(now.preset == .collage)
        #expect(now.newPreset == .strip)
    }

    @Test func guestsSeeThreeDifferentPhotoButtons() {
        let titles = [SessionPreset.strip, .collage, .single].map(\.guestTitle)
        #expect(titles == ["Photo strip", "Collage", "Single photo"])
        #expect(SessionPreset.strip.displayName == "Photo strip")
        #expect(SessionPreset.collage.displayName == "Collage")
    }

    // MARK: One strip in black & white

    /// A solid red Shot, so colour and grey are easy to tell apart.
    static let redShot = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).image { context in
        UIColor.red.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
    }

    /// The RGB of the pixel at `point` (in the image's points).
    static func rgb(_ image: UIImage, at point: CGPoint) -> (r: Int, g: Int, b: Int)? {
        guard let cg = image.cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let x = point.x * image.scale, y = point.y * image.scale
        context.draw(cg, in: CGRect(x: -x, y: y - CGFloat(cg.height) + 1, width: CGFloat(cg.width), height: CGFloat(cg.height)))
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    static func recipe(_ layout: Layout, blackAndWhite: Bool) -> CompositeRecipe {
        CompositeRecipe(layout: layout, overlay: nil, caption: FooterCaption(eventName: "Strip"), images: .none, logo: nil,
                        oneStripBlackAndWhite: blackAndWhite)
    }

    /// The middle of the first photo in the left strip and in the right strip of a `stripPair` sheet.
    static let leftPhoto = CGPoint(x: 310, y: 290), rightPhoto = CGPoint(x: 890, y: 290)

    @Test func oneStripInBlackAndWhitePrintsTheRightStripGreyAndTheLeftInColour() throws {
        let image = Self.recipe(BuiltInLayouts.stripPair, blackAndWhite: true).render(shots: Array(repeating: Self.redShot, count: 3))
        let left = try #require(Self.rgb(image, at: Self.leftPhoto))
        let right = try #require(Self.rgb(image, at: Self.rightPhoto))
        #expect(left.r > 200 && left.g < 60 && left.b < 60, "the left strip stays in colour: \(left)")
        #expect(abs(right.r - right.g) <= 3 && abs(right.g - right.b) <= 3, "the right strip is grey: \(right)")
        #expect(right.r > 20 && right.r < 200, "red keeps its brightness as a mid grey: \(right)")

        let colour = Self.recipe(BuiltInLayouts.stripPair, blackAndWhite: false).render(shots: Array(repeating: Self.redShot, count: 3))
        let both = try #require(Self.rgb(colour, at: Self.rightPhoto))
        #expect(both.r > 200 && both.g < 60, "off, both strips are in colour")
    }

    @Test func oneStripInBlackAndWhiteGreysOnlyThePhotosAndKeepsTheStripsColour() throws {
        var layout = BuiltInLayouts.stripPair
        layout.background = LayoutBackground(colorHex: "#0080FF")
        let image = Self.recipe(layout, blackAndWhite: true).render(shots: Array(repeating: Self.redShot, count: 3))
        let photo = try #require(Self.rgb(image, at: Self.rightPhoto))
        #expect(abs(photo.r - photo.g) <= 3 && abs(photo.g - photo.b) <= 3, "the right strip's photo is grey: \(photo)")
        // The right strip's outer margin, beside its first photo.
        let margin = try #require(Self.rgb(image, at: CGPoint(x: 1180, y: 290)))
        #expect(margin.b > 200 && margin.r < 60, "the right strip's background keeps its colour: \(margin)")
    }

    @Test func oneStripInBlackAndWhiteKeepsWhiteGreyPinkNeutralAndRightSideUp() throws {
        let swatches: [(String, UIColor)] = [
            ("white", UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1)),
            ("grey", UIColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)),
            ("pink", UIColor(red: 0.95, green: 0.7, blue: 0.75, alpha: 1)),
        ]
        for (name, color) in swatches {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .extended
            let shot = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200), format: format).image { ctx in
                color.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
            }
            let image = Self.recipe(BuiltInLayouts.stripPair, blackAndWhite: true).render(shots: Array(repeating: shot, count: 3))
            let right = try #require(Self.rgb(image, at: Self.rightPhoto))
            #expect(abs(right.r - right.g) <= 2 && abs(right.g - right.b) <= 2,
                    "\(name) stays neutral grey without colour cast: \(right)")
        }

        // Top half white, bottom half black: ensures Core Image rendering doesn't flip the photo vertically.
        let split = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 100))
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 100, width: 300, height: 100))
        }
        let rendered = Self.recipe(BuiltInLayouts.stripPair, blackAndWhite: true).render(shots: Array(repeating: split, count: 3))
        let top = try #require(Self.rgb(rendered, at: CGPoint(x: 890, y: 180)))
        let bottom = try #require(Self.rgb(rendered, at: CGPoint(x: 890, y: 400)))
        #expect(top.r > 200 && bottom.r < 40, "the monochrome photo stays right-side up: top=\(top) bottom=\(bottom)")
    }

    @Test func oneStripInBlackAndWhiteLeavesLayoutsThatArentStripsAlone() {
        let layout = BuiltInLayouts.heroAndTwo
        let shots = Array(repeating: Self.redShot, count: layout.shotCount)
        let on = Self.recipe(layout, blackAndWhite: true)
        #expect(!on.blackAndWhiteStrip)
        #expect(on.render(shots: shots).pngData() == Self.recipe(layout, blackAndWhite: false).render(shots: shots).pngData())
        #expect(Self.recipe(BuiltInLayouts.wideBorderStrips, blackAndWhite: true).blackAndWhiteStrip)
    }

    @Test func aPhotoStripSessionAtAnEventWithOneStripInBlackAndWhiteComposesIt() async throws {
        let h = FlowHarness(configure: { $0.primarySession = .strip; $0.oneStripBlackAndWhite = true })
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let recipe = h.flow.compositeRecipe(for: h.store.stripLayout, event: h.store.event)
        #expect(recipe.blackAndWhiteStrip)
        h.flow.start(.strip)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        let image = try #require(h.flow.compositeImage)
        let right = try #require(Self.rgb(image, at: Self.rightPhoto))
        #expect(abs(right.r - right.g) <= 3 && abs(right.g - right.b) <= 3, "the right strip is grey: \(right)")
        h.flow.cancelSession()
    }

    @Test func oneStripInBlackAndWhiteIsOffForOldEventsAndIsSaved() throws {
        let old = try JSONDecoder().decode(Event.self, from: Data(#"{"name":"Old"}"#.utf8))
        #expect(!old.oneStripBlackAndWhite)
        #expect(!Event(name: "New").oneStripBlackAndWhite)
        var event = Event(name: "Mono")
        event.oneStripBlackAndWhite = true
        #expect(try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event)).oneStripBlackAndWhite)
    }
}
