import CoreGraphics
import UIKit

/// A rendered logo variant and where the mark sits in it.
struct LogoRendering {
    /// Scale 1, transparent where nothing is drawn; ready for `pngData()`.
    let image: UIImage
    /// The (cleaned, trimmed) mark's rect inside `image`, in its pixels. For a disc or plate this is
    /// the mark on the backing, not the backing.
    let markRect: CGRect
    /// The clear margin added on every side for a baked shadow, a halo, or a disc's or plate's own
    /// shadow, in pixels: what lies outside everything drawn solid. Zero for `.none`. Equal on all four
    /// sides, so the mark stays centred. For a disc or plate the mark sits a further margin in, on the
    /// backing (`markRect`).
    let padding: CGFloat
}

/// The Logo lab's changes to a logo, drawn on the device: pure, offline, from the
/// original every time. Order: clean (key out a flattened background, clear haze, trim), colour, backing.
///
/// **Padding.** A backing that reaches past the mark (`.shadow`, `.halo`, and the faint shadow under a
/// disc or plate) is baked into the image with an equal clear margin on every side, so the mark stays
/// centred. A caller that wants the *mark* to fill a spot (as `CompositeRenderer.drawCornerLogo` does)
/// aspect-fits the image and accepts the mark shrinking by `2 × padding / long edge`, or grows its rect by
/// `padding × fit scale` on each side first. `renderWithLayout` returns the padding and the mark's rect;
/// `shadowPaddingFraction` gives the shadow's ahead of time.
enum LogoTreatments {
    /// Ivory, the colour that rescued the thin purple script over a dark bookcase.
    static let ivory = LogoRGB(r: 0xFA, g: 0xF5, b: 0xEB)
    /// The dark tone of a disc, plate or halo.
    static let darkTone = LogoRGB(r: 0x1F, g: 0x1D, b: 0x1B)

    /// `CompositeRenderer.drawCornerLogo`'s shadow: offset (0, 2), blur 14, black at 35%, in print pixels.
    static let cornerShadowOffset: CGFloat = 2
    static let cornerShadowBlur: CGFloat = 14
    static let cornerShadowOpacity: CGFloat = 0.35
    /// The mark's long edge, in print pixels, at which the baked shadow matches the corner's exactly
    /// (built-in corner spots are about 360 × 320). Drawn larger or smaller, the shadow scales with it.
    static let shadowReferenceLongEdge: CGFloat = 360
    /// The `.shadow` backing's padding, as a fraction of the mark's long edge.
    static let shadowPaddingFraction: CGFloat = (cornerShadowBlur + cornerShadowOffset + 1) / shadowReferenceLongEdge

    /// The `.shadow` backing's padding for a mark whose long edge is `long` px.
    static func shadowPadding(markLongEdge long: CGFloat) -> CGFloat { (long * shadowPaddingFraction).rounded(.up) }

    /// A disc's or plate's own faint shadow, for a backing whose long edge is `long` px, and the padding it needs.
    static func backingShadow(backingLongEdge long: CGFloat) -> (blur: CGFloat, offset: CGFloat, padding: CGFloat) {
        let blur = 0.03 * long, offset = 0.008 * long
        return (blur, offset, (blur + offset + 1).rounded(.up))
    }

    /// The halo's width for a mark whose long edge is `long` px; its padding is one more.
    static func haloRadius(markLongEdge long: CGFloat) -> Int { max(2, Int((0.012 * long).rounded())) }

    static func render(original: UIImage, treatment: LogoTreatment, ink: UIColor, accent: UIColor?) -> UIImage {
        renderWithLayout(original: original, treatment: treatment, ink: ink, accent: accent).image
    }

    static func renderWithLayout(original: UIImage, treatment: LogoTreatment, ink: UIColor,
                                 accent: UIColor?) -> LogoRendering {
        let size = CGSize(width: original.size.width * original.scale, height: original.size.height * original.scale)
        if treatment == .original {
            return LogoRendering(image: original, markRect: CGRect(origin: .zero, size: size), padding: 0)
        }
        guard var bitmap = LogoBitmap(original) else {
            return LogoRendering(image: original, markRect: CGRect(origin: .zero, size: size), padding: 0)
        }

        if treatment.clean.removeBackground, let background = LogoAnalysis.flattenedBackground(of: bitmap) {
            LogoAnalysis.keyOut(background, in: &bitmap)
        }
        if treatment.clean.clearHaze {
            LogoAnalysis.clearHaze(in: &bitmap)
        }
        if let target = colour(treatment.colour, ink: ink, accent: accent) {
            recolour(&bitmap, to: target)
        }

        var mark = bitmap.image()
        if treatment.clean.trim {
            mark = HostLogoImport.trimmed(mark)
        }
        return back(mark, with: treatment.backing)
    }

    /// The colour every visible pixel takes, or nil to keep the logo's own colours.
    static func colour(_ colour: LogoTreatment.Colour, ink: UIColor, accent: UIColor?) -> LogoRGB? {
        switch colour {
        case .original: nil
        case .ivory: ivory
        case .white: LogoRGB(r: 255, g: 255, b: 255)
        case .black: LogoRGB(r: 0, g: 0, b: 0)
        case .ink: LogoRGB(ink)
        case .accent: accent.map(LogoRGB.init)
        case .custom(let hex): LogoRGB(hex: hex)
        }
    }

    // MARK: Colour

    /// Every pixel takes `target`; alpha is kept, so fine strokes stay as smooth as they were.
    static func recolour(_ bitmap: inout LogoBitmap, to target: LogoRGB) {
        bitmap.pixels.withUnsafeMutableBufferPointer { p in
            for i in stride(from: 0, to: p.count, by: 4) {
                p[i] = target.r; p[i + 1] = target.g; p[i + 2] = target.b
            }
        }
    }

    // MARK: Backing

    private static func renderer(_ size: CGSize) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format)
    }

    private static func back(_ mark: UIImage, with backing: LogoTreatment.Backing) -> LogoRendering {
        let markSize = CGSize(width: mark.size.width * mark.scale, height: mark.size.height * mark.scale)
        let long = max(markSize.width, markSize.height)
        switch backing {
        case .none:
            if mark.scale == 1 { return LogoRendering(image: mark, markRect: CGRect(origin: .zero, size: markSize), padding: 0) }
            let image = renderer(markSize).image { _ in mark.draw(in: CGRect(origin: .zero, size: markSize)) }
            return LogoRendering(image: image, markRect: CGRect(origin: .zero, size: markSize), padding: 0)

        case .shadow:
            let k = long / shadowReferenceLongEdge
            let pad = shadowPadding(markLongEdge: long)
            let markRect = CGRect(x: pad, y: pad, width: markSize.width, height: markSize.height)
            let image = renderer(CGSize(width: markSize.width + 2 * pad, height: markSize.height + 2 * pad)).image { context in
                // The same call as the corner, scaled with the mark.
                context.cgContext.setShadow(offset: CGSize(width: 0, height: cornerShadowOffset * k),
                                            blur: cornerShadowBlur * k,
                                            color: UIColor.black.withAlphaComponent(cornerShadowOpacity).cgColor)
                mark.draw(in: markRect)
            }
            return LogoRendering(image: image, markRect: markRect, padding: pad)

        case .disc(let tone), .plate(let tone):
            let isDisc = if case .disc = backing { true } else { false }
            // A disc's margin follows the mark's size; a plate's its short edge, so a wide mark keeps its shape.
            let margin = isDisc ? (0.10 * long).rounded() : (0.2 * min(markSize.width, markSize.height)).rounded()
            let backingSize: CGSize
            if isDisc {
                let radius = LogoBitmap(mark).map(contentRadius) ?? hypot(markSize.width, markSize.height) / 2
                let diameter = (2 * (radius + margin)).rounded(.up)
                backingSize = CGSize(width: diameter, height: diameter)
            } else {
                backingSize = CGSize(width: markSize.width + 2 * margin, height: markSize.height + 2 * margin)
            }
            let backingLong = max(backingSize.width, backingSize.height)
            let (blur, offset, pad) = backingShadow(backingLongEdge: backingLong)
            let backingRect = CGRect(x: pad, y: pad, width: backingSize.width, height: backingSize.height)
            let markRect = CGRect(x: (backingRect.midX - markSize.width / 2).rounded(),
                                  y: (backingRect.midY - markSize.height / 2).rounded(),
                                  width: markSize.width, height: markSize.height)
            let fill = (tone == .light ? ivory : darkTone).uiColor
            let canvas = CGSize(width: backingSize.width + 2 * pad, height: backingSize.height + 2 * pad)
            let image = renderer(canvas).image { context in
                let cg = context.cgContext
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: offset), blur: blur,
                             color: UIColor.black.withAlphaComponent(0.2).cgColor)
                fill.setFill()
                let path = isDisc
                    ? UIBezierPath(ovalIn: backingRect)
                    : UIBezierPath(roundedRect: backingRect, cornerRadius: 0.16 * min(backingSize.width, backingSize.height))
                path.fill()
                cg.restoreGState()
                mark.draw(in: markRect)
            }
            return LogoRendering(image: image, markRect: markRect, padding: pad)

        case .halo:
            guard let bitmap = LogoBitmap(mark) else {
                return LogoRendering(image: mark, markRect: CGRect(origin: .zero, size: markSize), padding: 0)
            }
            let radius = haloRadius(markLongEdge: long)
            let haloed = halo(bitmap, radius: radius)
            let pad = CGFloat(radius + 1)
            return LogoRendering(image: haloed.image(),
                                 markRect: CGRect(x: pad, y: pad, width: markSize.width, height: markSize.height), padding: pad)
        }
    }

    /// Distance from the mark's centre to its farthest visible pixel.
    private static func contentRadius(_ bitmap: LogoBitmap) -> CGFloat {
        let cx = Double(bitmap.width) / 2, cy = Double(bitmap.height) / 2
        var farthest = 0.0
        for y in 0..<bitmap.height {
            let dy = Double(y) + 0.5 - cy
            let row = y * bitmap.width
            for x in 0..<bitmap.width where bitmap.pixels[(row + x) * 4 + 3] > 8 {
                let dx = Double(x) + 0.5 - cx
                farthest = max(farthest, dx * dx + dy * dy)
            }
        }
        return CGFloat(farthest.squareRoot())
    }

    /// The mark over an outline of its own shape grown by `radius` px, in a colour that contrasts with
    /// the mark (dark behind a light mark, ivory behind a dark one), with `radius + 1` px of padding.
    static func halo(_ mark: LogoBitmap, radius: Int) -> LogoBitmap {
        let pad = radius + 1
        let width = mark.width + 2 * pad, height = mark.height + 2 * pad
        // Chamfer (3-4) distance, in thirds of a pixel, from the mark's solid pixels.
        let far = Int32.max / 2
        var distance = [Int32](repeating: far, count: width * height)
        var weightedLuminance = 0.0, totalAlpha = 0.0
        for y in 0..<mark.height {
            for x in 0..<mark.width {
                let i = (y * mark.width + x) * 4
                let a = mark.pixels[i + 3]
                if a >= 128 { distance[(y + pad) * width + x + pad] = 0 }
                if a > 0 {
                    let rgb = LogoRGB(r: mark.pixels[i], g: mark.pixels[i + 1], b: mark.pixels[i + 2])
                    weightedLuminance += rgb.luminance * Double(a)
                    totalAlpha += Double(a)
                }
            }
        }
        distance.withUnsafeMutableBufferPointer { d in
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * width + x
                    var v = d[i]
                    if x > 0 { v = min(v, d[i - 1] + 3) }
                    if y > 0 {
                        v = min(v, d[i - width] + 3)
                        if x > 0 { v = min(v, d[i - width - 1] + 4) }
                        if x < width - 1 { v = min(v, d[i - width + 1] + 4) }
                    }
                    d[i] = v
                }
            }
            for y in stride(from: height - 1, through: 0, by: -1) {
                for x in stride(from: width - 1, through: 0, by: -1) {
                    let i = y * width + x
                    var v = d[i]
                    if x < width - 1 { v = min(v, d[i + 1] + 3) }
                    if y < height - 1 {
                        v = min(v, d[i + width] + 3)
                        if x < width - 1 { v = min(v, d[i + width + 1] + 4) }
                        if x > 0 { v = min(v, d[i + width - 1] + 4) }
                    }
                    d[i] = v
                }
            }
        }
        let markIsLight = totalAlpha > 0 && weightedLuminance / totalAlpha > 0.4
        let haloColour = markIsLight ? darkTone : ivory
        var out = [UInt8](repeating: 0, count: width * height * 4)
        let r = Double(radius)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                let d = Double(distance[y * width + x]) / 3
                let haloAlpha = min(max(r + 0.5 - d, 0), 1)
                var mr = 0.0, mg = 0.0, mb = 0.0, ma = 0.0
                let mx = x - pad, my = y - pad
                if mx >= 0, my >= 0, mx < mark.width, my < mark.height {
                    let i = (my * mark.width + mx) * 4
                    mr = Double(mark.pixels[i]); mg = Double(mark.pixels[i + 1]); mb = Double(mark.pixels[i + 2])
                    ma = Double(mark.pixels[i + 3]) / 255
                }
                // Mark over halo, straight alpha.
                let a = ma + haloAlpha * (1 - ma)
                guard a > 0 else { continue }
                let hw = haloAlpha * (1 - ma)
                out[o] = UInt8(((mr * ma + Double(haloColour.r) * hw) / a).rounded())
                out[o + 1] = UInt8(((mg * ma + Double(haloColour.g) * hw) / a).rounded())
                out[o + 2] = UInt8(((mb * ma + Double(haloColour.b) * hw) / a).rounded())
                out[o + 3] = UInt8((a * 255).rounded())
            }
        }
        return LogoBitmap(width: width, height: height, pixels: out)
    }
}

/// Pixel tests behind both the clean step and `LogoShape`.
enum LogoAnalysis {
    /// A border pixel this close (per channel) to the background colour counts as background.
    static let backgroundTolerance = 24
    /// Haze: visible-ish pixels at or under this alpha (10%) that sit away from the mark.
    static let hazeAlpha: UInt8 = 25
    /// Pixels at or under this alpha (2.4%) are cleared wherever they are: nothing anyone can see.
    static let dustAlpha: UInt8 = 6
    /// A pixel at or above this alpha is part of the mark; haze near one is its edge, not haze.
    static let markAlpha: UInt8 = 48
    /// How near, in px of the image being cleaned, counts as the mark's edge (its anti-aliasing).
    static let edgeReach = 1

    /// The colour of a flattened background: the image's border is opaque and one near-uniform colour.
    /// Nil for a logo on transparency, or a picture that runs edge to edge.
    static func flattenedBackground(of bitmap: LogoBitmap) -> LogoRGB? {
        var border: [Int] = []
        let w = bitmap.width, h = bitmap.height
        guard w >= 3, h >= 3 else { return nil }
        let step = max(1, (2 * (w + h)) / 2000)
        for x in stride(from: 0, to: w, by: step) { border.append(x); border.append((h - 1) * w + x) }
        for y in stride(from: 1, to: h - 1, by: step) { border.append(y * w); border.append(y * w + w - 1) }
        var opaque = 0
        var reds: [UInt8] = [], greens: [UInt8] = [], blues: [UInt8] = []
        for index in border {
            let i = index * 4
            if bitmap.pixels[i + 3] >= 250 { opaque += 1 }
            reds.append(bitmap.pixels[i]); greens.append(bitmap.pixels[i + 1]); blues.append(bitmap.pixels[i + 2])
        }
        guard Double(opaque) >= 0.98 * Double(border.count) else { return nil }
        func median(_ values: [UInt8]) -> UInt8 { values.sorted()[values.count / 2] }
        let background = LogoRGB(r: median(reds), g: median(greens), b: median(blues))
        let matching = border.filter { index in
            let i = index * 4
            return LogoRGB(r: bitmap.pixels[i], g: bitmap.pixels[i + 1], b: bitmap.pixels[i + 2])
                .distance(to: background) <= backgroundTolerance
        }.count
        return Double(matching) >= 0.9 * Double(border.count) ? background : nil
    }

    /// How much of a pixel is not `background`, 0…1 (colour-to-alpha), with near-background noise
    /// (JPEG grain, paper texture) floored to zero and the rest stretched back to 0…1: a soft edge.
    @inline(__always)
    static func keyAlpha(r: UInt8, g: UInt8, b: UInt8, background bg: LogoRGB) -> Double {
        soften(rawKeyAlpha(r: r, g: g, b: b, background: bg))
    }

    @inline(__always)
    static func soften(_ raw: Double) -> Double {
        let floor = 0.06
        return raw <= floor ? 0 : min(1, (raw - floor) / (1 - floor))
    }

    /// The least alpha at which some colour laid over `bg` gives this pixel (GIMP's colour-to-alpha).
    @inline(__always)
    static func rawKeyAlpha(r: UInt8, g: UInt8, b: UInt8, background bg: LogoRGB) -> Double {
        func channel(_ c: UInt8, _ k: UInt8) -> Double {
            let c = Double(c), k = Double(k)
            if c > k { return k < 255 ? (c - k) / (255 - k) : 0 }
            if c < k { return k > 0 ? (k - c) / k : 0 }
            return 0
        }
        return max(channel(r, bg.r), channel(g, bg.g), channel(b, bg.b))
    }

    /// Keys `background` out of the whole image: every pixel loses the part of it that is background, and
    /// its colour is un-blended from it, so anti-aliased edges keep the mark's colour rather than a pale
    /// fringe. Applied everywhere, not only from the border: the counters of letters and the inside of a
    /// ring were flattened onto the same background.
    ///
    /// Plain colour-to-alpha would also make a solid mark part-transparent (a mid purple on white is only
    /// 83% "not white"), so alpha is measured against the mark's own solid pixels: the 90th percentile of
    /// how far pixels are from the background counts as fully opaque. A logo with a much paler second
    /// colour keeps that part a little translucent.
    static func keyOut(_ background: LogoRGB, in bitmap: inout LogoBitmap) {
        var histogram = [Int](repeating: 0, count: 256)
        bitmap.pixels.withUnsafeBufferPointer { p in
            for i in stride(from: 0, to: p.count, by: 4) {
                let raw = rawKeyAlpha(r: p[i], g: p[i + 1], b: p[i + 2], background: background)
                if soften(raw) > 0 { histogram[Int((raw * 255).rounded())] += 1 }
            }
        }
        let total = histogram.reduce(0, +)
        var solid = 1.0
        if total > 0 {
            var seen = 0
            for level in 0..<256 {
                seen += histogram[level]
                if seen * 10 >= total * 9 { solid = max(Double(level) / 255, 0.2); break }
            }
        }
        bitmap.pixels.withUnsafeMutableBufferPointer { p in
            for i in stride(from: 0, to: p.count, by: 4) {
                let raw = rawKeyAlpha(r: p[i], g: p[i + 1], b: p[i + 2], background: background)
                let scaled = min(1, raw / solid)
                let a = soften(scaled)
                if a <= 0 { p[i] = 0; p[i + 1] = 0; p[i + 2] = 0; p[i + 3] = 0; continue }
                // The colour that, laid over the background at the scaled alpha, gives this pixel.
                func unblend(_ c: UInt8, _ k: UInt8) -> UInt8 {
                    UInt8(min(max((Double(k) + (Double(c) - Double(k)) / scaled).rounded(), 0), 255))
                }
                p[i] = unblend(p[i], background.r)
                p[i + 1] = unblend(p[i + 1], background.g)
                p[i + 2] = unblend(p[i + 2], background.b)
                p[i + 3] = UInt8((Double(p[i + 3]) * a).rounded())
            }
        }
    }

    /// Pixels at or above `markAlpha`, grown by `reach` px (a square), as a mask.
    static func nearMark(_ bitmap: LogoBitmap, reach: Int) -> [Bool] {
        let w = bitmap.width, h = bitmap.height
        var rows = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            var lastSolid = Int.min / 2
            var nextSolid = [Int](repeating: Int.max / 2, count: w)
            var upcoming = Int.max / 2
            for x in stride(from: w - 1, through: 0, by: -1) {
                if bitmap.pixels[(y * w + x) * 4 + 3] >= markAlpha { upcoming = x }
                nextSolid[x] = upcoming
            }
            for x in 0..<w {
                if bitmap.pixels[(y * w + x) * 4 + 3] >= markAlpha { lastSolid = x }
                rows[y * w + x] = x - lastSolid <= reach || nextSolid[x] - x <= reach
            }
        }
        var mask = [Bool](repeating: false, count: w * h)
        for x in 0..<w {
            var lastSolid = Int.min / 2
            var nextSolid = [Int](repeating: Int.max / 2, count: h)
            var upcoming = Int.max / 2
            for y in stride(from: h - 1, through: 0, by: -1) {
                if rows[y * w + x] { upcoming = y }
                nextSolid[y] = upcoming
            }
            for y in 0..<h {
                if rows[y * w + x] { lastSolid = y }
                mask[y * w + x] = y - lastSolid <= reach || nextSolid[y] - y <= reach
            }
        }
        return mask
    }

    /// Number of haze pixels: faint (alpha 1…`hazeAlpha`) and away from the mark's edge.
    static func hazeCount(_ bitmap: LogoBitmap, reach: Int = edgeReach) -> Int {
        let near = nearMark(bitmap, reach: reach)
        var count = 0
        for index in 0..<bitmap.count {
            let a = bitmap.pixels[index * 4 + 3]
            if a > 0, a <= hazeAlpha, !near[index] { count += 1 }
        }
        return count
    }

    /// Clears haze (faint pixels away from the mark) and dust (pixels nobody can see), leaving the
    /// mark's own soft edges.
    static func clearHaze(in bitmap: inout LogoBitmap) {
        let near = nearMark(bitmap, reach: edgeReach)
        for index in 0..<bitmap.count {
            let i = index * 4
            let a = bitmap.pixels[i + 3]
            guard a > 0 else { continue }
            if a <= dustAlpha || (a <= hazeAlpha && !near[index]) {
                bitmap.pixels[i] = 0; bitmap.pixels[i + 1] = 0; bitmap.pixels[i + 2] = 0; bitmap.pixels[i + 3] = 0
            }
        }
    }
}
