import CoreGraphics
import Foundation
import UIKit

/// A rect in 0...1 canvas units, so a Layout keeps its proportions whatever the pixel size.
struct LayoutRect: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

/// Architectural silhouette a photo slot clips its Shot to. Optional on `SlotStyle` (nil = `.rect`)
/// so saved Layouts from older builds decode unchanged.
enum SlotMask: Codable, Hashable, Sendable {
    case rect
    /// Segmental or full-semicircle arch rising `rise` canvas pixels from the shoulder to the crown.
    case arch(rise: Double)
    /// Concave quarter-circle notches carved out of all four corners (wedding stationery plate).
    case notched(radius: Double)
}

/// How one photo slot is dressed. Lengths are canvas pixels (the canvas is 1800×1200 or 1200×1800).
struct SlotStyle: Codable, Hashable, Sendable {
    var cornerRadius: Double = 0
    /// White frame drawn inside the slot rect, around the photo.
    var borderWidth: Double = 0
    /// A thicker bottom edge, for a Polaroid caption band. Nil means `borderWidth`.
    var bottomBorderWidth: Double?
    var shadow = false
    /// Degrees, limited to ±`maxTilt`.
    var tilt: Double = 0
    /// Silhouette the slot clips to; nil draws a standard rectangle/rounded rectangle.
    var mask: SlotMask? = nil

    static let maxTilt = 8.0
    static let maxCornerRadius = 120.0
    static let maxBorderWidth = 80.0
}

/// A photo slot. The rect is the outer frame (border included); the Shot sits inside the border.
struct LayoutSlot: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    var rect: LayoutRect
    /// Which Shot (0-based) this slot shows. Two slots may show the same Shot (a strip pair).
    var shot: Int
    /// Overrides the Layout's `slotStyle` for this slot.
    var style: SlotStyle?
    /// Runs to the paper's edge instead of stopping at the 40 px safe area. The printer may trim a
    /// hair off the photo, which a page-filling photo can lose. Nil means false.
    var fullBleed: Bool?

    var bleeds: Bool { fullBleed ?? false }
}

/// Curated fonts: system designs and stock iOS faces, nothing bundled.
enum LayoutFont: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case serif, sans, rounded, futura, script, handwritten

    var id: Self { self }

    var displayName: String {
        switch self {
        case .serif: return "Serif"
        case .sans: return "Sans"
        case .rounded: return "Rounded"
        case .futura: return "Futura"
        case .script: return "Script"
        case .handwritten: return "Handwritten"
        }
    }

    func uiFont(size: CGFloat) -> UIFont {
        func design(_ design: UIFontDescriptor.SystemDesign, _ weight: UIFont.Weight) -> UIFont {
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            return base.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) } ?? base
        }
        switch self {
        case .serif: return design(.serif, .semibold)
        case .sans: return UIFont.systemFont(ofSize: size, weight: .semibold)
        case .rounded: return design(.rounded, .bold)
        case .futura: return UIFont(name: "Futura-Medium", size: size) ?? design(.default, .semibold)
        case .script: return UIFont(name: "SnellRoundhand-Bold", size: size) ?? design(.serif, .semibold)
        case .handwritten: return UIFont(name: "Noteworthy-Bold", size: size) ?? design(.rounded, .bold)
        }
    }
}

/// A caption: the Event name (or custom text) with an optional date line, centred in its rect.
struct LayoutText: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    /// Nil shows the Event's name.
    var text: String?
    var showDate = true
    var rect: LayoutRect
    var font: LayoutFont = .serif
    /// Largest title size in canvas pixels; the text shrinks to fit its rect.
    var size: Double
    var colorHex = "#1C1C1E"
}

/// A logo or sticker PNG, drawn aspect-fit inside its rect and rotated about the rect's centre.
struct LayoutSticker: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    /// File name in the Layout library's image folder (`LayoutStore.imagesDirectory`).
    var imageFileName: String
    var rect: LayoutRect
    var rotation: Double = 0
}

struct LayoutBackground: Codable, Hashable, Sendable {
    var colorHex = "#F4EFE6"
    /// Scaled to fill the canvas when set.
    var imageFileName: String?
}

/// The arrangement that combines a Session's Shots into one printable image: canvas, background,
/// photo slots, captions and stickers. Built-ins are `BuiltInLayouts`; the Operator's own live in `LayoutStore`.
struct Layout: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var isPortrait = false
    var background = LayoutBackground()
    /// Style of every slot without its own.
    var slotStyle = SlotStyle()
    var slots: [LayoutSlot] = []
    var texts: [LayoutText] = []
    var stickers: [LayoutSticker] = []
    /// Where the Event's host logo goes, drawn small over the photos, aspect-fit to the rect's
    /// bottom-trailing corner. Drawn only when the Event has a logo and no Overlay.
    var logo: LayoutRect?
    /// Set on the designed print templates: their Look, border, logo slot and name/date lockup.
    var design: PrintDesign?
    var isBuiltIn = false

    static let maxShots = 4

    /// 300 dpi 4×6: 1800×1200 landscape or 1200×1800 portrait.
    var canvasSize: CGSize { Self.canvasSize(isPortrait: isPortrait) }

    static func canvasSize(isPortrait: Bool) -> CGSize {
        isPortrait ? CGSize(width: 1200, height: 1800) : CGSize(width: 1800, height: 1200)
    }

    var slotCount: Int { slots.count }
    /// Shots a Photo Session takes for this Layout.
    var shotCount: Int { max(1, (slots.map(\.shot).max() ?? 0) + 1) }
    var displayName: String { name }

    func style(for slot: LayoutSlot) -> SlotStyle { slot.style ?? slotStyle }

    /// An editable copy with a fresh id (the template a new Layout starts from).
    func copy(named newName: String? = nil) -> Layout {
        var result = self
        result.id = UUID().uuidString
        result.name = newName ?? name
        result.isBuiltIn = false
        result.slots = slots.map { var s = $0; s.id = UUID(); return s }
        result.texts = texts.map { var t = $0; t.id = UUID(); return t }
        result.stickers = stickers.map { var s = $0; s.id = UUID(); return s }
        return result
    }
}

/// `#RRGGBB` ⇄ UIColor, for the colours stored in a Layout.
enum LayoutColor {
    static func ui(_ hex: String, fallback: UIColor = .black) -> UIColor {
        guard hex.count == 7, hex.first == "#", let value = UInt32(hex.dropFirst(), radix: 16) else { return fallback }
        return UIColor(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    static func hex(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}
