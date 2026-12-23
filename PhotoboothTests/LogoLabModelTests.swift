import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// The Logo lab screen's logic: picking versions per place, the default, the plain words, and
/// the model saving every change to the Event.
struct LogoLabVariantsTests {
    private let ivory = LogoTreatment(colour: .ivory)
    private let black = LogoTreatment(colour: .black)

    @Test func choosingTheDefaultForAPlaceClearsItsOwnVersion() {
        var variants = LogoVariants(defaultTreatment: ivory)
        variants = variants.choosing(black, for: .paper)
        #expect(variants.isOverridden(.paper))
        #expect(variants.treatment(for: .paper) == black)
        variants = variants.choosing(ivory, for: .paper)
        #expect(!variants.isOverridden(.paper))
        #expect(variants.treatment(for: .paper) == ivory)
    }

    @Test func makingADefaultKeepsOtherOwnVersionsAndClearsOneEqualToIt() {
        var variants = LogoVariants(defaultTreatment: ivory)
        variants = variants.choosing(.original, for: .paper).choosing(black, for: .corner)
        variants = variants.makingDefault(black)
        #expect(variants.defaultTreatment == black)
        #expect(!variants.isOverridden(.corner), "the corner's own version is now the default")
        #expect(variants.treatment(for: .paper) == .original)
        #expect(variants.treatment(for: .start) == black)
    }

    @Test func namesSayColourThenBacking() {
        #expect(LogoLabWording.name(.original) == "Original")
        #expect(LogoLabWording.name(LogoTreatment(clean: .init(removeBackground: true))) == "Original, cleaned")
        #expect(LogoLabWording.name(LogoTreatment(colour: .ivory, backing: .disc(.dark))) == "Ivory on a dark disc")
        #expect(LogoLabWording.name(LogoTreatment(colour: .white, backing: .shadow)) == "White")
    }

    @Test func aThinDarkMarkOnWhiteIsDescribedInPlainWords() {
        let shape = LogoShape(aspect: 1, dominant: LogoRGB(r: 0x5B, g: 0x2C, b: 0x86), background: LogoRGB(r: 255, g: 255, b: 255),
                              hasHaze: true, coverage: 0.03)
        let lines = LogoLabWording.analysis(shape).map(\.text)
        #expect(lines.contains("Flattened onto white: the cleaned versions remove it"))
        #expect(lines.contains("Thin, dark lines: may get lost on dark backgrounds"))
        #expect(lines.contains { $0.hasPrefix("Faint haze") })
        #expect(lines.contains { $0.hasPrefix("Round or square") })
    }

    @Test func aPlaceSaysWhetherItsVersionIsTheDefaultsAndWhy() throws {
        let suggestion = Self.suggestion(defaultTreatment: ivory, overrides: [.paper: .original], places: [
            .start: [(.original, 0.1), (ivory, 0.9)],
            .paper: [(.original, 0.8), (ivory, 0.2)],
        ])
        let variants = suggestion.variants
        #expect(variants.matches(suggestion))
        // The start screen follows the default because the original gets lost on its dark ground.
        let start = try #require(LogoLabWording.why(.start, variants: variants, suggestion: suggestion))
        #expect(start == "The original gets lost here; the default reads well.")
        // The paper panel has its own version because the default gets lost there.
        let paper = try #require(LogoLabWording.why(.paper, variants: variants, suggestion: suggestion))
        #expect(paper == "The default (Ivory) gets lost here, so this place has its own version.")
        #expect(LogoLabWording.summary(suggestion) == "Suggested: Ivory as the default; the paper panel uses Original.")
        #expect(LogoLabWording.defaultReason(variants, suggestion: suggestion) == "Ivory reads well in 1 of the 2 places checked.")
        // A place nobody could score says nothing.
        #expect(LogoLabWording.why(.corner, variants: variants, suggestion: suggestion) == nil)
    }

    @Test func ownChoiceThatReadsWorseSaysWhatWouldReadBetter() {
        let suggestion = Self.suggestion(defaultTreatment: ivory, overrides: [:], places: [.start: [(.original, 0.1), (ivory, 0.9)]])
        let variants = LogoVariants(defaultTreatment: ivory).choosing(.original, for: .start)
        #expect(LogoLabWording.why(.start, variants: variants, suggestion: suggestion) == "Your own choice for this place. Ivory would read better.")
    }

    static func suggestion(defaultTreatment: LogoTreatment, overrides: [LogoPlace: LogoTreatment],
                           places: [LogoPlace: [(LogoTreatment, Double)]]) -> LogoSuggestion {
        let shape = LogoShape(aspect: 1, dominant: LogoRGB(r: 0, g: 0, b: 0), background: nil, hasHaze: false, coverage: 0.5)
        let advice = places.mapValues { list -> [LogoSuggestion.Score] in
            list.map { LogoSuggestion.Score(treatment: $0.0, score: $0.1, worstBackdrop: nil) }
        }
        return LogoSuggestion(
            shape: shape, candidates: [.original, LogoTreatment(colour: .ivory)],
            places: Dictionary(uniqueKeysWithValues: advice.map { place, scores in
                (place, LogoSuggestion.PlaceAdvice(place: place, best: scores.max { $0.score < $1.score }!, scores: scores))
            }),
            defaultTreatment: defaultTreatment, overrides: overrides)
    }
}

@Suite(.serialized)
@MainActor
struct LogoLabModelTests {
    @Test func theLabScoresTheSampleLogoAndSavesEveryChangeToTheEvent() async throws {
        let store = LogoBackdropsTests.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        LogoLabSample.seed(store)
        let model = LogoLabModel(store: store)
        await model.start()

        let suggestion = try #require(model.suggestion)
        #expect(!model.isComputing)
        #expect(model.shape?.coverage ?? 1 < LogoLabWording.thinCoverage, "the ring is a thin mark")
        // The sample Layout uses every place, and the backdrops include the kept photo and the samples.
        #expect(LogoPlace.allCases.allSatisfy { model.uses($0) })
        #expect(model.backdrops.contains { $0.isRemovable })
        #expect(model.backdrops.count == 1 + LogoBackdropSample.allCases.count)
        // Every Look's start screen is dark: the thin purple ring doesn't stay as it is there.
        #expect(suggestion.places[.start]?.best.treatment.isOriginal == false)

        model.useSuggestions()
        #expect(store.event.logoVariants == suggestion.variants)
        #expect(model.suggestionsInUse)

        let other = try #require(model.candidates.first { $0 != store.event.logoVariants.treatment(for: .start) && $0 != store.event.logoVariants.defaultTreatment })
        model.choose(other, for: .start)
        #expect(store.event.logoVariants.isOverridden(.start))
        #expect(!model.suggestionsInUse)
        model.useDefault(for: .start)
        #expect(!store.event.logoVariants.isOverridden(.start))

        model.backToOriginal()
        #expect(store.event.logoVariants == .original)
        #expect(model.isOriginal)
    }

    @Test func aLayoutWithoutALogoSpotDoesNotUseTheCorner() async throws {
        let store = LogoBackdropsTests.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        if let png = LogoLabSample.ringLogoPNG() { try store.setLogo(pngData: png) }
        let model = LogoLabModel(store: store)
        let layout = model.layout
        #expect(model.uses(.corner) == (layout.logo != nil))
        #expect(model.uses(.start) && model.uses(.thankYou))
    }

    @Test func previewsAreDrawnForTheChosenVersions() async throws {
        let store = LogoBackdropsTests.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        LogoLabSample.seed(store)
        let model = LogoLabModel(store: store)
        await model.start()
        let corner = store.event.logoVariants.treatment(for: .corner)
        let key = LogoLabModel.PreviewKey(place: .corner, treatment: corner, backdrop: model.rowBackdrops(.corner).first)
        for _ in 0..<200 where model.previews[key] == nil { try await Task.sleep(for: .milliseconds(100)) }
        #expect(model.previews[key] != nil)
        #expect(model.variantImages[corner] != nil)
    }
}

struct LogoLabScoringBackdropsTests {
    private func backdrop(_ id: String, _ source: LogoBackdrop.Source) throws -> LogoBackdrop {
        let image = try #require(UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }.cgImage)
        return LogoBackdrop(id: id, source: source, name: id, image: image)
    }

    @Test func samplesCountOnlyUntilThereIsARealPhoto() throws {
        let samples = [try backdrop("sample-busy", .sample(.busyPattern)), try backdrop("sample-wood", .sample(.darkBookcase))]
        #expect(LogoLabModel.scoringBackdrops(samples).map(\.id) == ["sample-busy", "sample-wood"])
        let venue = try backdrop("kept-1", .venueTestShot)
        let shot = try backdrop("shot-1", .eventShot(UUID()))
        #expect(LogoLabModel.scoringBackdrops([shot, venue] + samples).map(\.id) == ["shot-1", "kept-1"])
    }
}
