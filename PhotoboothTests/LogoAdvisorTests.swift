import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// Logos and backdrops for the Logo lab's scoring: the thin purple script ring that got lost over a
/// dark bookcase, a dark wordmark, a busy dark bookcase, pale venue walls and a white dress.
private enum Scene {
    static let purple = UIColor(red: 0x5B / 255, green: 0x2C / 255, blue: 0x86 / 255, alpha: 1)

    static func renderer(_ size: CGSize, opaque: Bool = false) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: size, format: format)
    }

    /// The thin script ring, 1200 px on transparency.
    static let ring: UIImage = renderer(CGSize(width: 1200, height: 1200)).image { context in
        let cg = context.cgContext
        cg.setStrokeColor(purple.cgColor)
        cg.setLineWidth(5)
        cg.strokeEllipse(in: CGRect(x: 150, y: 150, width: 900, height: 900))
        cg.setLineWidth(2.5)
        cg.strokeEllipse(in: CGRect(x: 168, y: 168, width: 864, height: 864))
        let script = NSAttributedString(string: "Caroline & Jordan", attributes: [
            .font: UIFont(name: "SnellRoundhand", size: 96) ?? UIFont.italicSystemFont(ofSize: 96),
            .foregroundColor: purple,
        ])
        let size = script.size()
        script.draw(at: CGPoint(x: 600 - size.width / 2, y: 600 - size.height / 2))
    }

    /// A charcoal wordmark, 1200 × 300 on transparency.
    static let darkWordmark: UIImage = renderer(CGSize(width: 1200, height: 300)).image { _ in
        let text = NSAttributedString(string: "HARBOR & CO", attributes: [
            .font: UIFont.systemFont(ofSize: 180, weight: .heavy),
            .foregroundColor: UIColor(red: 0.13, green: 0.13, blue: 0.15, alpha: 1),
        ])
        let size = text.size()
        text.draw(at: CGPoint(x: 600 - size.width / 2, y: 150 - size.height / 2))
    }

    /// A deterministic pseudo-random sequence.
    struct Noise {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 33) / Double(1 << 31)
        }
    }

    /// Dark wood shelves and book spines: dark, and busy.
    static func bookcase(seed: UInt64) -> UIImage {
        renderer(CGSize(width: 1500, height: 1000), opaque: true).image { context in
            var noise = Noise(state: seed)
            UIColor(red: 0.12, green: 0.08, blue: 0.06, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1500, height: 1000))
            for shelf in 0..<4 {
                let top = CGFloat(shelf) * 250
                var x: CGFloat = 0
                while x < 1500 {
                    let width = 18 + CGFloat(noise.next()) * 40
                    let height = 150 + CGFloat(noise.next()) * 80
                    let tone = 0.06 + noise.next() * 0.22
                    UIColor(red: tone * 1.3, green: tone, blue: tone * 0.8, alpha: 1).setFill()
                    context.fill(CGRect(x: x, y: top + 240 - height, width: width - 2, height: height))
                    if noise.next() < 0.3 {
                        UIColor(red: 0.55, green: 0.45, blue: 0.25, alpha: 1).setFill()
                        context.fill(CGRect(x: x + 4, y: top + 240 - height + 20, width: width - 10, height: 6))
                    }
                    x += width
                }
                UIColor(red: 0.2, green: 0.13, blue: 0.08, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: top + 240, width: 1500, height: 10))
            }
        }
    }

    /// A pale venue wall with soft panels.
    static func paleWall(seed: UInt64) -> UIImage {
        renderer(CGSize(width: 1500, height: 1000), opaque: true).image { context in
            var noise = Noise(state: seed)
            UIColor(red: 0.91, green: 0.88, blue: 0.84, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1500, height: 1000))
            for _ in 0..<12 {
                let tone = 0.82 + noise.next() * 0.12
                UIColor(red: tone, green: tone * 0.97, blue: tone * 0.93, alpha: 1).setFill()
                context.fill(CGRect(x: noise.next() * 1400, y: noise.next() * 900, width: 200, height: 260))
            }
        }
    }

    /// A white dress filling the frame, a few folds in it.
    static let whiteDress: UIImage = renderer(CGSize(width: 1500, height: 1000), opaque: true).image { context in
        UIColor(white: 0.985, alpha: 1).setFill()
        context.fill(CGRect(x: 0, y: 0, width: 1500, height: 1000))
        UIColor(white: 0.95, alpha: 1).setFill()
        for i in 0..<10 { context.fill(CGRect(x: CGFloat(i) * 150 + 40, y: 0, width: 12, height: 1000)) }
    }

    static let bookcases = (1...8).map { bookcase(seed: UInt64($0)) }
    static let walls = (1...8).map { paleWall(seed: UInt64($0)) }

    /// The Editorial single on cream paper (`#F2EBDD`), with a corner logo spot added over its photo.
    static let layout: Layout = {
        var layout = PrintTemplates.all.first { $0.id == "editorial-single" }!
        let photo = LayoutGeometry(layout: layout).photoRects[0]
        layout.logo = LayoutGeometry.normalized(CGRect(x: photo.maxX - 400, y: photo.maxY - 320, width: 360, height: 280),
                                                canvas: layout.canvasSize)
        return layout
    }()

    static let look = BoothLook.resolve(id: .weddingEditorial)
}

private func isLight(_ treatment: LogoTreatment) -> Bool {
    switch treatment.colour {
    case .ivory, .white: true
    default: false
    }
}

private func describe(_ suggestion: LogoSuggestion) -> String {
    LogoPlace.allCases.compactMap { place in
        guard let advice = suggestion.places[place] else { return nil }
        let rows = advice.scores.map { "\($0.treatment.colour)/\($0.treatment.backing): \(String(format: "%.2f", $0.score))" }
        return "\(place): best \(advice.best.treatment.colour)/\(advice.best.treatment.backing) — " + rows.joined(separator: ", ")
    }.joined(separator: "\n")
}

struct LogoAdvisorSuggestionTests {
    @Test func aPurpleScriptOverADarkBookcaseGoesLightInTheCornerAndStaysOnCreamPaper() {
        let suggestion = LogoAdvisor.suggest(original: Scene.ring, backdrops: Scene.bookcases, look: Scene.look,
                                             layout: Scene.layout, places: [.corner, .paper])
        let corner = suggestion.places[.corner], paper = suggestion.places[.paper]
        #expect(corner != nil && paper != nil, "\(describe(suggestion))")
        #expect(suggestion.defaultTreatment == .original, "\(describe(suggestion))")
        #expect(suggestion.overrides[.corner].map(isLight) == true, "\(describe(suggestion))")
        #expect(suggestion.overrides[.paper] == nil)
        #expect(corner?.score(for: .original)?.verdict == .getsLost, "\(describe(suggestion))")
        #expect(corner?.best.verdict == .readsWell)
        #expect(paper?.best.treatment == .original)
        #expect(paper?.best.verdict == .readsWell)
        print("LogoAdvisor purple/bookcase:\n\(describe(suggestion))")
    }

    @Test func onTheDarkGuestScreensTheLightVariantBecomesTheDefaultAndThePaperKeepsTheOriginal() {
        // Every Look's start screen is dark, and the thank-you screen is a dimmed live preview.
        let suggestion = LogoAdvisor.suggest(original: Scene.ring, backdrops: Scene.bookcases, look: Scene.look, layout: Scene.layout)
        #expect(suggestion.places.count == 4)
        #expect(isLight(suggestion.defaultTreatment), "\(describe(suggestion))")
        #expect(suggestion.overrides == [.paper: .original], "\(describe(suggestion))")
        print("LogoAdvisor purple/bookcase, every place:\n\(describe(suggestion))")
    }

    @Test func aDarkLogoOnLightBackdropsKeepsTheOriginal() {
        let suggestion = LogoAdvisor.suggest(original: Scene.darkWordmark, backdrops: Scene.walls, look: Scene.look,
                                             layout: Scene.layout, places: [.corner, .paper, .thankYou])
        #expect(suggestion.defaultTreatment == .original, "\(describe(suggestion))")
        #expect(suggestion.overrides.isEmpty, "\(describe(suggestion))")
        #expect(suggestion.variants == .original)
        // A wide wordmark is not offered a disc.
        #expect(!suggestion.candidates.contains { if case .disc = $0.backing { true } else { false } })
        print("LogoAdvisor dark wordmark/walls:\n\(describe(suggestion))")
    }

    @Test func aDarkLogoGetsLostOnTheDarkStartScreen() {
        let suggestion = LogoAdvisor.suggest(original: Scene.darkWordmark, backdrops: Scene.walls, look: Scene.look,
                                             layout: Scene.layout, places: [.start])
        let start = suggestion.places[.start]
        #expect(start?.score(for: .original)?.verdict == .getsLost, "\(describe(suggestion))")
        #expect(start?.best.verdict == .readsWell)
        #expect(start.map { isLight($0.best.treatment) } == true, "\(describe(suggestion))")
    }

    @Test func theWorstBackdropCounts() throws {
        let white = LogoTreatment(colour: .white)
        let dark = LogoAdvisor.suggest(original: Scene.ring, backdrops: Array(Scene.bookcases.prefix(7)), look: Scene.look,
                                       layout: Scene.layout, places: [.corner])
        let withDress = LogoAdvisor.suggest(original: Scene.ring, backdrops: Array(Scene.bookcases.prefix(7)) + [Scene.whiteDress],
                                            look: Scene.look, layout: Scene.layout, places: [.corner])
        let before = try #require(dark.places[.corner]?.score(for: white))
        let after = try #require(withDress.places[.corner]?.score(for: white))
        #expect(before.verdict == .readsWell, "\(describe(dark))")
        #expect(after.score < before.score - 0.3, "\(describe(withDress))")
        #expect(after.verdict != .readsWell)
        #expect(after.worstBackdrop == 7)
        // The white dress is no trouble for the original purple, which the bookcase still sinks.
        #expect(withDress.places[.corner]?.score(for: .original)?.worstBackdrop != 7)
    }

    @Test func applyingASuggestionClearsOverridesThatMatchTheDefault() {
        let ivory = LogoTreatment(colour: .ivory)
        var variants = LogoVariants()
        variants.set(LogoTreatment(colour: .black), for: .corner)
        variants.set(ivory, for: .start)
        let shape = LogoShape(aspect: 1, dominant: LogoRGB(r: 0, g: 0, b: 0), background: nil, hasHaze: false, coverage: 0.1)
        let suggestion = LogoSuggestion(shape: shape, candidates: [.original, ivory], places: [:], defaultTreatment: ivory,
                                        overrides: [.paper: .original, .start: ivory])
        variants.apply(suggestion)
        #expect(variants.defaultTreatment == ivory)
        #expect(variants.overrides == [.paper: .original])
        #expect(suggestion.variants == variants)
    }

    @Test func fourPlacesOverEightBackdropsIsQuickEnough() {
        // Measured, not asserted tightly: a debug build on the simulator is far slower than the booth.
        let backdrops = Array(Scene.bookcases.prefix(4)) + Array(Scene.walls.prefix(3)) + [Scene.whiteDress]
        let clock = ContinuousClock()
        var suggestion: LogoSuggestion?
        let elapsed = clock.measure {
            suggestion = LogoAdvisor.suggest(original: Scene.ring, backdrops: backdrops, look: Scene.look, layout: Scene.layout)
        }
        print("LogoAdvisor timing: 4 places × 8 backdrops, \(suggestion?.candidates.count ?? 0) candidates: \(elapsed)")
        #expect(suggestion?.places.count == 4)
        #expect(elapsed < .seconds(30))
    }
}

struct LogoPlacementTests {
    /// A solid square, so its rendered padding and mark are easy to find.
    private static let square: UIImage = Scene.renderer(CGSize(width: 300, height: 300)).image { context in
        UIColor.black.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
    }

    @Test(arguments: [CGFloat(120), 300, 361, 777, 1200])
    func paddingIsRecoveredFromTheVariantSize(side: CGFloat) {
        let mark = Scene.renderer(CGSize(width: side, height: side * 0.6)).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side * 0.6))
        }
        for backing in [LogoTreatment.Backing.shadow, .halo, .disc(.light), .plate(.dark)] {
            let rendering = LogoTreatments.renderWithLayout(original: mark, treatment: LogoTreatment(backing: backing),
                                                            ink: .black, accent: nil)
            let recovered = LogoPlacement.padding(of: rendering.image, backing: backing)
            #expect(recovered == rendering.padding, "\(backing) at \(side)")
        }
        #expect(LogoPlacement.padding(of: mark, backing: .none) == 0)
    }

    /// The darkest pixel just below the mark (only shadow is there), and the box of near-black (mark) pixels.
    private static func measureCorner(logo: UIImage, backing: LogoTreatment.Backing) throws
        -> (shadow: Int, box: (minX: Int, minY: Int, maxX: Int, maxY: Int)) {
        let layout = BuiltInLayouts.fullBleedLogo
        let white = Scene.renderer(CGSize(width: 1500, height: 1000), opaque: true).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1500, height: 1000))
        }
        let print = CompositeRenderer().render(shots: [white], layout: layout, overlay: nil, logo: logo, logoBacking: backing)
        let bitmap = try #require(LogoBitmap(print))
        let spot = try #require(LayoutGeometry(layout: layout).logoRect)
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in Int(spot.minY) - 30..<min(Int(spot.maxY) + 30, bitmap.height) {
            for x in Int(spot.minX) - 30..<min(Int(spot.maxX) + 30, bitmap.width)
            where bitmap.pixels[(y * bitmap.width + x) * 4] < 40 {
                minX = min(minX, x); minY = min(minY, y); maxX = max(maxX, x); maxY = max(maxY, y)
            }
        }
        var darkest = 255
        for y in maxY + 2...maxY + 8 where y < bitmap.height {
            for x in minX...maxX { darkest = min(darkest, Int(bitmap.pixels[(y * bitmap.width + x) * 4])) }
        }
        return (darkest, (minX, minY, maxX, maxY))
    }

    @Test func aBakedShadowIsNotDoubledAndTheMarkKeepsItsSize() throws {
        let shadowed = LogoTreatments.render(original: Self.square, treatment: LogoTreatment(backing: .shadow), ink: .black, accent: nil)
        let today = try Self.measureCorner(logo: Self.square, backing: .none)
        let baked = try Self.measureCorner(logo: shadowed, backing: .shadow)
        let doubled = try Self.measureCorner(logo: shadowed, backing: .none)
        // One shadow: about as dark as today's; the corner's own on top of the baked one is darker.
        #expect(abs(baked.shadow - today.shadow) <= 25, "today \(today.shadow), baked \(baked.shadow)")
        #expect(doubled.shadow < baked.shadow - 10, "doubled \(doubled.shadow), baked \(baked.shadow), today \(today.shadow)")
        // The mark lands where and how big it always did.
        #expect(abs(baked.box.minX - today.box.minX) <= 2 && abs(baked.box.maxX - today.box.maxX) <= 2)
        #expect(abs(baked.box.minY - today.box.minY) <= 2 && abs(baked.box.maxY - today.box.maxY) <= 2)
        // Without the padding rule the mark would shrink.
        #expect(doubled.box.maxX - doubled.box.minX < today.box.maxX - today.box.minX - 10)
    }

    @Test func aDiscFitsTheSpotAndCarriesItsOwnShadow() throws {
        let disc = LogoTreatments.render(original: Self.square, treatment: LogoTreatment(backing: .disc(.dark)), ink: .black,
                                         accent: nil)
        let padding = LogoPlacement.padding(of: disc, backing: .disc(.dark))
        let spot = CGRect(x: 100, y: 100, width: 360, height: 320)
        let drawn = LogoPlacement.rect(imageSize: disc.size, padding: padding, fitting: spot, alignment: .bottomTrailing)
        // The disc (the image less its padding) is 320 across and sits in the spot's bottom-trailing corner.
        let fit = (drawn.width) / disc.size.width
        #expect(abs((disc.size.width - 2 * padding) * fit - 320) < 0.5)
        #expect(abs(drawn.maxX - padding * fit - spot.maxX) < 0.5)
        #expect(abs(drawn.maxY - padding * fit - spot.maxY) < 0.5)
    }
}
