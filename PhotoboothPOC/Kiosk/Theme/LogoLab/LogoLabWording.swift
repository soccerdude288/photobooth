import SwiftUI
import UIKit

extension LogoVariants {
    /// `place` drawn with `treatment`: the default clears the place's own version; anything else becomes it.
    func choosing(_ treatment: LogoTreatment, for place: LogoPlace) -> LogoVariants {
        var variants = self
        variants.set(treatment == defaultTreatment ? nil : treatment, for: place)
        return variants
    }

    /// `treatment` as the default. Places with their own version keep it, unless it is now the default.
    func makingDefault(_ treatment: LogoTreatment) -> LogoVariants {
        var variants = self
        variants.defaultTreatment = treatment
        for place in LogoPlace.allCases where variants.overrides[place] == treatment { variants.set(nil, for: place) }
        return variants
    }

    /// Whether these are exactly what `suggestion` would set.
    func matches(_ suggestion: LogoSuggestion) -> Bool { self == suggestion.variants }
}

/// The Logo lab's plain words (`LogoLabView`): what the lab sees in the logo, what each place draws it
/// over, and why a place shows the version it does. Never technical; no scores in sentences.
enum LogoLabWording {
    /// Under this share of its box covered by ink, a mark counts as thin (a script ring is about 0.03).
    static let thinCoverage = 0.12
    /// A mark or ground darker than this (relative luminance) counts as dark; lighter than `lightLuminance`, light.
    static let darkLuminance = 0.18
    static let lightLuminance = 0.55

    static func title(_ place: LogoPlace) -> String {
        switch place {
        case .corner: "Corner of the print"
        case .paper: "Paper panel"
        case .start: "Start screen"
        case .thankYou: "Thank-you screen"
        }
    }

    /// Short, for lists ("the paper panel uses the Original").
    static func shortName(_ place: LogoPlace) -> String {
        switch place {
        case .corner: "the corner"
        case .paper: "the paper panel"
        case .start: "the start screen"
        case .thankYou: "the thank-you screen"
        }
    }

    // MARK: The logo

    /// One line of what the lab sees, with a symbol for the list.
    struct Finding: Hashable {
        let text: String
        let systemImage: String
    }

    static func analysis(_ shape: LogoShape) -> [Finding] {
        var findings: [Finding] = []
        if let background = shape.background {
            let what = background.luminance > 0.8 ? "white" : background.luminance < 0.05 ? "black" : "a solid colour"
            findings.append(Finding(text: "Flattened onto \(what): the cleaned versions remove it", systemImage: "square.dashed"))
        }
        if shape.hasHaze {
            findings.append(Finding(text: "Faint haze around the mark: the cleaned versions clear it", systemImage: "aqi.low"))
        }
        let luminance = shape.dominantLuminance
        let tone = luminance < darkLuminance ? "dark" : luminance > lightLuminance ? "light" : "mid-tone"
        if shape.coverage < thinCoverage {
            switch tone {
            case "dark": findings.append(Finding(text: "Thin, dark lines: may get lost on dark backgrounds", systemImage: "scribble"))
            case "light": findings.append(Finding(text: "Thin, light lines: may get lost on light backgrounds", systemImage: "scribble"))
            default: findings.append(Finding(text: "Thin lines: need strong contrast behind them", systemImage: "scribble"))
            }
        } else {
            switch tone {
            case "dark": findings.append(Finding(text: "A dark mark: stands out on light backgrounds, not dark ones", systemImage: "circle.lefthalf.filled"))
            case "light": findings.append(Finding(text: "A light mark: stands out on dark backgrounds, not light ones", systemImage: "circle.righthalf.filled"))
            default: findings.append(Finding(text: "A mid-tone mark: neither very light nor very dark", systemImage: "circle.lefthalf.filled"))
            }
        }
        if shape.isRoundish {
            findings.append(Finding(text: "Round or square: a disc behind it is one of the options", systemImage: "circle.circle"))
        } else if shape.aspect > 2 {
            findings.append(Finding(text: "A wide wordmark", systemImage: "textformat"))
        }
        return findings
    }

    // MARK: Variants

    /// A variant's name: its colour, then its backing.
    static func name(_ treatment: LogoTreatment) -> String {
        let cleaned = treatment.clean != .none
        var name: String
        switch treatment.colour {
        case .original: name = cleaned ? "Original, cleaned" : "Original"
        case .ivory: name = "Ivory"
        case .white: name = "White"
        case .black: name = "Black"
        case .ink: name = "Look's ink"
        case .accent: name = "Accent colour"
        case .custom: name = "Own colour"
        }
        switch treatment.backing {
        case .none, .shadow: break
        case .disc(let tone): name += " on a \(tone == .light ? "light" : "dark") disc"
        case .plate(let tone): name += " on a \(tone == .light ? "light" : "dark") plate"
        case .halo: name += " with an outline"
        }
        return name
    }

    static func phrase(_ verdict: LogoSuggestion.Verdict) -> String {
        switch verdict {
        case .readsWell: "reads well"
        case .borderline: "is borderline"
        case .getsLost: "gets lost"
        }
    }

    /// "Suggested: Ivory as the default; the paper panel keeps the Original."
    static func summary(_ suggestion: LogoSuggestion) -> String {
        let defaultName = name(suggestion.defaultTreatment)
        let own = LogoPlace.allCases.compactMap { place in
            suggestion.overrides[place].map { "\(shortName(place)) uses \(name($0))" }
        }
        if own.isEmpty { return "Suggested: \(defaultName) everywhere." }
        return "Suggested: \(defaultName) as the default; " + own.joined(separator: ", ") + "."
    }

    /// Why the default is the default: "Ivory reads well in 3 of the 4 places."
    static func defaultReason(_ variants: LogoVariants, suggestion: LogoSuggestion) -> String? {
        let scored = LogoPlace.allCases.compactMap { suggestion.places[$0] }
        guard !scored.isEmpty else { return nil }
        let reading = scored.filter { $0.score(for: variants.defaultTreatment)?.verdict == .readsWell }.count
        let places = scored.count == 1 ? "the one place checked" : "\(reading) of the \(scored.count) places checked"
        if scored.count == 1 { return "\(name(variants.defaultTreatment)) \(reading == 1 ? "reads well" : "doesn't read well") in \(places)." }
        return "\(name(variants.defaultTreatment)) reads well in \(places)."
    }

    // MARK: Places

    /// What `place` draws the logo over. `scored` false: the Layout doesn't use the place.
    static func behind(_ place: LogoPlace, look: BoothLook, scored: Bool, worstBackdrop: String?, backdropCount: Int) -> String {
        switch place {
        case .corner:
            guard scored else { return "Not used by this Layout: it has no logo spot over the photo." }
            let hardest = worstBackdrop.map { " Hardest: \($0)." } ?? ""
            return "Over the photo, checked against \(backdropCount) \(backdropCount == 1 ? "backdrop" : "backdrops").\(hardest)"
        case .paper:
            guard scored else { return "Not used by this Layout: it has no paper panel for the logo." }
            return "On the print template's paper, beside the photos."
        case .start:
            let ground = LogoRGB(UIColor(look.ground)).luminance
            let tone = ground < darkLuminance ? "a dark ground" : ground > lightLuminance ? "a light ground" : "a mid-tone ground"
            return "On \(look.name)'s start screen: \(tone)."
        case .thankYou:
            let hardest = worstBackdrop.map { " Hardest: \($0)." } ?? ""
            return "Over the camera view, blurred and dimmed.\(hardest)"
        }
    }

    /// Why `place` shows the version it does, against the lab's scores. Nil before the lab has scored it.
    static func why(_ place: LogoPlace, variants: LogoVariants, suggestion: LogoSuggestion?) -> String? {
        guard let advice = suggestion?.places[place] else { return nil }
        let current = variants.treatment(for: place)
        let best = advice.best
        let atCurrent = advice.score(for: current)
        var hint = ""
        if current != best.treatment, let atCurrent, best.verdict > atCurrent.verdict {
            hint = " \(name(best.treatment)) would read better."
        }
        if variants.isOverridden(place) {
            if let atDefault = advice.score(for: variants.defaultTreatment), current == best.treatment,
               atDefault.verdict < best.verdict || atDefault.score < best.score {
                return "The default (\(name(variants.defaultTreatment))) \(phrase(atDefault.verdict)) here, so this place has its own version."
            }
            return "Your own choice for this place." + hint
        }
        if !current.isOriginal, let original = advice.score(for: .original), original.verdict < .readsWell,
           let atCurrent, atCurrent.verdict > original.verdict {
            return "The original \(phrase(original.verdict)) here; the default \(phrase(atCurrent.verdict))."
        }
        guard let atCurrent else { return "Follows the default." + hint }
        return "The default \(phrase(atCurrent.verdict)) here." + hint
    }
}
