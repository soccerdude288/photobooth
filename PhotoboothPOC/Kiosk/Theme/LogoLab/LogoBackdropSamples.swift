import CoreGraphics
import Foundation

/// The Logo lab's built-in hard cases: backgrounds a host logo tends to get lost on. Drawn here in
/// code at launch from fixed seeds (no bundled or stock photos), so we own them outright and every
/// booth draws the same pixels. Each is a 1200×800 landscape, like a downscaled Shot.
enum LogoBackdropSample: String, CaseIterable, Sendable {
    /// Dark brown uprights and shelves, rows of dark book spines, wood grain.
    case darkBookcase
    /// A large near-white area with soft folds, against a warm wall.
    case whiteOutfit
    /// A window blown out to white, fading to a dim room, with its frame bars.
    case brightWindow
    /// Small multicoloured checks and stripes: busy at logo size.
    case busyPattern
    /// A large near-black area with faint folds, against a warm wall.
    case blackOutfit
    /// A plain mid-grey wall with a little mottling.
    case greyWall

    /// Plain words for the backdrop strip.
    var name: String {
        switch self {
        case .darkBookcase: "Dark bookcase"
        case .whiteOutfit: "White outfit"
        case .brightWindow: "Bright window"
        case .busyPattern: "Busy pattern"
        case .blackOutfit: "Black outfit"
        case .greyWall: "Grey wall"
        }
    }

    static let width = 1200
    static let height = 800

    /// Every sample as a backdrop, drawn on first use and kept for the launch.
    @MainActor static var rendered: [LogoBackdrop] {
        if let cache { return cache }
        let drawn = allCases.compactMap { sample in
            sample.image().map { LogoBackdrop(id: "sample-\(sample.rawValue)", source: .sample(sample), name: sample.name, image: $0) }
        }
        cache = drawn
        return drawn
    }

    @MainActor private static var cache: [LogoBackdrop]?

    /// Draws the samples off the main actor and keeps them, so the first `rendered` (about 3 s in a
    /// Debug build) doesn't hold up the Logo lab's screen.
    @MainActor static func prepare() async {
        guard cache == nil else { return }
        let drawn = await Task.detached(priority: .userInitiated) {
            UncheckedBox(allCases.compactMap { sample in sample.image().map { (sample, $0) } })
        }.value
        guard cache == nil else { return }
        cache = drawn.value.map { sample, image in
            LogoBackdrop(id: "sample-\(sample.rawValue)", source: .sample(sample), name: sample.name, image: image)
        }
    }

    /// Draws this sample.
    nonisolated func image() -> CGImage? {
        var canvas = SampleCanvas(width: Self.width, height: Self.height)
        switch self {
        case .darkBookcase: canvas.drawBookcase()
        case .whiteOutfit: canvas.drawOutfit(base: 0.95, foldDepth: 0.10)
        case .brightWindow: canvas.drawWindow()
        case .busyPattern: canvas.drawBusyPattern()
        case .blackOutfit: canvas.drawOutfit(base: 0.07, foldDepth: -0.05)
        case .greyWall: canvas.drawGreyWall()
        }
        return canvas.makeImage()
    }
}

/// An RGB pixel buffer the samples paint into, 0...1 per channel.
private struct SampleCanvas {
    let width: Int
    let height: Int
    private var pixels: [UInt8]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 255, count: width * height * 4)
    }

    mutating func set(_ x: Int, _ y: Int, _ r: Double, _ g: Double, _ b: Double) {
        let i = (y * width + x) * 4
        pixels[i] = Self.byte(r)
        pixels[i + 1] = Self.byte(g)
        pixels[i + 2] = Self.byte(b)
        pixels[i + 3] = 255
    }

    mutating func fill(_ rect: (x: Int, y: Int, w: Int, h: Int), _ color: (Double, Double, Double)) {
        let x0 = max(rect.x, 0), x1 = min(rect.x + rect.w, width)
        let y0 = max(rect.y, 0), y1 = min(rect.y + rect.h, height)
        guard x0 < x1, y0 < y1 else { return }
        for y in y0..<y1 { for x in x0..<x1 { set(x, y, color.0, color.1, color.2) } }
    }

    /// Adds `amount(x, y)` to every channel of every pixel.
    mutating func shade(_ amount: (Int, Int) -> Double) {
        for y in 0..<height {
            for x in 0..<width {
                let d = amount(x, y)
                let i = (y * width + x) * 4
                for c in 0..<3 { pixels[i + c] = Self.byte(Double(pixels[i + c]) / 255 + d) }
            }
        }
    }

    func makeImage() -> CGImage? {
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func byte(_ value: Double) -> UInt8 { UInt8(max(0, min(1, value)) * 255 + 0.5) }

    // MARK: Samples

    mutating func drawBookcase() {
        var rng = SampleRandom(seed: 0xB00C)
        let wood = (0.20, 0.12, 0.07)
        let back = (0.09, 0.055, 0.035)
        fill((0, 0, width, height), back)
        let uprights = [0, 390, 790, 1160]
        let upright = 40
        let shelfTops = [0, 250, 510, 770]
        let shelf = 30
        // Books in each bay, standing on the shelf below.
        for (bay, left) in uprights.dropLast().enumerated() {
            let right = uprights[bay + 1]
            for row in 0..<(shelfTops.count - 1) {
                let floor = shelfTops[row + 1]
                let ceiling = shelfTops[row] + shelf
                var x = left + upright + rng.int(0...6)
                while x < right - 18 {
                    let w = min(rng.int(14...42), right - x)
                    if rng.unit() < 0.08 { x += w; continue }   // a gap
                    let h = min(rng.int(140...215), floor - ceiling - 6)
                    let tone = rng.unit() * 0.22 + 0.06
                    let hue = rng.int(0...4)
                    let colour: (Double, Double, Double) = switch hue {
                    case 0: (tone * 1.6, tone * 0.5, tone * 0.45)   // maroon
                    case 1: (tone * 0.5, tone * 0.6, tone * 1.4)    // navy
                    case 2: (tone * 0.55, tone * 1.1, tone * 0.6)   // forest
                    case 3: (tone * 1.3, tone * 0.95, tone * 0.6)   // tan
                    default: (tone * 0.7, tone * 0.7, tone * 0.7)   // black and grey
                    }
                    fill((x, floor - h, w - 2, h), colour)
                    // A pale band on some spines, like a title.
                    if rng.unit() < 0.35 {
                        let band = (min(colour.0 + 0.25, 1), min(colour.1 + 0.22, 1), min(colour.2 + 0.15, 1))
                        fill((x + 3, floor - h + rng.int(20...60), max(w - 8, 2), 6), band)
                    }
                    x += w
                }
            }
        }
        for x in uprights { fill((x, 0, upright, height), wood) }
        for y in shelfTops { fill((0, y, width, shelf), wood) }
        // Shadow under each shelf, then wood grain and fine noise everywhere.
        shade { x, y in
            var d = 0.0
            for top in shelfTops where y >= top + shelf && y < top + shelf + 60 {
                d -= 0.08 * (1 - Double(y - top - shelf) / 60)
            }
            let grain = sin(Double(y) * 0.9 + 3 * SampleNoise.smooth(Double(x) / 40, Double(y) / 6, seed: 3)) * 0.018
            return d + grain + (SampleNoise.hash(x, y, seed: 7) - 0.5) * 0.03
        }
    }

    /// A garment filling most of the frame, `base` brightness with folds `foldDepth` deep (negative
    /// lightens), against a warm wall.
    mutating func drawOutfit(base: Double, foldDepth: Double) {
        let cx = Double(width) / 2
        for y in 0..<height {
            let fy = Double(y)
            // Shoulders at the top, widening to the frame's edge.
            let halfWidth = min(Double(width) * 0.36 + fy * 0.35, Double(width))
            for x in 0..<width {
                let fx = Double(x)
                // Rounded shoulders: the garment's top edge drops away from the middle.
                let inside = abs(fx - cx) < halfWidth && fy > 40 + 0.0012 * (fx - cx) * (fx - cx)
                if inside {
                    let fold = pow(max(0, sin(fx * 0.017 + 1.6 * sin(fy * 0.0055) + 0.4 * sin(fx * 0.004))), 3)
                    let soft = SampleNoise.smooth(fx / 90, fy / 90, seed: 11) * 0.03
                    let v = base - foldDepth * fold - soft + (SampleNoise.hash(x, y, seed: 5) - 0.5) * 0.012
                    set(x, y, v, v * 0.995, v * 0.985)
                } else {
                    let wall = 0.58 + SampleNoise.smooth(fx / 160, fy / 160, seed: 2) * 0.05
                    set(x, y, wall, wall * 0.92, wall * 0.84)
                }
            }
        }
    }

    mutating func drawWindow() {
        let window = (x0: 180.0, y0: 40.0, x1: 1020.0, y1: 600.0)
        let cx = (window.x0 + window.x1) / 2, cy = (window.y0 + window.y1) / 2
        for y in 0..<height {
            for x in 0..<width {
                let fx = Double(x), fy = Double(y)
                // Distance outside the window, 0 inside.
                let dx = max(window.x0 - fx, 0, fx - window.x1)
                let dy = max(window.y0 - fy, 0, fy - window.y1)
                let outside = (dx * dx + dy * dy).squareRoot()
                // Blown out inside, blooming over the frame, falling to a dim warm room.
                let glow = exp(-outside / 140)
                var v = 0.32 + 0.78 * glow
                let bar = (abs(fx - cx) < 9 || abs(fy - cy) < 9) && outside == 0
                if bar { v = 0.80 + 0.1 * glow }
                let r = v, g = v * (0.97 + 0.03 * glow), b = v * (0.90 + 0.10 * glow)
                set(x, y, r, g, b)
            }
        }
        shade { x, y in (SampleNoise.hash(x, y, seed: 13) - 0.5) * 0.02 }
    }

    mutating func drawBusyPattern() {
        for y in 0..<height {
            for x in 0..<width {
                let fx = Double(x), fy = Double(y)
                let hue = (fx * 0.011 + fy * 0.006 + 0.35 * sin(fy * 0.045) + 0.2 * sin(fx * 0.031)).truncatingRemainder(dividingBy: 1)
                let check = ((x / 11) + (y / 11)) % 2 == 0
                let stripe = sin((fx + fy) * 0.35) > 0.2
                let value = check != stripe ? 0.95 : 0.30
                let saturation = stripe ? 0.85 : 0.55
                let (r, g, b) = Self.rgb(hue: hue < 0 ? hue + 1 : hue, saturation: saturation, value: value)
                set(x, y, r, g, b)
            }
        }
    }

    mutating func drawGreyWall() {
        for y in 0..<height {
            for x in 0..<width {
                let v = 0.50 + (SampleNoise.smooth(Double(x) / 120, Double(y) / 120, seed: 17) - 0.5) * 0.06
                    + (SampleNoise.hash(x, y, seed: 19) - 0.5) * 0.03
                set(x, y, v, v, v * 0.99)
            }
        }
    }

    private static func rgb(hue: Double, saturation s: Double, value v: Double) -> (Double, Double, Double) {
        let h = hue * 6
        let i = Int(h) % 6
        let f = h - Double(Int(h))
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch i {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }
}

/// A fixed-seed generator (SplitMix64), so every booth draws the same samples.
private struct SampleRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func int(_ range: ClosedRange<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
}

private enum SampleNoise {
    /// 0..<1 from integer coordinates.
    static func hash(_ x: Int, _ y: Int, seed: UInt64) -> Double {
        var h = UInt64(bitPattern: Int64(x)) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(bitPattern: Int64(y)) &* 0xC2B2_AE3D_27D4_EB4F ^ seed
        h = (h ^ (h >> 29)) &* 0xBF58_476D_1CE4_E5B9
        h ^= h >> 32
        return Double(h >> 11) / Double(1 << 53)
    }

    /// Smooth value noise, 0...1.
    static func smooth(_ x: Double, _ y: Double, seed: UInt64) -> Double {
        let xi = Int(floor(x)), yi = Int(floor(y))
        let tx = x - floor(x), ty = y - floor(y)
        let sx = tx * tx * (3 - 2 * tx), sy = ty * ty * (3 - 2 * ty)
        let a = hash(xi, yi, seed: seed), b = hash(xi + 1, yi, seed: seed)
        let c = hash(xi, yi + 1, seed: seed), d = hash(xi + 1, yi + 1, seed: seed)
        return (a + (b - a) * sx) * (1 - sy) + (c + (d - c) * sx) * sy
    }
}
