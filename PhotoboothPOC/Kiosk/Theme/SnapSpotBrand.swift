import SwiftUI
import UIKit

/// SnapSpot Booth Brand Identity & Visual Standards v1.0.
///
/// Governs all product surfaces (launch splash, Onboarding, PIN pad, Operator Mode, Remote,
/// App Icon) and anchors the flagship `.snapSpot` Event Look. Semantic status indicators
/// (`StatusLevel`: green / yellow / red) remain strictly separate from these brand accents.
enum SnapSpotBrand {
    // MARK: - Core 4-Color Palette

    /// Primary brand accent (`#FF4D6D`, RGB 255/77/109).
    /// Primary CTA buttons, shutter triggers, highlights, and the `BOOTH` sub-label.
    static let flashCoralHex = "#FF4D6D"
    static let flashCoral = Color(red: 255.0 / 255.0, green: 77.0 / 255.0, blue: 109.0 / 255.0)
    static let flashCoralUI = UIColor(red: 255.0 / 255.0, green: 77.0 / 255.0, blue: 109.0 / 255.0, alpha: 1)

    /// Primary dark & UI base (`#141418`, RGB 20/20/24).
    /// Dark-mode surfaces, splash backdrop, dark scrims, and headlines on light grounds.
    static let studioObsidianHex = "#141418"
    static let studioObsidian = Color(red: 20.0 / 255.0, green: 20.0 / 255.0, blue: 24.0 / 255.0)
    static let studioObsidianUI = UIColor(red: 20.0 / 255.0, green: 20.0 / 255.0, blue: 24.0 / 255.0, alpha: 1)

    /// Primary light ground (`#FAF8F5`, RGB 250/248/245).
    /// Print paper, light-mode UI cards, and high-contrast ink on dark surfaces.
    static let softBackdropHex = "#FAF8F5"
    static let softBackdrop = Color(red: 250.0 / 255.0, green: 248.0 / 255.0, blue: 245.0 / 255.0)
    static let softBackdropUI = UIColor(red: 250.0 / 255.0, green: 248.0 / 255.0, blue: 245.0 / 255.0, alpha: 1)

    /// Secondary accent (`#7B5CFF`, RGB 123/92/255).
    /// Active UI states, secondary tags, selection highlights, AI accents, and lower S monogram.
    static let electricVioletHex = "#7B5CFF"
    static let electricViolet = Color(red: 123.0 / 255.0, green: 92.0 / 255.0, blue: 255.0 / 255.0)
    static let electricVioletUI = UIColor(red: 123.0 / 255.0, green: 92.0 / 255.0, blue: 255.0 / 255.0, alpha: 1)

    // MARK: - Derived Neutral Surfaces (Studio Obsidian / Soft Backdrop family only)

    /// Elevated dark card / row surface one step above `studioObsidian` (`#1D1D23`).
    static let obsidianElevatedHex = "#1D1D23"
    static let obsidianElevated = Color(red: 29.0 / 255.0, green: 29.0 / 255.0, blue: 35.0 / 255.0)

    /// Subtle hairline border / divider on dark surfaces (`#2B2B34`).
    static let obsidianBorder = Color(red: 43.0 / 255.0, green: 43.0 / 255.0, blue: 52.0 / 255.0)

    /// Secondary ink on dark surfaces (`softBackdrop` at 68%).
    static let inkSecondary = softBackdrop.opacity(0.68)

    /// Muted ink / placeholders on dark surfaces (`softBackdrop` at 42%).
    static let inkMuted = softBackdrop.opacity(0.42)

    /// Accessible dark ink on `flashCoral` buttons (`studioObsidian`: 5.71:1 WCAG AA contrast).
    static let inkOnCoral = studioObsidian

    /// Accessible light ink on `electricViolet` fills (`softBackdrop`: 4.14:1 large/bold contrast).
    static let inkOnViolet = softBackdrop

    // MARK: - Brand Constants

    static let appDisplayName = "SnapSpot Booth"
    static let shortName = "SnapSpot"

    // MARK: - Typography

    static let displayFamily = "Bricolage Grotesque"
    static let bodyFamily = "Plus Jakarta Sans"
    static let monoFamily = "Space Mono"

    /// Headings & Display: Bricolage Grotesque (SemiBold 600 / Bold 700, tight tracking -0.02em).
    static func display(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        Font.custom(displayFamily, fixedSize: size).weight(weight)
    }

    /// Relative display font for Operator/Remote surfaces that scale with Dynamic Type.
    static func displayRelative(_ size: CGFloat, relativeTo style: Font.TextStyle = .title2, weight: Font.Weight = .bold) -> Font {
        Font.custom(displayFamily, size: size, relativeTo: style).weight(weight)
    }

    /// Tight display tracking (`-0.02em`).
    static func displayTracking(for size: CGFloat) -> CGFloat {
        -0.02 * size
    }

    /// Body & UI Copy: Plus Jakarta Sans (Regular 400 / Medium 500).
    static func body(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        Font.custom(bodyFamily, fixedSize: size).weight(weight)
    }

    static func bodyRelative(_ size: CGFloat, relativeTo style: Font.TextStyle = .body, weight: Font.Weight = .regular) -> Font {
        Font.custom(bodyFamily, size: size, relativeTo: style).weight(weight)
    }

    /// Accents & Metadata: Space Mono (Regular 400 / Bold 700, uppercase tracked +0.12em).
    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let name = isBoldMono(weight) ? "SpaceMono-Bold" : "SpaceMono-Regular"
        return Font.custom(name, fixedSize: size)
    }

    static func monoRelative(_ size: CGFloat, relativeTo style: Font.TextStyle = .caption, weight: Font.Weight = .regular) -> Font {
        let name = isBoldMono(weight) ? "SpaceMono-Bold" : "SpaceMono-Regular"
        return Font.custom(name, size: size, relativeTo: style)
    }

    /// Tracked uppercase metadata spacing (`+0.12em`).
    static func monoTracking(for size: CGFloat) -> CGFloat {
        0.12 * size
    }

    static func uiMonoFont(size: CGFloat, bold: Bool = false) -> UIFont {
        UIFont(name: bold ? "SpaceMono-Bold" : "SpaceMono-Regular", size: size)
            ?? UIFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
    }

    private static func isBoldMono(_ weight: Font.Weight) -> Bool {
        weight == .semibold || weight == .bold || weight == .heavy || weight == .black
    }
}

// MARK: - SwiftUI Helpers

extension View {
    /// Applies the SnapSpot Booth Studio Obsidian canvas behind grouped Lists and Forms.
    func snapSpotCanvas() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(SnapSpotBrand.studioObsidian.ignoresSafeArea())
    }

    /// Styled tracked uppercase Space Mono metadata eyebrow (`+0.12em`).
    func snapSpotEyebrow(size: CGFloat = 11, color: Color = SnapSpotBrand.inkSecondary) -> some View {
        self
            .font(SnapSpotBrand.monoRelative(size, relativeTo: .caption2, weight: .bold))
            .tracking(SnapSpotBrand.monoTracking(for: size))
            .textCase(.uppercase)
            .foregroundStyle(color)
    }
}
