import UIKit

/// The colours a treatment's `.ink` and `.accent` resolve to: the Event's Look and accent.
struct LogoPalette: Hashable, Sendable {
    /// `#RRGGBB`.
    var ink: String
    /// `#RRGGBB`.
    var accent: String

    init(ink: String, accent: String) {
        self.ink = ink
        self.accent = accent
    }

    init(look: BoothLook) {
        self.init(ink: ThemeAccent.hex(look.ink) ?? "#000000", accent: ThemeAccent.hex(look.accent) ?? "#000000")
    }

    var inkColor: UIColor { LayoutColor.ui(ink) }
    var accentColor: UIColor { LayoutColor.ui(accent) }
}

/// Draws one variant of the Event's logo: the original with a `LogoTreatment` applied. The one seam
/// every logo variant goes through (`EventStore.logoImage(for:)`, and later the Logo lab's previews).
///
enum LogoVariantRenderer {
    static func render(_ original: UIImage, _ treatment: LogoTreatment, palette: LogoPalette) -> UIImage {
        guard !treatment.isOriginal else { return original }
        return LogoTreatments.render(original: original, treatment: treatment, ink: palette.inkColor, accent: palette.accentColor)
    }

    /// A name for `treatment` drawn with `palette`, stable across launches, for the variant cache
    /// (`logo-<key>.png`). The palette counts only when the treatment uses it.
    static func cacheKey(_ treatment: LogoTreatment, palette: LogoPalette) -> String {
        var text = Self.describe(treatment)
        switch treatment.colour {
        case .ink: text += "|ink=\(palette.ink)"
        case .accent: text += "|accent=\(palette.accent)"
        default: break
        }
        // The halo's contrasting colour may come from the palette.
        if treatment.backing == .halo { text += "|palette=\(palette.ink),\(palette.accent)" }
        return Self.fnv1a(text)
    }

    private static func describe(_ t: LogoTreatment) -> String {
        let clean = "\(t.clean.removeBackground ? 1 : 0)\(t.clean.clearHaze ? 1 : 0)\(t.clean.trim ? 1 : 0)"
        let colour: String
        switch t.colour {
        case .original: colour = "original"
        case .ivory: colour = "ivory"
        case .white: colour = "white"
        case .black: colour = "black"
        case .ink: colour = "ink"
        case .accent: colour = "accent"
        case .custom(let hex): colour = "custom:\(hex.uppercased())"
        }
        let backing: String
        switch t.backing {
        case .none: backing = "none"
        case .shadow: backing = "shadow"
        case .disc(let tone): backing = "disc:\(tone.rawValue)"
        case .plate(let tone): backing = "plate:\(tone.rawValue)"
        case .halo: backing = "halo"
        }
        return "v2|\(clean)|\(colour)|\(backing)"
    }

    /// 64-bit FNV-1a, as 16 hex digits: stable across launches, unlike `Hasher`.
    private static func fnv1a(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}
