import Foundation

/// Where the Event's host logo is drawn. Each place can use its own
/// variant of the logo (`LogoVariants`).
enum LogoPlace: String, Codable, CaseIterable, Hashable, Sendable {
    /// The small corner logo over the photo (`CompositeRenderer.drawCornerLogo`).
    case corner
    /// A designed print template's paper panel (`PrintArtwork.drawLogo`).
    case paper
    /// The Attract Screen (`HostLogoView`).
    case start
    /// The thank-you screen (`HostLogoView`).
    case thankYou
}

/// The changes one variant makes to the imported logo, all reversible from the original.
/// `.original` changes nothing. Rendered by `LogoVariantRenderer`.
///
/// Decoding is tolerant: a missing field is "no change", and an unknown colour or backing a newer build
/// saved reads as no change too.
struct LogoTreatment: Codable, Hashable, Sendable {
    /// Clean-up before anything else.
    struct Clean: Codable, Hashable, Sendable {
        /// Key out a flattened white (or solid) background.
        var removeBackground = false
        /// Clear a near-invisible haze.
        var clearHaze = false
        /// Trim clear margins (`HostLogoImport.trimmed`).
        var trim = false

        static let none = Clean()

        init(removeBackground: Bool = false, clearHaze: Bool = false, trim: Bool = false) {
            self.removeBackground = removeBackground
            self.clearHaze = clearHaze
            self.trim = trim
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            removeBackground = (try? c.decodeIfPresent(Bool.self, forKey: .removeBackground)) ?? false
            clearHaze = (try? c.decodeIfPresent(Bool.self, forKey: .clearHaze)) ?? false
            trim = (try? c.decodeIfPresent(Bool.self, forKey: .trim)) ?? false
        }
    }

    /// What colour every visible pixel becomes (alpha kept).
    enum Colour: Codable, Hashable, Sendable {
        case original
        /// `#FAF5EB`.
        case ivory
        case white
        case black
        /// The Look's ink.
        case ink
        /// The Event's accent.
        case accent
        /// A picked colour, `#RRGGBB`.
        case custom(String)
    }

    /// Light or dark, for a disc or plate.
    enum Tone: String, Codable, Hashable, Sendable, CaseIterable {
        case light, dark
    }

    /// What sits behind the mark.
    enum Backing: Codable, Hashable, Sendable {
        case none
        /// A soft shadow: today's corner and screen look.
        case shadow
        /// A disc behind the mark (round or square marks only).
        case disc(Tone)
        /// A rounded plate behind the mark (round or square marks only).
        case plate(Tone)
        /// An outline in a contrasting colour.
        case halo
    }

    var clean: Clean
    var colour: Colour
    var backing: Backing

    /// No change: the imported logo as it is.
    static let original = LogoTreatment()

    init(clean: Clean = .none, colour: Colour = .original, backing: Backing = .none) {
        self.clean = clean
        self.colour = colour
        self.backing = backing
    }

    var isOriginal: Bool { self == .original }

    private enum CodingKeys: String, CodingKey { case clean, colour, backing }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clean = (try? c.decodeIfPresent(Clean.self, forKey: .clean)) ?? .none
        colour = (try? c.decodeIfPresent(Colour.self, forKey: .colour)) ?? .original
        backing = (try? c.decodeIfPresent(Backing.self, forKey: .backing)) ?? .none
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(clean, forKey: .clean)
        try c.encode(colour, forKey: .colour)
        try c.encode(backing, forKey: .backing)
    }
}

/// The Event's logo variants: one default treatment, and overrides for the places that differ.
/// A place without an
/// override uses the default.
struct LogoVariants: Codable, Hashable, Sendable {
    var defaultTreatment: LogoTreatment
    private(set) var overrides: [LogoPlace: LogoTreatment]

    /// Every place shows the logo as imported.
    static let original = LogoVariants()

    init(defaultTreatment: LogoTreatment = .original, overrides: [LogoPlace: LogoTreatment] = [:]) {
        self.defaultTreatment = defaultTreatment
        self.overrides = overrides
    }

    /// What `place` draws: its override, else the default.
    func treatment(for place: LogoPlace) -> LogoTreatment { overrides[place] ?? defaultTreatment }

    /// Overrides `place` with `treatment`; nil clears the override, so `place` follows the default again.
    mutating func set(_ treatment: LogoTreatment?, for place: LogoPlace) { overrides[place] = treatment }

    /// Whether `place` has its own treatment rather than following the default.
    func isOverridden(_ place: LogoPlace) -> Bool { overrides[place] != nil }

    private enum CodingKeys: String, CodingKey { case defaultTreatment = "default", overrides }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        defaultTreatment = (try? c.decodeIfPresent(LogoTreatment.self, forKey: .defaultTreatment)) ?? .original
        // A place a newer build saved is dropped, not the whole set.
        let raw = (try? c.decodeIfPresent([String: LogoTreatment].self, forKey: .overrides)) ?? [:]
        overrides = Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in LogoPlace(rawValue: key).map { ($0, value) } })
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(defaultTreatment, forKey: .defaultTreatment)
        try c.encode(Dictionary(uniqueKeysWithValues: overrides.map { ($0.key.rawValue, $0.value) }), forKey: .overrides)
    }
}
