import CoreGraphics
import SwiftUI
import UIKit

/// A photo the advisor scores the logo over: a `LogoBackdrop` (04 gathers them) or any image. The
/// label is for the screen (05).
struct LogoScoringBackdrop {
    var image: UIImage
    var label: String?

    init(_ image: UIImage, label: String? = nil) {
        self.image = image
        self.label = label
    }

    init(_ backdrop: LogoBackdrop) {
        self.init(UIImage(cgImage: backdrop.image), label: backdrop.name)
    }
}

/// What the Logo lab suggests: for each place, every candidate's score and
/// the best one with a plain verdict; one default (the variant that wins the most places) and overrides
/// only where another variant clearly wins. `variants` is the suggestion as `LogoVariants`.
struct LogoSuggestion: Sendable {
    /// How well a variant stands out where it is drawn, from its score.
    enum Verdict: Int, Comparable, Sendable, CaseIterable {
        case getsLost, borderline, readsWell

        /// At or above: reads well. A 3:1 contrast on a calm background, WCAG's minimum for graphics.
        static let readsWellScore = LogoAdvisor.score(contrast: 3, busyness: 0)
        /// At or above: borderline. A 2:1 contrast on a calm background.
        static let borderlineScore = LogoAdvisor.score(contrast: 2, busyness: 0)

        init(score: Double) {
            self = score >= Self.readsWellScore ? .readsWell : score >= Self.borderlineScore ? .borderline : .getsLost
        }

        var title: String {
            switch self {
            case .readsWell: "Reads well"
            case .borderline: "Borderline"
            case .getsLost: "Gets lost"
            }
        }

        static func < (a: Verdict, b: Verdict) -> Bool { a.rawValue < b.rawValue }
    }

    /// One candidate at one place.
    struct Score: Hashable, Sendable {
        let treatment: LogoTreatment
        /// 0 (lost) to 1 (stands out), on its worst background there: the worst backdrop counts.
        let score: Double
        /// Index into the backdrops of the one that scored worst, at the corner and thank-you screen
        /// (they are drawn over photos); nil at the paper panel and start screen.
        let worstBackdrop: Int?

        var verdict: Verdict { Verdict(score: score) }
    }

    struct PlaceAdvice: Sendable {
        let place: LogoPlace
        /// The variant suggested here: the closest to the original that reads well, else the top scorer.
        let best: Score
        /// Every candidate, in `LogoSuggestion.candidates` order.
        let scores: [Score]

        func score(for treatment: LogoTreatment) -> Score? { scores.first { $0.treatment == treatment } }
    }

    /// What the lab measured about the logo before trying anything.
    let shape: LogoShape
    /// The variants tried, closest to the original first.
    let candidates: [LogoTreatment]
    /// The places that could be scored: the corner only when the Layout has a logo spot and there are
    /// backdrops; the paper only when the Layout is a designed template with a logo panel.
    let places: [LogoPlace: PlaceAdvice]
    let defaultTreatment: LogoTreatment
    /// Places whose best variant clearly beats the default there. Never the default itself.
    let overrides: [LogoPlace: LogoTreatment]

    var variants: LogoVariants {
        var variants = LogoVariants(defaultTreatment: defaultTreatment)
        variants.apply(self)
        return variants
    }
}

extension LogoVariants {
    /// Takes `suggestion`: its default, its overrides, and every other place back on the default (an
    /// override equal to the default is cleared rather than kept).
    mutating func apply(_ suggestion: LogoSuggestion) {
        defaultTreatment = suggestion.defaultTreatment
        for place in LogoPlace.allCases {
            let override = suggestion.overrides[place]
            set(override == defaultTreatment ? nil : override, for: place)
        }
    }
}

/// Scores logo variants where each place draws them and suggests a default. Pure and
/// offline; safe off the main actor. Everything runs on small copies: the logo at `scoringLongEdge`, the
/// backdrops at `backdropLongEdge`.
///
/// **Score.** Each candidate is drawn as the place draws it (the corner's and the screens' own soft
/// shadow for a variant without a backing) over the area under it, and measured on that composite:
/// the luminance contrast between the mark's pixels and what is right around them, cell by cell, taking
/// a low percentile so a part of the mark that vanishes counts; and how busy the area under the mark
/// is, which costs a low-contrast mark more than a high-contrast one. A place's score is its worst
/// background's.
///
/// **Backgrounds.** Corner: each backdrop as the Layout's photo slot crops it, under the corner spot
/// from `LayoutGeometry`. Paper: the designed template's own paper (rendered without Shots) under each
/// panel's logo slot. Start: the Look's ground (every Look's start screen). Thank-you: what that screen
/// shows, the live preview blurred and dimmed by 35%, so each backdrop's mean colour, dimmed; the
/// Look's ground when there are no backdrops.
enum LogoAdvisor {
    static let scoringLongEdge: CGFloat = 320
    static let backdropLongEdge: CGFloat = 800
    /// A variant beats the default at a place "clearly" when its verdict is better, or its score this much higher.
    static let clearMargin = 0.15
    /// The thank-you screen dims its blurred live preview by this much (`ThankYouScreen`).
    static let thankYouDim = 0.35

    static func suggest(original: UIImage, backdrops: [UIImage], look: BoothLook, accent: String? = nil, layout: Layout,
                        places: Set<LogoPlace> = Set(LogoPlace.allCases)) -> LogoSuggestion {
        suggest(original: original, backdrops: backdrops.map { LogoScoringBackdrop($0) }, look: look, accent: accent, layout: layout,
                places: places)
    }

    /// - Parameters:
    ///   - accent: the Event's own accent (`#RRGGBB`) for the `.accent` colour; nil uses the Look's.
    ///   - places: the places to score; the rest follow the default.
    static func suggest(original: UIImage, backdrops: [LogoScoringBackdrop], look: BoothLook, accent: String? = nil, layout: Layout,
                        places: Set<LogoPlace> = Set(LogoPlace.allCases)) -> LogoSuggestion {
        let scorer = Scorer(original: original, backdrops: backdrops, look: look, accent: accent, layout: layout, places: places)
        let shape = scorer.shape
        let candidates = candidateList(shape: shape, palette: scorer.palette)

        var advice: [LogoPlace: LogoSuggestion.PlaceAdvice] = [:]
        for place in scorer.places {
            let scores = scorer.scores(candidates.map(\.treatment), at: place)
            guard let best = best(of: scores, candidates: candidates) else { continue }
            advice[place] = LogoSuggestion.PlaceAdvice(place: place, best: best, scores: scores)
        }

        let distance = Dictionary(candidates.map { ($0.treatment, $0.distance) }, uniquingKeysWith: { a, _ in a })
        var wins: [LogoTreatment: Int] = [:]
        for place in advice.values { wins[place.best.treatment, default: 0] += 1 }
        let defaultTreatment = wins.max { a, b in
            a.value != b.value ? a.value < b.value : (distance[a.key] ?? 9) > (distance[b.key] ?? 9)
        }?.key ?? .original

        var overrides: [LogoPlace: LogoTreatment] = [:]
        for (place, placeAdvice) in advice where placeAdvice.best.treatment != defaultTreatment {
            guard let atDefault = placeAdvice.score(for: defaultTreatment) else {
                overrides[place] = placeAdvice.best.treatment
                continue
            }
            let best = placeAdvice.best
            if best.verdict > atDefault.verdict || best.score - atDefault.score > clearMargin {
                overrides[place] = best.treatment
            }
        }
        return LogoSuggestion(shape: shape, candidates: candidates.map(\.treatment), places: advice,
                              defaultTreatment: defaultTreatment, overrides: overrides)
    }

    /// Scores `treatments` exactly as `suggest` scores its candidates, at every place `suggest` would
    /// score: for versions the suggestion didn't list (the assistant's picks). Keyed by place,
    /// in `treatments` order; `worstBackdrop` indexes `backdrops`.
    static func scores(of treatments: [LogoTreatment], original: UIImage, backdrops: [LogoScoringBackdrop], look: BoothLook,
                       accent: String? = nil, layout: Layout,
                       places: Set<LogoPlace> = Set(LogoPlace.allCases)) -> [LogoPlace: [LogoSuggestion.Score]] {
        guard !treatments.isEmpty else { return [:] }
        let scorer = Scorer(original: original, backdrops: backdrops, look: look, accent: accent, layout: layout, places: places)
        return Dictionary(uniqueKeysWithValues: scorer.places.map { ($0, scorer.scores(treatments, at: $0)) })
    }

    /// The logo, the backgrounds of each place and the renders, shared by every treatment scored.
    private final class Scorer {
        let palette: LogoPalette
        let shape: LogoShape
        private let small: UIImage
        private var scenes: [LogoPlace: [Scene]] = [:]
        private var bases: [LogoTreatment.Clean: (image: UIImage, mark: LogoBitmap)] = [:]
        private var renders: [LogoTreatment: Rendered] = [:]

        /// The places that can be scored, in `LogoPlace` order.
        var places: [LogoPlace] { LogoPlace.allCases.filter { scenes[$0] != nil } }

        init(original: UIImage, backdrops: [LogoScoringBackdrop], look: BoothLook, accent: String?, layout: Layout,
             places: Set<LogoPlace>) {
            var palette = LogoPalette(look: look)
            if let accent, LogoRGB(hex: accent) != nil { palette.accent = accent }
            self.palette = palette
            shape = LogoShape.analyse(original)
            small = LogoBitmap(original, maxLongEdge: scoringLongEdge)?.image() ?? original
            let photos = backdrops.map { downscaled($0.image, to: backdropLongEdge) }
            let ground = LogoRGB(UIColor(look.ground))
            for place in LogoPlace.allCases where places.contains(place) {
                let found = LogoAdvisor.scenes(for: place, layout: layout, photos: photos, ground: ground)
                if !found.isEmpty { scenes[place] = found }
            }
        }

        /// The (cleaned) mark at scoring size, per clean step: what every candidate recolours and backs.
        private func base(_ clean: LogoTreatment.Clean) -> (image: UIImage, mark: LogoBitmap)? {
            if let cached = bases[clean] { return cached }
            let image = clean == .none ? small
                : LogoTreatments.render(original: small, treatment: LogoTreatment(clean: clean), ink: palette.inkColor,
                                        accent: palette.accentColor)
            guard let mark = LogoBitmap(image) else { return nil }
            bases[clean] = (image, mark)
            return (image, mark)
        }

        private func rendered(_ treatment: LogoTreatment) -> Rendered? {
            if let cached = renders[treatment] { return cached }
            guard let base = base(treatment.clean) else { return nil }
            let layout = LogoTreatments.renderWithLayout(
                original: base.image, treatment: LogoTreatment(colour: treatment.colour, backing: treatment.backing),
                ink: palette.inkColor, accent: palette.accentColor)
            guard let pixels = LogoBitmap(layout.image) else { return nil }
            let result = Rendered(pixels: pixels, markOrigin: (Int(layout.markRect.minX.rounded()), Int(layout.markRect.minY.rounded())),
                                  padding: layout.padding, mark: base.mark)
            renders[treatment] = result
            return result
        }

        /// Each treatment's score at `place`: its worst background's.
        func scores(_ treatments: [LogoTreatment], at place: LogoPlace) -> [LogoSuggestion.Score] {
            guard let placeScenes = scenes[place] else { return [] }
            var scores: [LogoSuggestion.Score] = []
            for treatment in treatments {
                var drawn = treatment
                // The corner and the screens add their own soft shadow to a variant without a backing.
                if drawn.backing == .none, place != .paper { drawn.backing = .shadow }
                guard let variant = rendered(drawn) else { continue }
                var worst = Double.infinity, worstIndex: Int?
                for scene in placeScenes {
                    let patch = scene.patch(imageSize: CGSize(width: variant.pixels.width, height: variant.pixels.height),
                                            padding: variant.padding)
                    let score = measure(variant, over: patch)
                    if score < worst {
                        worst = score
                        worstIndex = scene.backdrop
                    }
                }
                scores.append(LogoSuggestion.Score(treatment: treatment, score: worst, worstBackdrop: worstIndex))
            }
            return scores
        }
    }

    // MARK: Candidates

    struct Candidate {
        let treatment: LogoTreatment
        /// How far it is from the original, for ties: 0 the original, 0.25 cleaned, 1…2 a neutral recolour
        /// and 2…3 the Look's ink or accent (by how far the colour is from the logo's own), 3.5 and up a disc.
        let distance: Double
    }

    /// A short list (not every combination): the original, the original cleaned, ivory, white,
    /// black, the Look's ink and the accent (each cleaned, and skipping a colour the logo or an earlier
    /// candidate already is), and a light and a dark disc for a round or square mark. Every one without
    /// a backing of its own: each place adds its natural one.
    static func candidateList(shape: LogoShape, palette: LogoPalette) -> [Candidate] {
        let needsClean = shape.hasFlattenedBackground || shape.hasHaze
        let clean = LogoTreatment.Clean(removeBackground: shape.hasFlattenedBackground, clearHaze: shape.hasHaze, trim: needsClean)
        var list = [Candidate(treatment: .original, distance: 0)]
        if needsClean { list.append(Candidate(treatment: LogoTreatment(clean: clean), distance: 0.25)) }
        var seen = [shape.dominant]
        // Neutrals first: they keep the logo's character and do not change with the Look.
        for (colour, rank) in [(LogoTreatment.Colour.ivory, 1.0), (.white, 1), (.black, 1), (.ink, 2), (.accent, 2)] {
            guard let rgb = LogoTreatments.colour(colour, ink: palette.inkColor, accent: palette.accentColor),
                  !seen.contains(where: { $0.distance(to: rgb) <= 12 }) else { continue }
            seen.append(rgb)
            list.append(Candidate(treatment: LogoTreatment(clean: clean, colour: colour),
                                  distance: rank + Double(rgb.distance(to: shape.dominant)) / 255))
        }
        if shape.offersDiscAndPlate {
            list.append(Candidate(treatment: LogoTreatment(clean: clean, backing: .disc(.light)), distance: 3.5))
            list.append(Candidate(treatment: LogoTreatment(clean: clean, backing: .disc(.dark)), distance: 3.6))
        }
        return list
    }

    /// The closest to the original among those that read well; when none does, the top scorer (ties:
    /// the closest to the original).
    private static func best(of scores: [LogoSuggestion.Score], candidates: [Candidate]) -> LogoSuggestion.Score? {
        let distance = Dictionary(candidates.map { ($0.treatment, $0.distance) }, uniquingKeysWith: { a, _ in a })
        func closer(_ a: LogoSuggestion.Score, _ b: LogoSuggestion.Score) -> Bool {
            (distance[a.treatment] ?? 9) < (distance[b.treatment] ?? 9)
        }
        let reading = scores.filter { $0.verdict == .readsWell }
        if !reading.isEmpty { return reading.min(by: closer) }
        return scores.max { a, b in a.score != b.score ? a.score < b.score : closer(b, a) }
    }

    // MARK: Backgrounds

    /// A variant rendered at scoring size, and its mark's alpha placed in it.
    struct Rendered {
        let pixels: LogoBitmap
        let markOrigin: (x: Int, y: Int)
        let padding: CGFloat
        /// The mark alone (before colour and backing): its alpha says which pixels are the mark.
        let mark: LogoBitmap
    }

    /// Clear border around every patch, in scoring px, so a mark that fills its image still has
    /// something around it to be measured against.
    static let margin = 4

    /// One background a place is drawn over.
    final class Scene {
        let backdrop: Int?
        private let draw: (CGSize, CGFloat) -> LogoBitmap
        private var cache: [String: LogoBitmap] = [:]

        init(backdrop: Int?, draw: @escaping (CGSize, CGFloat) -> LogoBitmap) {
            self.backdrop = backdrop
            self.draw = draw
        }

        /// The opaque area under an image of `imageSize` px with `padding` px, with `margin` px around it.
        func patch(imageSize: CGSize, padding: CGFloat) -> LogoBitmap {
            let key = "\(Int(imageSize.width))x\(Int(imageSize.height))p\(padding)"
            if let cached = cache[key] { return cached }
            let patch = draw(imageSize, padding)
            cache[key] = patch
            return patch
        }
    }

    private static func scenes(for place: LogoPlace, layout: Layout, photos: [UIImage], ground: LogoRGB) -> [Scene] {
        let geometry = LayoutGeometry(layout: layout)
        switch place {
        case .corner:
            guard let spot = geometry.logoRect else { return [] }
            return photos.enumerated().map { index, photo in
                Scene(backdrop: index) { size, padding in
                    let drawn = LogoPlacement.rect(imageSize: size, padding: padding, fitting: spot, alignment: .bottomTrailing)
                    return patch(imageSize: size, canvasRect: drawn) { cg in drawPhotos(photo, layout: layout, geometry: geometry, in: cg) }
                }
            }
        case .paper:
            guard let design = layout.design else { return [] }
            let slots = zip(design.panels, geometry.panels).compactMap { panel, rects in rects.logo.map { (panel.alignment, $0) } }
            guard !slots.isEmpty else { return [] }
            let scale: CGFloat = 0.5
            let paper = CompositeRenderer().render(shots: [], layout: layout, overlay: nil, caption: nil, scale: scale)
            return slots.map { alignment, slot in
                Scene(backdrop: nil) { size, _ in
                    // `PrintArtwork.drawLogo` aspect-fits the whole image.
                    let drawn = LogoPlacement.rect(imageSize: size, padding: 0, fitting: slot,
                                                   alignment: alignment == .centre ? .centre : .leading)
                    return patch(imageSize: size, canvasRect: drawn) { _ in paper.draw(in: geometry.canvas) }
                }
            }
        case .start:
            return [Scene(backdrop: nil) { size, _ in flat(ground, imageSize: size) }]
        case .thankYou:
            guard !photos.isEmpty else { return [Scene(backdrop: nil) { size, _ in flat(ground, imageSize: size) }] }
            // Backdrops that dim to nearly the same colour are scored once.
            var colours: [(index: Int, colour: LogoRGB)] = []
            for (index, photo) in photos.enumerated() {
                let mean = meanColour(photo)
                let keep = 1 - thankYouDim
                let dimmed = LogoRGB(r: UInt8(Double(mean.r) * keep), g: UInt8(Double(mean.g) * keep), b: UInt8(Double(mean.b) * keep))
                if !colours.contains(where: { $0.colour.distance(to: dimmed) <= 6 }) { colours.append((index, dimmed)) }
            }
            return colours.map { index, colour in Scene(backdrop: index) { size, _ in flat(colour, imageSize: size) } }
        }
    }

    /// The Layout's canvas colour, white slot borders and each photo slot's centre crop of `photo` (as
    /// the Composite draws a Shot without a focus; tilt ignored), in canvas coordinates.
    private static func drawPhotos(_ photo: UIImage, layout: Layout, geometry: LayoutGeometry, in cg: CGContext) {
        LayoutColor.ui(layout.background.colorHex, fallback: .white).setFill()
        UIRectFill(geometry.canvas)
        for (index, slot) in layout.slots.enumerated() where index < geometry.slots.count {
            let style = layout.style(for: slot)
            if style.borderWidth > 0 || (style.bottomBorderWidth ?? 0) > 0 {
                UIColor.white.setFill()
                UIBezierPath(roundedRect: geometry.slots[index], cornerRadius: max(style.cornerRadius, 0)).fill()
            }
            let rect = geometry.photoRects[index]
            guard photo.size.width > 0, photo.size.height > 0 else { continue }
            let fill = max(rect.width / photo.size.width, rect.height / photo.size.height)
            cg.saveGState()
            cg.clip(to: rect)
            photo.draw(in: CGRect(x: rect.midX - photo.size.width * fill / 2, y: rect.midY - photo.size.height * fill / 2,
                                  width: photo.size.width * fill, height: photo.size.height * fill))
            cg.restoreGState()
        }
    }

    /// What lies under an image of `imageSize` px drawn at `canvasRect` (plus `margin` px around it), at
    /// the image's pixel scale; `draw` paints the canvas in canvas coordinates.
    private static func patch(imageSize: CGSize, canvasRect: CGRect, draw: (CGContext) -> Void) -> LogoBitmap {
        let width = Int(imageSize.width) + 2 * margin, height = Int(imageSize.height) + 2 * margin
        guard canvasRect.width > 0 else { return flat(LogoRGB(r: 255, g: 255, b: 255), imageSize: imageSize) }
        let k = imageSize.width / canvasRect.width
        let m = CGFloat(margin) / k
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            context.interpolationQuality = .medium
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.scaleBy(x: k, y: k)
            context.translateBy(x: -(canvasRect.minX - m), y: -(canvasRect.minY - m))
            UIGraphicsPushContext(context)
            draw(context)
            UIGraphicsPopContext()
        }
        for i in stride(from: 3, to: bytes.count, by: 4) { bytes[i] = 255 }
        return LogoBitmap(width: width, height: height, pixels: bytes)
    }

    private static func flat(_ colour: LogoRGB, imageSize: CGSize) -> LogoBitmap {
        let width = Int(imageSize.width) + 2 * margin, height = Int(imageSize.height) + 2 * margin
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = colour.r; bytes[i + 1] = colour.g; bytes[i + 2] = colour.b
        }
        return LogoBitmap(width: width, height: height, pixels: bytes)
    }

    private static func meanColour(_ image: UIImage) -> LogoRGB {
        guard let bitmap = LogoBitmap(image, maxLongEdge: 24), bitmap.count > 0 else { return LogoRGB(r: 0, g: 0, b: 0) }
        var r = 0, g = 0, b = 0
        for i in 0..<bitmap.count {
            r += Int(bitmap.pixels[i * 4]); g += Int(bitmap.pixels[i * 4 + 1]); b += Int(bitmap.pixels[i * 4 + 2])
        }
        let n = bitmap.count
        return LogoRGB(r: UInt8(r / n), g: UInt8(g / n), b: UInt8(b / n))
    }

    private static func downscaled(_ image: UIImage, to longEdge: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > longEdge else { return image }
        let scale = longEdge / longest
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    // MARK: Measuring

    /// sRGB byte to linear light.
    private static let linear: [Float] = (0..<256).map { v in
        let c = Float(v) / 255
        return c <= 0.03928 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
    }

    /// Side of the cells contrast is measured in, and how far past a cell its surround reaches, in px.
    static let cell = 8
    static let reach = 4
    /// Mark pixels count from this alpha; surround pixels are those under `clearAlpha`.
    static let markAlpha: Float = 0.25
    static let clearAlpha: Float = 0.05
    /// The percentile of cell contrast that stands for the mark: low, so a part that vanishes counts.
    static let contrastPercentile = 0.25

    /// How well `variant` stands out drawn over `patch` (its image at (`margin`, `margin`)), 0…1.
    static func measure(_ variant: Rendered, over patch: LogoBitmap) -> Double {
        let markWidth = variant.mark.width, markHeight = variant.mark.height
        let ox = variant.markOrigin.x + margin, oy = variant.markOrigin.y + margin
        // The region measured: the mark's rect and a ring around it, in patch coordinates.
        let ring = reach + 1
        let x0 = max(0, ox - ring), y0 = max(0, oy - ring)
        let x1 = min(patch.width, ox + markWidth + ring), y1 = min(patch.height, oy + markHeight + ring)
        let w = x1 - x0, h = y1 - y0
        guard w > 0, h > 0 else { return 0 }

        // Summed-area tables, (w + 1) × (h + 1): the mark's alpha-weighted luminance and alpha, and the
        // clear pixels' luminance and count. Any cell's sums are then four lookups.
        let stride = w + 1
        var markLum = [Double](repeating: 0, count: stride * (h + 1))
        var markWeight = markLum, clearLum = markLum, clearCount = markLum
        var busySum = 0.0, busySquares = 0.0, busyCount = 0.0
        let vw = variant.pixels.width, vh = variant.pixels.height
        let patchWidth = patch.width
        patch.pixels.withUnsafeBufferPointer { bg in
        variant.pixels.pixels.withUnsafeBufferPointer { v in
        variant.mark.pixels.withUnsafeBufferPointer { mk in
        linear.withUnsafeBufferPointer { lin in
        markLum.withUnsafeMutableBufferPointer { ml in
        markWeight.withUnsafeMutableBufferPointer { mw in
        clearLum.withUnsafeMutableBufferPointer { cl in
        clearCount.withUnsafeMutableBufferPointer { cc in
            for y in 0..<h {
                let py = y + y0, vy = py - margin, my = py - oy
                var rowML = 0.0, rowMW = 0.0, rowCL = 0.0, rowCC = 0.0
                for x in 0..<w {
                    let px = x + x0
                    let b = (py * patchWidth + px) * 4
                    var r = Float(bg[b]), g = Float(bg[b + 1]), bl = Float(bg[b + 2])
                    let vx = px - margin
                    if vx >= 0, vy >= 0, vx < vw, vy < vh {
                        let i = (vy * vw + vx) * 4
                        let a = Float(v[i + 3]) / 255
                        if a > 0 {
                            r = Float(v[i]) * a + r * (1 - a)
                            g = Float(v[i + 1]) * a + g * (1 - a)
                            bl = Float(v[i + 2]) * a + bl * (1 - a)
                        }
                    }
                    let lum = Double(0.2126 * lin[Int(r + 0.5)] + 0.7152 * lin[Int(g + 0.5)] + 0.0722 * lin[Int(bl + 0.5)])
                    var alpha: Float = 0
                    let mx = px - ox
                    if mx >= 0, my >= 0, mx < markWidth, my < markHeight {
                        alpha = Float(mk[(my * markWidth + mx) * 4 + 3]) / 255
                    }
                    if alpha >= markAlpha {
                        // Weighted by alpha²: a stroke's solid core says what colour the mark reads as
                        // more than its anti-aliased fringe.
                        let weight = Double(alpha * alpha)
                        rowML += lum * weight; rowMW += weight
                    } else if alpha < clearAlpha {
                        rowCL += lum; rowCC += 1
                        busySum += lum; busySquares += lum * lum; busyCount += 1
                    }
                    let o = (y + 1) * stride + x + 1, above = y * stride + x + 1
                    ml[o] = ml[above] + rowML
                    mw[o] = mw[above] + rowMW
                    cl[o] = cl[above] + rowCL
                    cc[o] = cc[above] + rowCC
                }
            }
        }}}}}}}}

        func sum(_ table: [Double], _ ax: Int, _ ay: Int, _ bx: Int, _ by: Int) -> Double {
            table[by * stride + bx] - table[ay * stride + bx] - table[by * stride + ax] + table[ay * stride + ax]
        }
        // Contrast, cell by cell, between the mark and what is right around it.
        var cells: [(contrast: Double, weight: Double)] = []
        var cy = 0
        while cy < h {
            var cx = 0
            let cy1 = min(cy + cell, h)
            while cx < w {
                let cx1 = min(cx + cell, w)
                let weight = sum(markWeight, cx, cy, cx1, cy1)
                if weight >= 0.25 {
                    let ax = max(0, cx - reach), ay = max(0, cy - reach), bx = min(w, cx1 + reach), by = min(h, cy1 + reach)
                    let count = sum(clearCount, ax, ay, bx, by)
                    if count > 0 {
                        let markLum = sum(markLum, cx, cy, cx1, cy1) / weight
                        let aroundLum = sum(clearLum, ax, ay, bx, by) / count
                        cells.append(((max(markLum, aroundLum) + 0.05) / (min(markLum, aroundLum) + 0.05), weight))
                    }
                }
                cx += cell
            }
            cy += cell
        }
        guard !cells.isEmpty else { return 0 }
        cells.sort { $0.contrast < $1.contrast }
        let total = cells.reduce(0) { $0 + $1.weight }
        var seen = 0.0, contrast = cells[cells.count - 1].contrast
        for cell in cells {
            seen += cell.weight
            if seen >= contrastPercentile * total { contrast = cell.contrast; break }
        }
        let mean = busyCount > 0 ? busySum / busyCount : 0
        let deviation = busyCount > 0 ? max(0, busySquares / busyCount - mean * mean).squareRoot() : 0
        return score(contrast: contrast, busyness: deviation)
    }

    /// 0…1 from a contrast ratio (7:1 and up scores 1) and how busy the area is (luminance standard
    /// deviation; 0.2 and up is as busy as it gets). Busyness costs a mark less the more it contrasts.
    static func score(contrast: Double, busyness: Double) -> Double {
        let contrastScore = min(1, max(0, log(contrast) / log(7)))
        let busy = min(1, busyness / 0.2)
        let shrug = max(0, 1 - (contrast - 1) / 9)
        return contrastScore * (1 - 0.4 * busy * shrug)
    }
}
