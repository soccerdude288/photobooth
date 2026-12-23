import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// Synthetic logos for the Logo lab: a look-alike of the thin purple script ring that got lost over a
/// dark bookcase, on transparency and flattened onto white, a hazy copy and a wide wordmark.
private enum Fixture {
    static let purple = UIColor(red: 0x5B / 255, green: 0x2C / 255, blue: 0x86 / 255, alpha: 1)
    static let side: CGFloat = 1200
    static let ringRadius: CGFloat = 450

    static func renderer(_ size: CGSize, opaque: Bool = false) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: size, format: format)
    }

    static func drawRing(in cg: CGContext) {
        let centre = CGPoint(x: side / 2, y: side / 2)
        cg.setStrokeColor(purple.cgColor)
        cg.setLineWidth(5)
        cg.strokeEllipse(in: CGRect(x: centre.x - ringRadius, y: centre.y - ringRadius,
                                    width: 2 * ringRadius, height: 2 * ringRadius))
        cg.setLineWidth(2.5)
        cg.strokeEllipse(in: CGRect(x: centre.x - ringRadius + 18, y: centre.y - ringRadius + 18,
                                    width: 2 * ringRadius - 36, height: 2 * ringRadius - 36))
        let script = NSAttributedString(string: "Caroline & Jordan", attributes: [
            .font: UIFont(name: "SnellRoundhand", size: 96) ?? UIFont.italicSystemFont(ofSize: 96),
            .foregroundColor: purple,
        ])
        let size = script.size()
        script.draw(at: CGPoint(x: centre.x - size.width / 2, y: centre.y - size.height / 2))
    }

    /// The thin script ring on transparency, with a clear margin.
    static let ring: UIImage = renderer(CGSize(width: side, height: side)).image { drawRing(in: $0.cgContext) }

    /// The same, flattened onto white (what a copy-paste or JPEG export makes of it).
    static let flattened: UIImage = renderer(CGSize(width: side, height: side), opaque: true).image { context in
        UIColor.white.setFill()
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        drawRing(in: context.cgContext)
    }

    /// The ring, trimmed, inside a near-invisible haze (alpha 5%) that runs well past it.
    static let hazy: UIImage = renderer(CGSize(width: side, height: side)).image { context in
        UIColor.black.withAlphaComponent(0.05).setFill()
        context.fill(CGRect(x: 20, y: 20, width: side - 40, height: side - 40))
        drawRing(in: context.cgContext)
    }

    /// A wide wordmark: 1000 × 200 of bars.
    static let wordmark: UIImage = renderer(CGSize(width: 1000, height: 200)).image { context in
        UIColor.black.setFill()
        for i in 0..<8 { context.fill(CGRect(x: 10 + CGFloat(i) * 124, y: 20, width: 90, height: 160)) }
    }
}

private func bitmap(_ image: UIImage) throws -> LogoBitmap { try #require(LogoBitmap(image)) }

private func pixel(_ bitmap: LogoBitmap, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    let i = (y * bitmap.width + x) * 4
    return (Int(bitmap.pixels[i]), Int(bitmap.pixels[i + 1]), Int(bitmap.pixels[i + 2]), Int(bitmap.pixels[i + 3]))
}

private func treatment(_ change: (inout LogoTreatment) -> Void) -> LogoTreatment {
    var treatment = LogoTreatment.original
    change(&treatment)
    return treatment
}

private func render(_ image: UIImage, _ change: (inout LogoTreatment) -> Void) -> LogoRendering {
    LogoTreatments.renderWithLayout(original: image, treatment: treatment(change), ink: .black, accent: .systemPink)
}

struct LogoTreatmentsCleanTests {
    @Test func aPurpleRingOnWhiteBecomesTransparentOutsideTheRing() throws {
        #expect(LogoShape.analyse(Fixture.flattened).hasFlattenedBackground)
        let keyed = try bitmap(render(Fixture.flattened) { $0.clean.removeBackground = true }.image)
        #expect(keyed.width == 1200 && keyed.height == 1200)
        // Outside the ring and in its middle (also white once): clear.
        #expect(pixel(keyed, 10, 10).a == 0)
        #expect(pixel(keyed, 600, 200).a == 0)
        // On the outer ring's stroke: solid, and still the logo's purple, not a pale fringe.
        let onRing = pixel(keyed, 600, 600 - 450)
        #expect(onRing.a > 240)
        #expect(abs(onRing.r - 0x5B) < 16 && abs(onRing.g - 0x2C) < 16 && abs(onRing.b - 0x86) < 16)
        // Anti-aliased edges keep a soft alpha instead of a hard step.
        let alphas = Set((0..<keyed.count).map { Int(keyed.alpha($0)) })
        #expect(alphas.contains { $0 > 20 && $0 < 230 })
        // No white left anywhere that is visible.
        var paleVisible = 0
        for index in 0..<keyed.count where keyed.alpha(index) > 128 {
            let i = index * 4
            if keyed.pixels[i] > 200 && keyed.pixels[i + 1] > 200 && keyed.pixels[i + 2] > 200 { paleVisible += 1 }
        }
        #expect(paleVisible == 0)
    }

    @Test func aLogoOnTransparencyHasNoBackgroundToRemove() throws {
        let shape = LogoShape.analyse(Fixture.ring)
        #expect(!shape.hasFlattenedBackground)
        #expect(!shape.hasHaze)
        let keyed = try bitmap(render(Fixture.ring) { $0.clean.removeBackground = true }.image)
        let original = try bitmap(Fixture.ring)
        #expect(keyed.pixels == original.pixels)
    }

    @Test func hazeIsClearedAndTheTrimTightens() throws {
        #expect(LogoShape.analyse(Fixture.hazy).hasHaze)
        let trimmedOnly = render(Fixture.hazy) { $0.clean.trim = true }.image
        let cleared = render(Fixture.hazy) { $0.clean.trim = true; $0.clean.clearHaze = true }.image
        // The haze holds the trim out to its own edge; cleared, the trim reaches the ring.
        #expect(trimmedOnly.size.width >= 1150)
        #expect(cleared.size.width <= 2 * Fixture.ringRadius + 12)
        #expect(cleared.size.width < trimmedOnly.size.width)
        // The ring itself survives, soft edges and all.
        let clean = try bitmap(cleared)
        // (A 1 px fringe of haze touching the ring is kept as its edge, so the ring starts a row or two in.)
        #expect((0..<5).map { pixel(clean, clean.width / 2, $0).a }.max()! > 200)
        #expect((0..<clean.count).contains { clean.alpha($0) > 20 && clean.alpha($0) < 230 })
        // And no haze is left between the rings.
        #expect(pixel(clean, clean.width / 2, clean.height / 4).a == 0)
    }

    @Test func theFlattenedCopyCleansToTheSameMarkAsTheOriginal() throws {
        let fromWhite = render(Fixture.flattened) { $0.clean.removeBackground = true; $0.clean.trim = true }.image
        let fromClear = render(Fixture.ring) { $0.clean.trim = true }.image
        #expect(abs(fromWhite.size.width - fromClear.size.width) <= 2)
        #expect(abs(fromWhite.size.height - fromClear.size.height) <= 2)
    }
}

struct LogoTreatmentsColourTests {
    @Test func recolourKeepsAlpha() throws {
        let original = try bitmap(Fixture.ring)
        let ivory = try bitmap(render(Fixture.ring) { $0.colour = .ivory }.image)
        #expect(ivory.width == original.width && ivory.height == original.height)
        var alphaDrift = 0, offColour = 0
        for index in 0..<original.count {
            alphaDrift = max(alphaDrift, abs(Int(original.alpha(index)) - Int(ivory.alpha(index))))
            guard ivory.alpha(index) > 64 else { continue }
            let p = pixel(ivory, index % ivory.width, index / ivory.width)
            if abs(p.r - 0xFA) > 2 || abs(p.g - 0xF5) > 2 || abs(p.b - 0xEB) > 2 { offColour += 1 }
        }
        #expect(alphaDrift <= 1)
        #expect(offColour == 0)
    }

    @Test(arguments: [
        (LogoTreatment.Colour.white, LogoRGB(r: 255, g: 255, b: 255)),
        (LogoTreatment.Colour.black, LogoRGB(r: 0, g: 0, b: 0)),
        (LogoTreatment.Colour.ink, LogoRGB(r: 0, g: 0, b: 0)),
        (LogoTreatment.Colour.custom("#00FF80"), LogoRGB(r: 0, g: 255, b: 128)),
    ])
    func everyTargetColourIsApplied(colour: LogoTreatment.Colour, expected: LogoRGB) throws {
        let image = try bitmap(render(Fixture.ring) { $0.colour = colour }.image)
        let onRing = pixel(image, 600, 600 - 450)
        #expect(onRing.a > 200)
        #expect(abs(onRing.r - Int(expected.r)) <= 2 && abs(onRing.g - Int(expected.g)) <= 2
                && abs(onRing.b - Int(expected.b)) <= 2)
    }

    @Test func theAccentColourIsTheOneGiven() {
        #expect(LogoTreatments.colour(.accent, ink: .black, accent: .red) == LogoRGB(r: 255, g: 0, b: 0))
        #expect(LogoTreatments.colour(.accent, ink: .black, accent: nil) == nil)
        #expect(LogoTreatments.colour(.custom("nope"), ink: .black, accent: nil) == nil)
    }

    @Test func theOriginalTreatmentReturnsTheOriginalPixels() throws {
        for logo in [Fixture.ring, Fixture.flattened, Fixture.wordmark] {
            let rendered = LogoTreatments.render(original: logo, treatment: .original, ink: .white, accent: .red)
            #expect(try bitmap(rendered).pixels == bitmap(logo).pixels)
        }
    }
}

struct LogoTreatmentsBackingTests {
    @Test func aWideWordmarkIsNotOfferedADisc() {
        let wordmark = LogoShape.analyse(Fixture.wordmark)
        #expect(!wordmark.isRoundish && !wordmark.offersDiscAndPlate)
        #expect(!wordmark.offeredBackings.contains(.disc(.light)) && !wordmark.offeredBackings.contains(.plate(.dark)))
        #expect(wordmark.offeredBackings.contains(.shadow) && wordmark.offeredBackings.contains(.halo))
        #expect(abs(wordmark.aspect - 948.0 / 160) < 0.2)

        let ring = LogoShape.analyse(Fixture.flattened)
        #expect(ring.isRoundish && ring.offersDiscAndPlate)
        #expect(ring.offeredBackings.contains(.disc(.dark)))
        #expect(abs(ring.aspect - 1) < 0.05)
    }

    @Test func theDominantColourIsThePurple() {
        for logo in [Fixture.ring, Fixture.flattened] {
            let shape = LogoShape.analyse(logo)
            #expect(shape.dominant.distance(to: LogoRGB(r: 0x5B, g: 0x2C, b: 0x86)) <= 20)
            #expect(shape.dominantLuminance < 0.1)
            #expect(shape.coverage < 0.2)
        }
        #expect(LogoShape.analyse(Fixture.wordmark).coverage > 0.6)
    }

    @Test func theShadowIsBakedInWithEqualPadding() throws {
        let rendering = render(Fixture.ring) { $0.clean.trim = true; $0.backing = .shadow }
        let markLong: CGFloat = 2 * Fixture.ringRadius + 5
        let pad = rendering.padding
        #expect(pad == (rendering.markRect.width * LogoTreatments.shadowPaddingFraction).rounded(.up))
        #expect(abs(rendering.markRect.width - markLong) <= 2)
        #expect(rendering.image.size.width == rendering.markRect.width + 2 * pad)
        #expect(rendering.image.size.height == rendering.markRect.height + 2 * pad)
        #expect(rendering.image.scale == 1)
        // A soft dark shadow just past the ring's bottom, in the padding.
        let image = try bitmap(rendering.image)
        let below = pixel(image, image.width / 2, Int(rendering.markRect.maxY) + 2)
        #expect(below.a > 10 && below.r < 40)
        // Nothing reaches the image's edge.
        #expect(pixel(image, 0, 0).a == 0 && pixel(image, image.width / 2, image.height - 1).a < 3)
    }

    @Test(arguments: [LogoTreatment.Tone.light, .dark])
    func aDiscSitsBehindTheWholeMark(tone: LogoTreatment.Tone) throws {
        let rendering = render(Fixture.ring) { $0.clean.trim = true; $0.backing = .disc(tone) }
        let image = try bitmap(rendering.image)
        #expect(image.width == image.height)
        // The disc's fill at the middle (inside the ring), clear in the corners.
        let middle = pixel(image, image.width / 2, Int(rendering.markRect.minY) + 60)
        let fill = tone == .light ? LogoTreatments.ivory : LogoTreatments.darkTone
        #expect(middle.a == 255 && abs(middle.r - Int(fill.r)) <= 2)
        #expect(pixel(image, 1, 1).a == 0)
        // The whole ring is on the disc: its bounding box's corners are well inside the backing.
        #expect(rendering.markRect.minX > rendering.padding)
        #expect(abs(rendering.markRect.midX - CGFloat(image.width) / 2) <= 1)
    }

    @Test func aPlateFollowsTheMarksBox() {
        let rendering = render(Fixture.wordmark) { $0.clean.trim = true; $0.backing = .plate(.dark) }
        #expect(rendering.image.size.width > rendering.markRect.width && rendering.image.size.height > rendering.markRect.height)
        #expect(rendering.image.size.width / rendering.image.size.height > 3)
    }

    @Test func aHaloOutlinesADarkMarkInIvory() throws {
        let rendering = render(Fixture.ring) { $0.clean.trim = true; $0.backing = .halo }
        let image = try bitmap(rendering.image)
        let pad = Int(rendering.padding)
        #expect(pad >= 3)
        // Just outside the ring's top edge: the halo, ivory behind a purple mark.
        let outside = pixel(image, image.width / 2, pad - 2)
        #expect(outside.a > 200 && outside.r > 240)
        // The mark itself is still purple.
        let onRing = pixel(image, image.width / 2, pad + 2)
        #expect(onRing.b > onRing.g + 40)
        // An ivory mark gets a dark halo.
        let light = try bitmap(render(Fixture.ring) { $0.clean.trim = true; $0.colour = .ivory; $0.backing = .halo }.image)
        #expect(pixel(light, light.width / 2, pad - 2).r < 60)
    }
}

struct LogoTreatmentsSpeedTests {
    @Test func aFullTreatmentOfA1200PixelLogoIsQuick() {
        let clock = ContinuousClock()
        let full = treatment { $0.clean.removeBackground = true; $0.clean.clearHaze = true; $0.clean.trim = true; $0.colour = .ivory; $0.backing = .shadow }
        let renderTime = clock.measure {
            _ = LogoTreatments.render(original: Fixture.flattened, treatment: full, ink: .black, accent: nil)
        }
        let analyseTime = clock.measure { _ = LogoShape.analyse(Fixture.flattened) }
        print("LogoTreatments: render \(renderTime), analyse \(analyseTime)")
        // Generous for a debug build on a shared simulator; the booth's release build is far faster.
        #expect(renderTime < .seconds(4))
        #expect(analyseTime < .seconds(1))
    }
}
