import SwiftUI

/// The Looks an Event can wear. Raw values are what Event JSON stores under `themeID`.
enum BoothLookID: String, Codable, CaseIterable, Identifiable, Sendable {
    case snapSpot
    case editorial, studio, olive
    case weddingEditorial, neonParty, blackTie, kidsPop
    case halloween, fall, vintageHarvestTea, toile
    var id: String { rawValue }

    var name: String {
        switch self {
        case .snapSpot: "SnapSpot"
        case .editorial: "Editorial"
        case .studio: "Studio"
        case .olive: "Olive"
        case .weddingEditorial: "Wedding Editorial"
        case .neonParty: "Neon Party"
        case .blackTie: "Black Tie"
        case .kidsPop: "Kids Pop"
        case .halloween: "Halloween"
        case .fall: "Fall"
        case .vintageHarvestTea: "Vintage Harvest Tea"
        case .toile: "Toile"
        }
    }

    var tagline: String {
        switch self {
        case .snapSpot: "Studio Obsidian, Flash Coral, effortless energy"
        case .editorial: "Warm paper, expressive serif, quiet detail"
        case .studio: "Monochrome, precise type, gallery simplicity"
        case .olive: "Deep green, soft ivory, natural restraint"
        case .weddingEditorial: "Serif, candlelight, a sprig of green"
        case .neonParty: "Glowing outlines on a midnight dance floor"
        case .blackTie: "Art deco, black and brass"
        case .kidsPop: "Confetti, bounce and bold colour"
        case .halloween: "Pumpkin glow, bats across a harvest moon"
        case .fall: "Rust, mustard and falling leaves"
        case .vintageHarvestTea: "Wine, lace and wildflowers by candlelight"
        case .toile: "Ivory cotton, periwinkle ink, engraved blooms"
        }
    }

    /// The old five themes fold into the nearest Look; anything unknown is nil.
    init?(storedValue: String) {
        switch storedValue {
        case "goldenHour", "garden": self = .weddingEditorial
        case "neonNight": self = .neonParty
        case "classicBlack": self = .blackTie
        case "confetti": self = .kidsPop
        default: self.init(rawValue: storedValue)
        }
    }

    /// What an id this build doesn't know decodes to: an Event saved by a newer build (a Look added
    /// since) still opens, in the Look new Events start with. Saving it back stores this Look.
    static let fallback: BoothLookID = .snapSpot

    /// Never throws on an unknown id (see `fallback`); only a value that isn't a string fails.
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = Self(storedValue: value) ?? Self.fallback
    }
}

/// Source files kept for the Looks decoded from Events saved before Looks existed.
typealias BoothThemeID = BoothLookID

/// A bundled open-licence font family. Variable fonts honour the requested weight; single-weight faces ignore it.
struct LookFace: Sendable {
    let family: String
    let variable: Bool

    func font(_ size: CGFloat, weight: Font.Weight) -> Font {
        if family == SnapSpotBrand.monoFamily {
            return SnapSpotBrand.mono(size, weight: weight)
        }
        let font = Font.custom(family, fixedSize: size)
        return variable ? font.weight(weight) : font
    }
}

/// What fills the Look's ground behind and between the live preview and the cards.
enum GroundTreatment: Sendable { case studioObsidian, paper, candlelitGrain, neonMesh, decoSunburst, confettiField, moonlitNight, harvestGlow, teaTable, cottonPaper }

/// The silhouette of a Look's buttons.
enum ButtonShapeLanguage: Sendable {
    /// Crisp 16 pt continuous rounded block with zero drop shadow or 3D bevel (SnapSpot Booth).
    case snapSpotBlock
    case plain
    /// Full capsule with a hairline inside.
    case capsule
    /// Soft rectangle with a neon outline and glow.
    case neonBlock
    /// Cut corners, like a deco ticket.
    case chamfer
    /// Chunky and rounded with a 3D lip.
    case popBlock
    /// A gothic arch: round shoulders over a flat foot, like a church window or a tombstone.
    case arch
    /// A leaf: two opposite corners swept round, the other two nearly square.
    case leaf
    /// A lace edge: a soft rectangle whose top and bottom edges are a row of little scallops.
    case scallop
    /// An engraved wedding place card: concave-notched corners with an inset stationery hairline.
    case placeCard
}

/// The decoration drawn around the edge of a Look's hero screens.
enum LookMotifStyle: Sendable { case viewfinderFrame, quietRule, botanical, neonOutline, decoFrame, confetti, hauntedNight, fallingLeaves, wildflowerLace, engravedGarden }

/// How a Look moves. Everything respects Reduce Motion at the call site.
struct LookMotion: Sendable {
    let entrance: Animation
    let emphasis: Animation
    let press: Animation
    let countdown: Animation
    /// Idle "breathing" on the primary button: scale peak and seconds per cycle.
    let pulseScale: CGFloat
    let pulsePeriod: Double
}

/// One Event's full look: palette, type pair, ground, button shape, motion and motif.
/// Accent overrides recolour controls; `ContrastGuard` keeps them legible on the ground.
struct BoothLook: Sendable {
    let id: BoothLookID
    let accent: Color
    let glow: Color
    let ground: Color
    /// A solid step lighter than `ground`, for cards.
    let card: Color
    let flash: Color
    /// Reading text on `ground`, `card` and scrims.
    let ink: Color
    /// A supporting colour for decoration only.
    let spark: Color
    let displayFace: LookFace
    let bodyFace: LookFace
    /// Optional monospace face for countdowns, tracked uppercase eyebrows, timestamps and URLs (SnapSpot).
    var monoFace: LookFace? = nil
    /// Optional calligraphy script face used only for the Event-name signature on Attract and prints.
    var signatureFace: LookFace? = nil
    let displayWeight: Font.Weight
    let groundTreatment: GroundTreatment
    let buttonShape: ButtonShapeLanguage
    let motion: LookMotion
    let motif: LookMotifStyle
    let cornerRadius: CGFloat
    let ringThickness: CGFloat
    /// The guest window this Look's type is sized for. `.booth` (today's sizes) unless the guest
    /// layer sized it with `sized(for:)`; compositing code always gets `.booth`.
    var metrics: GuestMetrics = .booth

    var name: String { id.name }

    /// This Look with its type sized for a guest window.
    func sized(for metrics: GuestMetrics) -> BoothLook {
        var look = self
        look.metrics = metrics
        return look
    }

    static func resolve(id: BoothLookID, customAccent: String? = nil) -> BoothLook {
        var look = base(id)
        if let custom = customAccent.flatMap(ThemeAccent.color) {
            look = look.with(accent: custom)
        }
        return look.with(accent: ContrastGuard.clamp(look.accent, on: look.ground, minimum: ContrastGuard.textMinimum))
    }

    private func with(accent: Color) -> BoothLook {
        BoothLook(id: id, accent: accent, glow: glow, ground: ground, card: card, flash: flash, ink: ink, spark: spark,
                  displayFace: displayFace, bodyFace: bodyFace, monoFace: monoFace, signatureFace: signatureFace,
                  displayWeight: displayWeight, groundTreatment: groundTreatment, buttonShape: buttonShape, motion: motion,
                  motif: motif, cornerRadius: cornerRadius, ringThickness: ringThickness, metrics: metrics)
    }

    private static func base(_ id: BoothLookID) -> BoothLook {
        switch id {
        case .snapSpot:
            // Flagship SnapSpot Booth Look (Brand Guidelines v1.0):
            // 70–80% Studio Obsidian ground with Soft Backdrop ink, Flash Coral primary CTAs,
            // Electric Violet secondary accents, Bricolage Grotesque / Plus Jakarta Sans / Space Mono.
            BoothLook(id: id,
                      accent: SnapSpotBrand.flashCoral, glow: SnapSpotBrand.electricViolet,
                      ground: SnapSpotBrand.studioObsidian, card: SnapSpotBrand.obsidianElevated,
                      flash: SnapSpotBrand.softBackdrop, ink: SnapSpotBrand.softBackdrop,
                      spark: SnapSpotBrand.electricViolet,
                      displayFace: LookFace(family: SnapSpotBrand.displayFamily, variable: true),
                      bodyFace: LookFace(family: SnapSpotBrand.bodyFamily, variable: true),
                      monoFace: LookFace(family: SnapSpotBrand.monoFamily, variable: false),
                      displayWeight: .bold,
                      groundTreatment: .studioObsidian, buttonShape: .snapSpotBlock,
                      motion: LookMotion(entrance: .easeOut(duration: 0.42), emphasis: .easeInOut(duration: 0.32),
                                         press: .snappy(duration: 0.14), countdown: .easeOut(duration: 0.32),
                                         pulseScale: 1.018, pulsePeriod: 3.4),
                      motif: .viewfinderFrame, cornerRadius: 16, ringThickness: 12)
        case .editorial, .studio, .olive:
            refined(id)
        case .weddingEditorial:
            BoothLook(id: id,
                      accent: Color(red: 0.90, green: 0.74, blue: 0.52), glow: Color(red: 0.72, green: 0.38, blue: 0.36),
                      ground: Color(red: 0.145, green: 0.078, blue: 0.07), card: Color(red: 0.22, green: 0.135, blue: 0.12),
                      flash: Color(red: 1, green: 0.95, blue: 0.86), ink: Color(red: 0.97, green: 0.94, blue: 0.89),
                      spark: Color(red: 0.62, green: 0.72, blue: 0.55),
                      displayFace: LookFace(family: "DM Serif Display", variable: false),
                      bodyFace: LookFace(family: "Jost", variable: true), displayWeight: .regular,
                      groundTreatment: .candlelitGrain, buttonShape: .capsule,
                      motion: LookMotion(entrance: .easeOut(duration: 0.7), emphasis: .easeInOut(duration: 0.6),
                                         press: .easeOut(duration: 0.2), countdown: .easeInOut(duration: 0.5),
                                         pulseScale: 1.025, pulsePeriod: 3.6),
                      motif: .botanical, cornerRadius: 34, ringThickness: 8)
        case .neonParty:
            BoothLook(id: id,
                      accent: Color(red: 1, green: 0.20, blue: 0.62), glow: Color(red: 0.13, green: 0.83, blue: 0.93),
                      ground: Color(red: 0.045, green: 0.02, blue: 0.11), card: Color(red: 0.12, green: 0.06, blue: 0.24),
                      flash: Color(red: 0.94, green: 0.67, blue: 1), ink: .white,
                      spark: Color(red: 0.13, green: 0.83, blue: 0.93),
                      displayFace: LookFace(family: "Bricolage Grotesque", variable: true),
                      bodyFace: LookFace(family: "Space Grotesk", variable: true), displayWeight: .heavy,
                      groundTreatment: .neonMesh, buttonShape: .neonBlock,
                      motion: LookMotion(entrance: .spring(response: 0.38, dampingFraction: 0.7),
                                         emphasis: .snappy(duration: 0.28), press: .snappy(duration: 0.12),
                                         countdown: .snappy(duration: 0.3), pulseScale: 1.05, pulsePeriod: 1.3),
                      motif: .neonOutline, cornerRadius: 36, ringThickness: 18)
        case .blackTie:
            BoothLook(id: id,
                      accent: Color(red: 0.90, green: 0.90, blue: 0.93), glow: Color(white: 0.55),
                      ground: Color(white: 0.008), card: Color(white: 0.085),
                      flash: Color(white: 0.97), ink: Color(red: 0.96, green: 0.95, blue: 0.92),
                      spark: Color(white: 0.78),
                      displayFace: LookFace(family: "Poiret One", variable: false),
                      bodyFace: LookFace(family: "Josefin Sans", variable: true), displayWeight: .regular,
                      groundTreatment: .decoSunburst, buttonShape: .chamfer,
                      motion: LookMotion(entrance: .easeOut(duration: 0.45), emphasis: .easeOut(duration: 0.3),
                                         press: .linear(duration: 0.08), countdown: .easeOut(duration: 0.36),
                                         pulseScale: 1.015, pulsePeriod: 4.2),
                      motif: .decoFrame, cornerRadius: 6, ringThickness: 6)
        case .kidsPop:
            BoothLook(id: id,
                      accent: Color(red: 1, green: 0.82, blue: 0.20), glow: Color(red: 1, green: 0.42, blue: 0.42),
                      ground: Color(red: 0.115, green: 0.06, blue: 0.30), card: Color(red: 0.20, green: 0.12, blue: 0.46),
                      flash: Color(red: 1, green: 0.95, blue: 0.66), ink: .white,
                      spark: Color(red: 0.24, green: 0.86, blue: 0.80),
                      displayFace: LookFace(family: "Lilita One", variable: false),
                      bodyFace: LookFace(family: "Fredoka", variable: true), displayWeight: .regular,
                      groundTreatment: .confettiField, buttonShape: .popBlock,
                      motion: LookMotion(entrance: .spring(response: 0.5, dampingFraction: 0.55),
                                         emphasis: .bouncy(duration: 0.5), press: .spring(response: 0.2, dampingFraction: 0.5),
                                         countdown: .bouncy(duration: 0.42), pulseScale: 1.07, pulsePeriod: 1.1),
                      motif: .confetti, cornerRadius: 48, ringThickness: 20)
        case .halloween:
            // Midnight plum, pumpkin orange, a violet night glow and a sickly green kept to decoration.
            // Motion is slow and even, so the countdown never jumps about while guests watch the camera.
            BoothLook(id: id,
                      accent: Color(red: 1, green: 0.478, blue: 0.122), glow: Color(red: 0.545, green: 0.31, blue: 0.91),
                      ground: Color(red: 0.078, green: 0.051, blue: 0.11), card: Color(red: 0.141, green: 0.09, blue: 0.2),
                      flash: Color(red: 1, green: 0.95, blue: 0.84), ink: Color(red: 0.957, green: 0.925, blue: 0.855),
                      spark: Color(red: 0.65, green: 0.88, blue: 0.40),
                      displayFace: LookFace(family: "DM Serif Display", variable: false),
                      bodyFace: LookFace(family: "Josefin Sans", variable: true), displayWeight: .regular,
                      groundTreatment: .moonlitNight, buttonShape: .arch,
                      motion: LookMotion(entrance: .easeOut(duration: 0.8), emphasis: .easeInOut(duration: 0.55),
                                         press: .easeOut(duration: 0.18), countdown: .easeInOut(duration: 0.45),
                                         pulseScale: 1.02, pulsePeriod: 3.8),
                      motif: .hauntedNight, cornerRadius: 24, ringThickness: 10)
        case .fall:
            // Chestnut warmed by low sun, mustard buttons, a rust glow, deep green kept to the leaves.
            // Calm like Halloween: the countdown eases, and leaves fall only on Attract.
            BoothLook(id: id,
                      accent: Color(red: 0.91, green: 0.667, blue: 0.18), glow: Color(red: 0.77, green: 0.325, blue: 0.165),
                      ground: Color(red: 0.18, green: 0.078, blue: 0.039), card: Color(red: 0.28, green: 0.13, blue: 0.06),
                      flash: Color(red: 1, green: 0.945, blue: 0.855), ink: Color(red: 0.97, green: 0.918, blue: 0.827),
                      spark: Color(red: 0.31, green: 0.48, blue: 0.26),
                      displayFace: LookFace(family: "Superclarendon-Bold", variable: false),
                      bodyFace: LookFace(family: "Jost", variable: true), displayWeight: .bold,
                      groundTreatment: .harvestGlow, buttonShape: .leaf,
                      motion: LookMotion(entrance: .easeOut(duration: 0.75), emphasis: .easeInOut(duration: 0.5),
                                         press: .easeOut(duration: 0.18), countdown: .easeInOut(duration: 0.5),
                                         pulseScale: 1.02, pulsePeriod: 4),
                      motif: .fallingLeaves, cornerRadius: 28, ringThickness: 10)
        case .vintageHarvestTea:
            // Wine burgundy ground, amber candle-glow buttons, a poppy-coral halo and sage kept to the leaves.
            // Cosy and slow: the countdown eases, and the flames and petals move on Attract only.
            BoothLook(id: id,
                      accent: Color(red: 0.839, green: 0.639, blue: 0.361), glow: Color(red: 0.788, green: 0.325, blue: 0.247),
                      ground: Color(red: 0.227, green: 0.078, blue: 0.118), card: Color(red: 0.306, green: 0.122, blue: 0.165),
                      flash: Color(red: 1, green: 0.953, blue: 0.863), ink: Color(red: 0.949, green: 0.922, blue: 0.867),
                      spark: Color(red: 0.478, green: 0.518, blue: 0.388),
                      displayFace: LookFace(family: "Baskerville-SemiBoldItalic", variable: false),
                      bodyFace: LookFace(family: "Jost", variable: true), displayWeight: .semibold,
                      groundTreatment: .teaTable, buttonShape: .scallop,
                      motion: LookMotion(entrance: .easeOut(duration: 0.8), emphasis: .easeInOut(duration: 0.55),
                                         press: .easeOut(duration: 0.18), countdown: .easeInOut(duration: 0.5),
                                         pulseScale: 1.02, pulsePeriod: 4.2),
                      motif: .wildflowerLace, cornerRadius: 30, ringThickness: 9)
        case .toile:
            // The booth's first light-ground stationery Look: warm cotton ivory paper (#F4EFE6),
            // raised cardstock (#FBF8F2), midnight indigo reading ink (#2F3157), periwinkle accent
            // (#524F8A) sampled from the couple's seal, and engraving blue (#7D8FB3) for botanicals.
            BoothLook(id: id,
                      accent: Color(red: 0.322, green: 0.310, blue: 0.541), glow: Color(red: 0.722, green: 0.710, blue: 0.871),
                      ground: Color(red: 0.957, green: 0.937, blue: 0.902), card: Color(red: 0.984, green: 0.973, blue: 0.949),
                      flash: Color(red: 1, green: 0.992, blue: 0.973), ink: Color(red: 0.184, green: 0.192, blue: 0.341),
                      spark: Color(red: 0.490, green: 0.561, blue: 0.702),
                      displayFace: LookFace(family: "Cormorant Garamond", variable: true),
                      bodyFace: LookFace(family: "Cormorant Garamond", variable: true),
                      signatureFace: LookFace(family: "Ms Madi", variable: false),
                      displayWeight: .medium,
                      groundTreatment: .cottonPaper, buttonShape: .placeCard,
                      motion: LookMotion(entrance: .easeOut(duration: 0.8), emphasis: .easeInOut(duration: 0.5),
                                         press: .easeOut(duration: 0.14), countdown: .easeInOut(duration: 0.5),
                                         pulseScale: 1.018, pulsePeriod: 4.0),
                      motif: .engravedGarden, cornerRadius: 16, ringThickness: 7)
        }
    }

    /// Restrained collection: dark grounds keep live-preview scrims and guest controls consistent.
    private static func refined(_ id: BoothLookID) -> BoothLook {
        let olive = id == .olive
        let studio = id == .studio
        let ground = studio ? "#151515" : olive ? "#1D2923" : "#292521"
        let card = studio ? "#252525" : olive ? "#2A3830" : "#38322C"
        let paper = studio ? "#F3F3EF" : "#F2EBDD"
        return BoothLook(id: id,
                         accent: ThemeAccent.color(paper)!, glow: .clear,
                         ground: ThemeAccent.color(ground)!, card: ThemeAccent.color(card)!,
                         flash: ThemeAccent.color(paper)!, ink: ThemeAccent.color(paper)!,
                         spark: ThemeAccent.color(olive ? "#AAB69A" : "#B6A48D")!,
                         displayFace: LookFace(family: studio ? "Space Grotesk" : "DM Serif Display", variable: studio),
                         bodyFace: LookFace(family: "Jost", variable: true), displayWeight: .regular,
                         groundTreatment: .paper, buttonShape: .plain,
                         motion: LookMotion(entrance: .easeOut(duration: 0.45), emphasis: .easeInOut(duration: 0.3),
                                            press: .easeOut(duration: 0.15), countdown: .easeInOut(duration: 0.3),
                                            pulseScale: 1, pulsePeriod: 4),
                         motif: .quietRule, cornerRadius: 10, ringThickness: 5)
    }

    /// Studio Obsidian / black or Soft Backdrop / white, whichever reads better on the accent.
    var accentInk: Color {
        if ThemeAccent.usesDarkInk(accent) {
            return id == .snapSpot ? SnapSpotBrand.studioObsidian : .black
        }
        return id == .snapSpot ? SnapSpotBrand.softBackdrop : .white
    }
    /// True when the Look's guest ground is light paper rather than a dark backdrop.
    var isLightGround: Bool {
        guard let c = ContrastGuard.rgb(ground) else { return false }
        return ContrastGuard.luminance(r: c.r, g: c.g, b: c.b) >= 0.45
    }
    /// The dark colour used for vignettes and scrims over live camera video (midnight indigo on a
    /// light stationery Look, the ground itself on dark Looks).
    var scrim: Color { isLightGround ? ink : ground }
    var countdownMotion: Animation { motion.countdown }

    /// Whether buttons set their labels in the body face: Black Tie's Poiret One is too thin for a
    /// label, Fall's Superclarendon too wide (a third wider than DM Serif Display, so "Tap to start:
    /// Photo strip" ran under the Attract Screen's Recently card on a phone), Toile uses Cormorant
    /// Semibold for engraved stationery crispness, and the refined Looks' flat buttons read as plain controls.
    var labelsInBodyFace: Bool { id == .blackTie || id == .fall || id == .toile || buttonShape == .plain || buttonShape == .snapSpotBlock }

    /// Approximation for code that still needs a system design (the party reel's title card).
    var displayDesign: Font.Design { id == .neonParty || id == .kidsPop ? .rounded : id == .snapSpot ? .default : .serif }

    // MARK: Type

    /// Display face at a size designed for the booth, sized for `metrics`. Prefer the guest steps below.
    func display(_ size: CGFloat, weight: Font.Weight? = nil) -> Font {
        displayFace.font(metrics.type(size), weight: weight ?? displayWeight)
    }

    /// Body face at a size designed for the booth, sized for `metrics`.
    func body(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        bodyFace.font(metrics.type(size), weight: weight)
    }

    /// Monospace metadata face (Space Mono on SnapSpot; falls back to body face on other Looks).
    func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        (monoFace ?? bodyFace).font(metrics.type(size), weight: weight)
    }

    /// Display headline tracking (`-0.02em` on SnapSpot per Brand Guidelines v1.0).
    func displayTracking(for size: CGFloat) -> CGFloat {
        id == .snapSpot ? SnapSpotBrand.displayTracking(for: metrics.type(size)) : 0
    }

    /// Tracked uppercase metadata spacing (`+0.12em` on SnapSpot, `+0.16em` elsewhere).
    func monoTracking(for size: CGFloat) -> CGFloat {
        metrics.type(size) * (monoFace != nil ? 0.12 : 0.14)
    }

    /// A system font (SF Symbols beside guest text) at a booth size, sized for `metrics`.
    func symbol(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: metrics.type(size), weight: weight)
    }

    /// Display face on a guest step (Display 96, Title 56, Body 36, Caption 28).
    func display(_ step: GuestTextStep) -> Font { display(step.size) }

    /// Body face on a guest step.
    func body(_ step: GuestTextStep, weight: Font.Weight = .medium) -> Font { body(step.size, weight: weight) }
}

/// Source files kept for code written against the five-theme system.
typealias BoothTheme = BoothLook

extension Event {
    var look: BoothLook { BoothLook.resolve(id: themeID, customAccent: customAccent) }
}

extension EnvironmentValues {
    @Entry var boothTheme: BoothLook = .resolve(id: .snapSpot)
    var boothLook: BoothLook {
        get { boothTheme }
        set { boothTheme = newValue }
    }
}
