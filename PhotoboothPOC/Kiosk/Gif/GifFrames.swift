import CoreGraphics
import CoreImage

/// The Capture Card's frame is 16:9 but the A7 III's picture is 3:2, so HDMI frames carry black
/// bars at the sides. GIFs crop them off.
enum GifFrames {
    /// Crops black side bars, measured on the first frame, from every frame. Frames without bars
    /// (wider than 2% each side) come back unchanged.
    static func trimmingSideBars(_ frames: [CGImage]) -> [CGImage] {
        guard let first = frames.first, let inset = sideBarWidth(of: first) else { return frames }
        return frames.map { frame in
            let scale = Double(frame.width) / Double(first.width)
            let x = Int((Double(inset) * scale).rounded())
            let rect = CGRect(x: x, y: 0, width: frame.width - 2 * x, height: frame.height)
            return frame.cropping(to: rect) ?? frame
        }
    }

    /// The frame with the most fine detail, so a pose isn't taken from a frame caught mid-focus or in
    /// motion blur. Ties go to the earliest frame. No torn-frame guard (see `pose(from:maxWidth:)`).
    static func sharpest(_ frames: [CGImage]) -> CGImage? {
        let scores = frames.map(sharpness(of:))
        return sharpestIndex(scores, skipping: []).map { frames[$0] }
    }

    /// Variance of the Laplacian of a 640 px grayscale copy: higher means more fine detail.
    static func sharpness(of image: CGImage) -> Double { measure(image)?.sharpness ?? 0 }

    // MARK: - Stop-motion pose

    /// The Stop-motion pose from one burst: torn frames dropped, the sharpest of the rest kept, no
    /// wider than `maxWidth` (never enlarged). Each frame is measured once, on one 640 px grey copy.
    /// Runs off the main actor (`LiveGifCamera`).
    static func pose(from burst: [CGImage], maxWidth: CGFloat = 1280) -> CGImage? {
        let measures = burst.map(measure)
        let torn = tornFrames(measures)
        guard let best = sharpestIndex(measures.map { $0?.sharpness ?? 0 }, skipping: torn) else { return nil }
        let image = burst[best]
        guard CGFloat(image.width) > maxWidth else { return image }
        return GIFMaker.downscale(CIImage(cgImage: image), maxWidth: maxWidth) ?? image
    }

    /// One frame's scores, both from the same 640 px grey copy.
    struct Measure {
        /// Variance of the Laplacian.
        var sharpness: Double
        /// Row-to-row change in vertical bands: `steps[y * bands + b]` is the mean |Δ| (0–255)
        /// between rows y and y + 1 across band b.
        var steps: [Float]
        var rows: Int
    }

    /// Vertical bands for the row profile: a tear shows where things moved, not across the whole width.
    static let bands = 8
    /// Tear tuning, from synthetic frames (not yet calibrated on the real camera). Each
    /// row's change is summed over ±`seamWindow` rows and compared with the burst's median there. A
    /// row is a seam when at least `seamBands` bands beat the median by more than `seamThreshold`
    /// grey levels, and by `seamContrast` times the frame's other strong rows (its 90th percentile).
    static let seamWindow = 3
    static let seamThreshold: Float = 20
    static let seamContrast: Float = 3
    static let seamBands = 3

    /// Indices of frames that look torn: a cheap MS2109 card splices two frames on movement
    /// (`HDMICapture`), which leaves one row where the picture jumps. The test is relative to the
    /// burst: a real horizontal edge (a table, shoulders) is in every frame at the same row, a tear
    /// in one. A frame sharper than the rest has more change at every edge, so only one row standing
    /// far out from the frame's other rows counts; summing over a few rows keeps blur, which spreads
    /// an edge over rows, from moving its change around. Needs three frames for a median; never
    /// rejects the whole burst.
    static func tornFrames(_ measures: [Measure?]) -> Set<Int> {
        let found = measures.compactMap { $0 }
        guard found.count == measures.count, found.count >= 3, let rows = found.first?.rows,
              rows > 4 * seamWindow + 2, found.allSatisfy({ $0.rows == rows }) else { return [] }
        let n = found.count, cells = rows * bands
        let windowed = found.map { windowedSteps($0.steps, rows: rows) }
        var baseline = [Float](repeating: 0, count: cells)
        var column = [Float](repeating: 0, count: n)
        for cell in 0..<cells {
            for f in 0..<n { column[f] = windowed[f][cell] }
            column.sort()
            baseline[cell] = column[n / 2]
        }
        var torn: Set<Int> = []
        var rowScore = [Float](repeating: 0, count: rows)
        var bandExcess = [Float](repeating: 0, count: bands)
        var rest: [Float] = []
        rest.reserveCapacity(rows)
        for f in 0..<n {
            // Each row's excess over the burst that at least `seamBands` bands reach.
            for y in 0..<rows {
                for b in 0..<bands { bandExcess[b] = windowed[f][y * bands + b] - baseline[y * bands + b] }
                bandExcess.sort(by: >)
                rowScore[y] = bandExcess[seamBands - 1]
            }
            var peakRow = 0
            for y in 1..<rows where rowScore[y] > rowScore[peakRow] { peakRow = y }
            let peak = rowScore[peakRow]
            guard peak > seamThreshold else { continue }
            rest.removeAll(keepingCapacity: true)
            for y in 0..<rows where abs(y - peakRow) > seamWindow { rest.append(rowScore[y]) }
            rest.sort()
            let background = rest[Int(Float(rest.count - 1) * 0.9)]
            if peak > seamContrast * max(background, 1) { torn.insert(f) }
        }
        return torn.count == n ? [] : torn
    }

    /// Each row's change summed over ±`seamWindow` rows, per band.
    private static func windowedSteps(_ steps: [Float], rows: Int) -> [Float] {
        var out = [Float](repeating: 0, count: steps.count)
        steps.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                for y in 0..<rows {
                    let lo = max(0, y - seamWindow), hi = min(rows - 1, y + seamWindow)
                    for b in 0..<bands {
                        var total: Float = 0
                        for k in lo...hi { total += s[k * bands + b] }
                        o[y * bands + b] = total
                    }
                }
            }
        }
        return out
    }

    /// The highest score not in `skipping`; ties go to the earliest.
    private static func sharpestIndex(_ scores: [Double], skipping: Set<Int>) -> Int? {
        var best: Int?
        for index in scores.indices where !skipping.contains(index) {
            if best.map({ scores[index] > scores[$0] }) ?? true { best = index }
        }
        return best
    }

    /// Draws one 640 px grey copy and scores it. Nil if it can't be drawn.
    static func measure(_ image: CGImage) -> Measure? {
        let w = 640, h = max(3, Int((Double(image.height) * Double(w) / Double(image.width)).rounded()))
        var pixels = [UInt8](repeating: 0, count: w * h)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        let rows = h - 1, bandWidth = w / bands
        var steps = [Float](repeating: 0, count: rows * bands)
        var sum = 0, sumSquares = 0
        pixels.withUnsafeBufferPointer { p in
            for y in 1..<(h - 1) {
                for x in 1..<(w - 1) {
                    let i = y * w + x
                    let laplacian = 4 * Int(p[i]) - Int(p[i - 1]) - Int(p[i + 1]) - Int(p[i - w]) - Int(p[i + w])
                    sum += laplacian
                    sumSquares += laplacian * laplacian
                }
            }
            steps.withUnsafeMutableBufferPointer { out in
                for y in 0..<rows {
                    let row = y * w
                    for b in 0..<bands {
                        var total = 0
                        for x in (b * bandWidth)..<((b + 1) * bandWidth) {
                            total += abs(Int(p[row + w + x]) - Int(p[row + x]))
                        }
                        out[y * bands + b] = Float(total) / Float(bandWidth)
                    }
                }
            }
        }
        let n = Double((w - 2) * (h - 2))
        let mean = Double(sum) / n
        return Measure(sharpness: Double(sumSquares) / n - mean * mean, steps: steps, rows: rows)
    }

    /// The width of matching black bars at both sides, or nil when there are none.
    static func sideBarWidth(of image: CGImage, threshold: Double = 0.06) -> Int? {
        let w = 200, h = max(1, Int(Double(image.height) * 200 / Double(image.width)))
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        func columnLuma(_ x: Int) -> Double {
            var total = 0.0
            for y in 0..<h {
                let i = (y * w + x) * 4
                total += (0.299 * Double(pixels[i]) + 0.587 * Double(pixels[i + 1]) + 0.114 * Double(pixels[i + 2])) / 255
            }
            return total / Double(h)
        }
        var left = 0
        while left < w / 4, columnLuma(left) < threshold { left += 1 }
        var right = 0
        while right < w / 4, columnLuma(w - 1 - right) < threshold { right += 1 }
        let bar = min(left, right)
        guard bar >= 4 else { return nil } // 2% of 200
        // Back off one sample column so no dark edge is left behind.
        return Int((Double(bar + 1) / Double(w) * Double(image.width)).rounded())
    }
}
