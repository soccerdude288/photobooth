import CoreGraphics
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Draws the dark party scene from the screen designs (purple/pink DJ glows, three silhouettes)
/// for the fake preview and fake Shots. Coordinates are designed at 1194×834 and aspect-filled.
enum PartyScene {
    private static let base = CGSize(width: 1194, height: 834)

    /// Draws into a context whose origin is top-left.
    /// - Parameters:
    ///   - time: seconds, animates lights and a gentle sway.
    ///   - lit: brighter, flash-lit look for Shots.
    ///   - variant: varies poses between Shots.
    static func draw(in ctx: CGContext, size: CGSize, time: Double, lit: Bool = false, variant: Int = 0) {
        let s = max(size.width / base.width, size.height / base.height)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: (size.width - base.width * s) / 2, y: (size.height - base.height * s) / 2)
        ctx.scaleBy(x: s, y: s)

        ctx.setFillColor(color(lit ? 0x2A2433 : 0x16131D))
        ctx.fill(CGRect(origin: .zero, size: base))

        let lights: [(x: Double, y: Double, r: Double, hex: UInt32, alpha: Double)] = [
            (160, 110, 240, 0x4A2F73, 0.55),
            (1060, 150, 280, 0x73304E, 0.5),
            (640, 40, 160, 0x2F5A73, 0.42),
        ]
        let space = CGColorSpaceCreateDeviceRGB()
        for (i, light) in lights.enumerated() {
            let phase = time + Double(i) * 2.1 + Double(variant) * 0.7
            let center = CGPoint(x: light.x + sin(phase * 0.35) * 90, y: light.y + cos(phase * 0.27) * 40)
            let pulse = 0.75 + 0.25 * sin(phase * 1.3)
            let alpha = light.alpha * pulse * (lit ? 1.5 : 1)
            let colors = [color(light.hex, alpha: min(alpha, 1)), color(light.hex, alpha: 0)] as CFArray
            if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
                ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                                       endRadius: light.r * 1.5, options: [])
            }
        }

        // Back row left and right, then the middle guest in front.
        let people: [(cx: Double, headY: Double, r: Double, top: Double, w: Double, inner: Double, hex: UInt32, litHex: UInt32)] = [
            (320, 410, 90, 530, 160, 100, 0x292433, 0x6B5A52),
            (880, 420, 86, 535, 155, 95, 0x292433, 0x5E5060),
            (597, 350, 104, 488, 182, 112, 0x332D3F, 0x8A7064),
        ]
        for (i, p) in people.enumerated() {
            let sway = sin(time * 0.8 + Double(i) * 1.7 + Double(variant)) * (lit ? 14 : 6)
            let cx = p.cx + sway
            ctx.setFillColor(color(lit ? p.litHex : p.hex))
            ctx.fillEllipse(in: CGRect(x: cx - p.r, y: p.headY - p.r + sway * 0.2, width: p.r * 2, height: p.r * 2))
            let body = CGMutablePath()
            body.move(to: CGPoint(x: cx - p.w, y: base.height))
            body.addCurve(to: CGPoint(x: cx, y: p.top), control1: CGPoint(x: cx - p.w, y: p.top + 85),
                          control2: CGPoint(x: cx - p.inner, y: p.top))
            body.addCurve(to: CGPoint(x: cx + p.w, y: base.height), control1: CGPoint(x: cx + p.inner, y: p.top),
                          control2: CGPoint(x: cx + p.w, y: p.top + 85))
            body.closeSubpath()
            ctx.addPath(body)
            ctx.fillPath()
        }

        if lit {
            // Confetti, so consecutive fake Shots look different.
            var seed = UInt64(truncatingIfNeeded: variant &* 7919 &+ 17)
            let palette: [UInt32] = [0xFFD60A, 0xFF453A, 0x64D2FF, 0x30D158, 0xBF5AF2]
            for _ in 0..<60 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let x = Double((seed >> 33) % 1194)
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let y = Double((seed >> 33) % 600)
                ctx.setFillColor(color(palette[Int(seed >> 60) % palette.count], alpha: 0.85))
                ctx.fill(CGRect(x: x, y: y, width: 10, height: 16))
            }
        }
    }

    /// A flash-lit party Shot as JPEG data (unmirrored), drawn at `size` pixels.
    static func shotJPEG(size: CGSize, variant: Int) -> Data {
        guard let image = cgImage(size: size, time: Double(variant) * 1.3, lit: true, variant: variant) else { return Data() }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    /// The scene as an image (for sample data and previews).
    static func image(size: CGSize, time: Double = 0, lit: Bool = false, variant: Int = 0) -> UIImage? {
        cgImage(size: size, time: time, lit: lit, variant: variant).map { UIImage(cgImage: $0) }
    }

    private static func cgImage(size: CGSize, time: Double, lit: Bool, variant: Int) -> CGImage? {
        let w = Int(size.width), h = Int(size.height)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        draw(in: ctx, size: size, time: time, lit: lit, variant: variant)
        return ctx.makeImage()
    }

    private static func color(_ hex: UInt32, alpha: Double = 1) -> CGColor {
        CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: CGFloat(alpha))
    }
}
