import CoreGraphics
import UIKit

/// What the Logo lab knows about a logo before it tries any changes: used to pick the candidates
/// (03) and to explain them (05). Measured on a copy no larger than `analysisLongEdge`.
struct LogoShape: Hashable, Sendable {
    /// Width over height of the visible mark (after keying out a flattened background).
    let aspect: Double
    /// The mark's most common colour (ignoring the flattened background and faint pixels).
    let dominant: LogoRGB
    /// The colour of the flattened background, when the logo sits on an opaque, near-uniform one.
    let background: LogoRGB?
    /// Faint pixels away from the mark: what "Clear haze" removes.
    let hasHaze: Bool
    /// Share of the mark's box covered by ink (alpha-weighted, 0…1): a thin script is low (~0.1), a
    /// solid badge high. 03 can use it to expect a thin mark to need more contrast.
    let coverage: Double

    /// Long edge of the copy the analysis runs on.
    static let analysisLongEdge: CGFloat = 400
    /// A mark this close to square (either way) counts as round or square.
    static let roundishAspect = 1.25

    var hasFlattenedBackground: Bool { background != nil }
    var dominantColour: UIColor { dominant.uiColor }
    var dominantLuminance: Double { dominant.luminance }
    /// Roughly round or square: aspect within `roundishAspect` either way.
    var isRoundish: Bool { aspect > 0 && max(aspect, 1 / aspect) <= Self.roundishAspect }
    /// A disc or rounded plate only suits a round or square mark; a wide wordmark is not offered one.
    var offersDiscAndPlate: Bool { isRoundish }

    /// The backings worth offering this mark.
    var offeredBackings: [LogoTreatment.Backing] {
        var backings: [LogoTreatment.Backing] = [.none, .shadow]
        if offersDiscAndPlate { backings += [.disc(.light), .disc(.dark), .plate(.light), .plate(.dark)] }
        backings.append(.halo)
        return backings
    }

    static func analyse(_ image: UIImage) -> LogoShape {
        guard let bitmap = LogoBitmap(image, maxLongEdge: analysisLongEdge) else {
            return LogoShape(aspect: 1, dominant: LogoRGB(r: 0, g: 0, b: 0), background: nil, hasHaze: false, coverage: 0)
        }
        let background = LogoAnalysis.flattenedBackground(of: bitmap)
        var mark = bitmap
        if let background { LogoAnalysis.keyOut(background, in: &mark) }

        // Haze is judged on the copy at analysis size; the reach scales so an edge stays an edge.
        let hazeCount = LogoAnalysis.hazeCount(mark, reach: 2)
        let hasHaze = hazeCount >= max(20, mark.count / 500)

        var clean = mark
        LogoAnalysis.clearHaze(in: &clean)
        guard let box = clean.visibleBox() else {
            return LogoShape(aspect: 1, dominant: background ?? LogoRGB(r: 0, g: 0, b: 0), background: background,
                             hasHaze: hasHaze, coverage: 0)
        }
        let boxWidth = box.maxX - box.minX + 1, boxHeight = box.maxY - box.minY + 1

        // Dominant colour: the fullest 4-bit-per-channel bucket among clearly visible pixels.
        var buckets: [Int: (weight: Double, r: Double, g: Double, b: Double)] = [:]
        var ink = 0.0
        for y in box.minY...box.maxY {
            for x in box.minX...box.maxX {
                let i = (y * clean.width + x) * 4
                let a = Double(clean.pixels[i + 3]) / 255
                ink += a
                guard a >= 0.5 else { continue }
                let r = clean.pixels[i], g = clean.pixels[i + 1], b = clean.pixels[i + 2]
                let key = Int(r >> 4) << 8 | Int(g >> 4) << 4 | Int(b >> 4)
                var entry = buckets[key] ?? (0, 0, 0, 0)
                entry.weight += a; entry.r += Double(r) * a; entry.g += Double(g) * a; entry.b += Double(b) * a
                buckets[key] = entry
            }
        }
        let dominant: LogoRGB
        if let top = buckets.values.max(by: { $0.weight < $1.weight }), top.weight > 0 {
            dominant = LogoRGB(r: UInt8((top.r / top.weight).rounded()), g: UInt8((top.g / top.weight).rounded()),
                               b: UInt8((top.b / top.weight).rounded()))
        } else {
            dominant = LogoRGB(r: 0, g: 0, b: 0)
        }
        return LogoShape(aspect: Double(boxWidth) / Double(boxHeight), dominant: dominant, background: background,
                         hasHaze: hasHaze, coverage: ink / Double(boxWidth * boxHeight))
    }
}
