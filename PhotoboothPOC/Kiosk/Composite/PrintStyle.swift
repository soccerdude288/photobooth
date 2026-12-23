import CoreText
import SwiftUI
import UIKit

/// The ornament a Look's print templates are dressed with.
enum PrintMotif: String, Codable, Hashable, Sendable {
    /// SnapSpot Booth: clean Soft Backdrop (#FAF8F5) dye-sub paper, Studio Obsidian ink, Flash Coral
    /// accent, Bricolage Grotesque headline, Space Mono date/event stamp, and minimal S mark.
    case snapSpot
    /// Glowing double outline on a deep ground.
    case neonFrame
    /// Gold chamfered double rules and a sunburst.
    case artDeco
    /// A single fine rule with a diamond, on paper.
    case hairline
    /// A candy-stripe border and scattered confetti.
    case confetti
    /// Editorial: flat ivory paper, no border, one fine rule under the name.
    case paperRule
    /// Studio: gallery-white paper, printer's crop marks at each photo's corners, one fine rule.
    case cropMarks
    /// Olive: warm cotton paper (the bundled olive-branch artwork where the template has room for
    /// it), one fine rule with a small olive sprig at its centre.
    case oliveSprig
    /// Halloween: a moonlit plum night with stars, a harvest moon where the template leaves room, bats,
    /// cobwebs in the frame's corners and a bat between two rules in the lockup.
    case hauntedNight
    /// Fall: kraft paper with turning leaves fallen wherever the template leaves room, photos in white
    /// snapshot mats, and a leaf between two rules in the lockup.
    case fallenLeaves
    /// Vintage Harvest Tea: lace-ivory paper with wildflowers and sprigs scattered wherever the template
    /// leaves room, a scalloped gold lace edge, photos in white snapshot mats, and a blossom between
    /// two rules in the lockup.
    case wildflowerLace
    /// Toile: cotton-ivory paper with copperplate periwinkle-blue botanical engravings, concave-notched
    /// and arched stationery plates, circular seal medallions, and a calligraphy signature lockup.
    case toile

    /// The refined collection's motifs: flat paper, no border, a single fine rule in the lockup.
    var isQuiet: Bool { self == .paperRule || self == .cropMarks || self == .oliveSprig || self == .snapSpot }
}

/// Which system face stands in until a Look's own font is registered.
enum PrintFallback: Sendable {
    case serif, rounded, sans
}

/// The hex colours a print template is drawn in.
struct PrintPalette: Sendable, Equatable {
    var ground: String
    var ink: String
    var accent: String
    var secondary: String
    /// Quieter text (the date).
    var soft: String
    /// Extra confetti colours.
    var extras: [String] = []
}

/// What a print template needs to know about a Look. `PrintLook` implements it today; once
/// `BoothLook` is on main, `BoothLook` gets a `PrintStyle` adapter instead.
protocol PrintStyle: Sendable {
    var id: String { get }
    var palette: PrintPalette { get }
    /// Family (or PostScript name) of the display face (the Event name).
    var displayFontName: String { get }
    /// Family (or PostScript name) of the body face (the date).
    var bodyFontName: String { get }
    /// Optional calligraphy face used for Event-name signatures (Toile). Nil uses `displayFontName`.
    var signatureFontName: String? { get }
    var displayWeight: UIFont.Weight { get }
    var bodyWeight: UIFont.Weight { get }
    var motif: PrintMotif { get }
    var fallback: PrintFallback { get }
}

extension PrintStyle {
    var signatureFontName: String? { nil }

    var fallback: PrintFallback {
        switch motif {
        case .neonFrame, .cropMarks, .snapSpot: return .sans
        case .artDeco, .hairline: return .serif
        case .confetti: return .rounded
        case .paperRule, .oliveSprig, .hauntedNight, .fallenLeaves, .wildflowerLace, .toile: return .serif
        }
    }

    func displayFont(size: CGFloat) -> UIFont {
        PrintFonts.font(displayFontName, size: size, weight: displayWeight, fallback: fallback, heavy: true)
    }

    func signatureFont(size: CGFloat) -> UIFont {
        guard let name = signatureFontName else { return displayFont(size: size) }
        return PrintFonts.font(name, size: size, weight: .regular, fallback: .serif, heavy: false)
    }

    func bodyFont(size: CGFloat) -> UIFont {
        PrintFonts.font(bodyFontName, size: size, weight: bodyWeight, fallback: fallback == .serif ? .sans : fallback, heavy: false)
    }

    func color(_ hex: String) -> UIColor { LayoutColor.ui(hex) }
    var ground: UIColor { color(palette.ground) }
    var ink: UIColor { color(palette.ink) }
    var accent: UIColor { color(palette.accent) }
    var secondary: UIColor { color(palette.secondary) }
    var soft: UIColor { color(palette.soft) }
}

/// Each Look's print style. Dark grounds are rich, never crushed black: dye-sub prints
/// turn big flat near-black areas muddy and show every banding step.
struct PrintLook: PrintStyle, Hashable {
    let id: String
    let name: String
    let palette: PrintPalette
    let displayFontName: String
    let bodyFontName: String
    var signatureFontName: String? = nil
    var displayWeight: UIFont.Weight = .regular
    var bodyWeight: UIFont.Weight = .semibold
    let motif: PrintMotif

    /// The print style for the Event's Look: the print palette and motif drawn for that Look, with the
    /// Look's own bundled type pair.
    init(look: BoothLook) {
        let base = Self.style(id: look.id.rawValue) ?? .snapSpot
        let bodyName = look.id == .snapSpot ? SnapSpotBrand.monoFamily : look.bodyFace.family
        self.init(id: base.id, name: base.name, palette: base.palette, displayFontName: look.displayFace.family,
                  bodyFontName: bodyName, signatureFontName: look.signatureFace?.family ?? base.signatureFontName,
                  displayWeight: UIFont.Weight(look.displayWeight), bodyWeight: look.id == .snapSpot ? .regular : .semibold,
                  motif: base.motif)
    }

    init(id: String, name: String, palette: PrintPalette, displayFontName: String, bodyFontName: String,
         signatureFontName: String? = nil, displayWeight: UIFont.Weight = .regular,
         bodyWeight: UIFont.Weight = .semibold, motif: PrintMotif) {
        self.id = id
        self.name = name
        self.palette = palette
        self.displayFontName = displayFontName
        self.bodyFontName = bodyFontName
        self.signatureFontName = signatureFontName
        self.displayWeight = displayWeight
        self.bodyWeight = bodyWeight
        self.motif = motif
    }

    static func == (a: PrintLook, b: PrintLook) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Flagship SnapSpot Booth print style: Soft Backdrop paper (#FAF8F5), Studio Obsidian ink (#141418),
    /// Flash Coral accent (#FF4D6D), Electric Violet secondary (#7B5CFF), Bricolage Grotesque Bold + Space Mono.
    static let snapSpot = PrintLook(
        id: "snapSpot", name: "SnapSpot",
        palette: PrintPalette(ground: "#FAF8F5", ink: "#141418", accent: "#FF4D6D", secondary: "#7B5CFF", soft: "#5E5E68"),
        displayFontName: "Bricolage Grotesque", bodyFontName: "Space Mono", displayWeight: .bold, bodyWeight: .regular,
        motif: .snapSpot)

    static let neonParty = PrintLook(
        id: "neonParty", name: "Neon Party",
        palette: PrintPalette(ground: "#241B3A", ink: "#FFFFFF", accent: "#FF3D9A", secondary: "#2BE3F2", soft: "#B9B0D9"),
        displayFontName: "Bricolage Grotesque", bodyFontName: "Space Grotesk", displayWeight: .heavy, motif: .neonFrame)

    static let blackTie = PrintLook(
        id: "blackTie", name: "Black Tie",
        palette: PrintPalette(ground: "#1F1D1B", ink: "#F3ECDD", accent: "#CDA84F", secondary: "#E6CF8E", soft: "#B9AE96"),
        displayFontName: "Poiret One", bodyFontName: "Josefin Sans", motif: .artDeco)

    static let weddingEditorial = PrintLook(
        id: "weddingEditorial", name: "Wedding Editorial",
        palette: PrintPalette(ground: "#F7F2EA", ink: "#2E2A26", accent: "#A98558", secondary: "#C9B79A", soft: "#7C7268"),
        displayFontName: "DM Serif Display", bodyFontName: "Jost", motif: .hairline)

    static let kidsPop = PrintLook(
        id: "kidsPop", name: "Kids Pop",
        palette: PrintPalette(ground: "#FFF4D8", ink: "#2B2A4C", accent: "#FF5A5F", secondary: "#2EA8F5", soft: "#6A6890",
                              extras: ["#FFC83D", "#3DD68C", "#8B5CF6"]),
        displayFontName: "Lilita One", bodyFontName: "Fredoka", motif: .confetti)

    /// Warm ivory paper and charcoal ink, the guest screens' colours turned over for print.
    static let editorial = PrintLook(
        id: "editorial", name: "Editorial",
        palette: PrintPalette(ground: "#F2EBDD", ink: "#292521", accent: "#8E7A60", secondary: "#B6A48D", soft: "#6F655A"),
        displayFontName: "DM Serif Display", bodyFontName: "Jost", bodyWeight: .medium, motif: .paperRule)

    /// Monochrome: near-black ink on gallery white, a grotesque set like a wall label.
    static let studio = PrintLook(
        id: "studio", name: "Studio",
        palette: PrintPalette(ground: "#F3F3EF", ink: "#202020", accent: "#202020", secondary: "#9A9A94", soft: "#66665F"),
        displayFontName: "Space Grotesk", bodyFontName: "Jost", displayWeight: .medium, bodyWeight: .medium, motif: .cropMarks)

    /// Deep olive ink on the olive-branch paper's warm ivory.
    static let olive = PrintLook(
        id: "olive", name: "Olive",
        palette: PrintPalette(ground: "#EDE4D6", ink: "#283C30", accent: "#5F6E52", secondary: "#AAB69A", soft: "#5B6858"),
        displayFontName: "DM Serif Display", bodyFontName: "Jost", bodyWeight: .medium, motif: .oliveSprig)

    /// Plum night, pumpkin name, sickly-green date; the moon (`extras[0]`) and bats are drawn on it.
    static let halloween = PrintLook(
        id: "halloween", name: "Halloween",
        palette: PrintPalette(ground: "#2B1F3A", ink: "#F4ECDA", accent: "#F28A2E", secondary: "#A6D86A", soft: "#C2B4D6",
                              extras: ["#F6DFA4"]),
        displayFontName: "DM Serif Display", bodyFontName: "Josefin Sans", motif: .hauntedNight)

    /// Kraft paper, chestnut ink, a rust name and a deep-green date; the leaves are `extras`.
    static let fall = PrintLook(
        id: "fall", name: "Fall",
        palette: PrintPalette(ground: "#E9D2AC", ink: "#3A2316", accent: "#963B17", secondary: "#355C31", soft: "#6E5240",
                              extras: ["#B4471E", "#D9772B", "#E0A42A", "#4F7A43", "#7A3E1D"]),
        displayFontName: "Superclarendon-Bold", bodyFontName: "Jost", displayWeight: .bold, motif: .fallenLeaves)

    /// Lace-ivory paper, burgundy ink, a wine name and an olive date; the blossoms and leaves are `extras`
    /// (poppy coral, blush, amber, wine, sage) and the lace edge is the last one (antique gold).
    static let vintageHarvestTea = PrintLook(
        id: "vintageHarvestTea", name: "Vintage Harvest Tea",
        palette: PrintPalette(ground: "#F2EBDD", ink: "#3A141E", accent: "#7B2A3A", secondary: "#4F5B3A", soft: "#6B5A4E",
                              extras: ["#C9533F", "#E3B7A4", "#D6A35C", "#8C3446", "#7A8463", "#B89B6A"]),
        displayFontName: "Baskerville-SemiBoldItalic", bodyFontName: "Jost", displayWeight: .semibold, motif: .wildflowerLace)

    /// Toile: flat warm cotton-ivory paper (#F5F0E6) so dye-sub prints cleanly without muddy speckles,
    /// midnight indigo text (#2F3157), periwinkle-indigo signature & hairlines (#524F8A), engraving
    /// toile blue botanicals (#7D8FB3), and a pale linen fold tone (#DDD4C5) in `extras`.
    static let toile = PrintLook(
        id: "toile", name: "Toile",
        palette: PrintPalette(ground: "#F5F0E6", ink: "#2F3157", accent: "#524F8A", secondary: "#7D8FB3", soft: "#524F8A",
                              extras: ["#7D8FB3", "#DDD4C5", "#FBF8F2"]),
        displayFontName: "Cormorant Garamond", bodyFontName: "Cormorant Garamond",
        signatureFontName: "Ms Madi", displayWeight: .medium, bodyWeight: .semibold, motif: .toile)

    static let all: [PrintLook] = [.snapSpot, .neonParty, .blackTie, .weddingEditorial, .kidsPop, .editorial, .studio, .olive, .halloween, .fall,
                                   .vintageHarvestTea, .toile]

    static func style(id: String) -> PrintLook? { all.first { $0.id == id } }
}

extension UIFont.Weight {
    init(_ weight: Font.Weight) {
        switch weight {
        case .ultraLight: self = .ultraLight
        case .thin: self = .thin
        case .light: self = .light
        case .medium: self = .medium
        case .semibold: self = .semibold
        case .bold: self = .bold
        case .heavy: self = .heavy
        case .black: self = .black
        default: self = .regular
        }
    }
}

/// Finds a Look's bundled face by family (or PostScript name) at a weight, which also picks the
/// instance of a variable font. Falls back to a system face that suits the Look (New York for serif
/// Looks, SF Rounded for playful ones) when it is not registered.
enum PrintFonts {
    private static let weightNames: [(UIFont.Weight, String)] = [
        (.ultraLight, "extralight"), (.thin, "thin"), (.light, "light"), (.regular, "regular"), (.medium, "medium"),
        (.semibold, "semibold"), (.bold, "bold"), (.heavy, "extrabold"), (.black, "black"),
    ]

    /// The PostScript name of `family`'s instance nearest `weight` (`Fredoka-SemiBold`,
    /// `BricolageGrotesque-96ptExtraBold`), or nil for a family with no weights registered.
    static func namedInstance(family: String, weight: UIFont.Weight) -> String? {
        let wanted = weightNames.min { abs($0.0.rawValue - weight.rawValue) < abs($1.0.rawValue - weight.rawValue) }?.1
        let names = UIFont.fontNames(forFamilyName: family).filter { !$0.lowercased().contains("italic") }
        func style(_ name: String) -> String {
            (name.split(separator: "-").last.map(String.init) ?? name).lowercased()
                .replacingOccurrences(of: "96pt", with: "").replacingOccurrences(of: "roman", with: "")
        }
        return names.first { style($0) == wanted } ?? names.first { style($0).isEmpty && wanted == "regular" }
    }

    /// The `wght` axis value (CSS scale) for a weight.
    static func weightAxisValue(_ weight: UIFont.Weight) -> Double {
        switch weight {
        case ..<UIFont.Weight.light: return 200
        case ..<UIFont.Weight.regular: return 300
        case ..<UIFont.Weight.medium: return 400
        case ..<UIFont.Weight.semibold: return 500
        case ..<UIFont.Weight.bold: return 600
        case ..<UIFont.Weight.heavy: return 700
        case ..<UIFont.Weight.black: return 800
        default: return 900
        }
    }

    static func font(_ name: String, size: CGFloat, weight: UIFont.Weight = .regular, fallback: PrintFallback,
                     heavy: Bool) -> UIFont {
        if let font = UIFont(name: name, size: size) { return font }
        // Variable fonts open at their lightest instance: pick the named instance for the weight.
        if let instance = namedInstance(family: name, weight: weight), let font = UIFont(name: instance, size: size) { return font }
        let axis = UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String)
        let descriptor = UIFontDescriptor(fontAttributes: [
            .family: name, .traits: [UIFontDescriptor.TraitKey.weight: weight], axis: [0x7767_6874: weightAxisValue(weight)],
        ])
        let font = UIFont(descriptor: descriptor, size: size)
        if font.familyName == name { return font }
        func design(_ design: UIFontDescriptor.SystemDesign, _ weight: UIFont.Weight) -> UIFont {
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            return base.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) } ?? base
        }
        switch fallback {
        case .serif: return design(.serif, heavy ? .bold : .medium)
        case .rounded: return design(.rounded, heavy ? .heavy : .semibold)
        case .sans: return UIFont.systemFont(ofSize: size, weight: heavy ? .bold : .medium)
        }
    }
}
