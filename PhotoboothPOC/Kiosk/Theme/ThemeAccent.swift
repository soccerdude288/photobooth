import SwiftUI

/// Stored as #RRGGBB, so Event JSON stays independent of UIKit colour archiving.
enum ThemeAccent {
    static func color(_ hex: String) -> Color? {
        guard hex.count == 7, hex.first == "#", let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return Color(red: Double((value >> 16) & 255) / 255,
                     green: Double((value >> 8) & 255) / 255,
                     blue: Double(value & 255) / 255)
    }

    static func hex(_ color: Color) -> String? {
        guard let c = ContrastGuard.rgb(color) else { return nil }
        return String(format: "#%02X%02X%02X", Int((c.r * 255).rounded()), Int((c.g * 255).rounded()), Int((c.b * 255).rounded()))
    }

    static func usesDarkInk(_ hex: String) -> Bool {
        guard let color = color(hex) else { return true }
        return usesDarkInk(color)
    }

    /// Black ink when it contrasts better with the colour than white ink does.
    static func usesDarkInk(_ color: Color) -> Bool {
        guard let c = ContrastGuard.rgb(color) else { return true }
        let l = ContrastGuard.luminance(r: c.r, g: c.g, b: c.b)
        return (l + 0.05) / 0.05 >= 1.05 / (l + 0.05)
    }
}

/// WCAG contrast maths, and the clamp that keeps a custom accent usable on a Look's ground.
enum ContrastGuard {
    /// Accent used as text or a thin stroke on the ground.
    static let textMinimum = 4.5
    /// Large shapes (fills, rings) need less.
    static let graphicMinimum = 3.0

    static func rgb(_ color: Color) -> (r: Double, g: Double, b: Double)? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return (Double(r), Double(g), Double(b))
    }

    static func luminance(r: Double, g: Double, b: Double) -> Double {
        func linear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    static func ratio(_ a: Color, _ b: Color) -> Double {
        guard let ca = rgb(a), let cb = rgb(b) else { return 1 }
        let la = luminance(r: ca.r, g: ca.g, b: ca.b), lb = luminance(r: cb.r, g: cb.g, b: cb.b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// Moves `color` toward white (on a dark ground) or black (on a light one) until it reaches `minimum`
    /// contrast against `ground`. A colour that already passes comes back unchanged.
    static func clamp(_ color: Color, on ground: Color, minimum: Double) -> Color {
        guard ratio(color, ground) < minimum, let c = rgb(color), let g = rgb(ground) else { return color }
        let towards: Double = luminance(r: g.r, g: g.g, b: g.b) < 0.4 ? 1 : 0
        for step in 1...20 {
            let t = Double(step) / 20
            let candidate = Color(red: c.r + (towards - c.r) * t, green: c.g + (towards - c.g) * t, blue: c.b + (towards - c.b) * t)
            if ratio(candidate, ground) >= minimum { return candidate }
        }
        return Color(white: towards)
    }
}
