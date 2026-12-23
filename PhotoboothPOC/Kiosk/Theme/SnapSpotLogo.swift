import SwiftUI
import UIKit

/// Official SnapSpot Booth logo lockups from Brand Guidelines v1.0 (Pages 3–5).
enum SnapSpotLogoVariant: String, CaseIterable, Sendable {
    /// Primary stacked lockup for dark Studio Obsidian surfaces & launch splash.
    case stackedDark
    /// Primary stacked lockup for Soft Backdrop / white grounds.
    case stackedLight
    /// Horizontal lockup for dark navigation bars / sidebars.
    case horizontalDark
    /// Horizontal lockup for light navigation bars / headers.
    case horizontalLight
    /// Standalone S viewfinder mark for dark grounds (with Soft Backdrop flash spark).
    case markDark
    /// Standalone S viewfinder mark for light grounds (with Studio Obsidian flash spark).
    case markLight
    /// 1-Color Studio Obsidian stacked lockup for light print & monochrome docs.
    case monochromeDark
    /// 1-Color Soft Backdrop reversed stacked lockup for dark photography & scrims.
    case monochromeReversed

    var assetName: String {
        switch self {
        case .stackedDark: "SnapSpotLogoStackedDark"
        case .stackedLight: "SnapSpotLogoStackedLight"
        case .horizontalDark: "SnapSpotLogoHorizontalDark"
        case .horizontalLight: "SnapSpotLogoHorizontalLight"
        case .markDark: "SnapSpotMarkDark"
        case .markLight: "SnapSpotMarkLight"
        case .monochromeDark: "SnapSpotLogoMonochromeDark"
        case .monochromeReversed: "SnapSpotLogoMonochromeReversed"
        }
    }

    var isStacked: Bool {
        switch self {
        case .stackedDark, .stackedLight, .monochromeDark, .monochromeReversed: true
        case .horizontalDark, .horizontalLight, .markDark, .markLight: false
        }
    }

    /// Below 100 pt wide, stacked lockups automatically switch to the standalone S viewfinder mark
    /// per Brand Guidelines v1.0 Page 5 ("Minimum Size").
    static let minimumStackedDigitalWidth: CGFloat = 100

    /// Resolves the actual lockup rendered at a target width, enforcing the minimum-size rule.
    func resolved(forWidth width: CGFloat?) -> SnapSpotLogoVariant {
        guard isStacked, let width, width < Self.minimumStackedDigitalWidth else { return self }
        switch self {
        case .stackedDark, .monochromeReversed: return .markDark
        case .stackedLight, .monochromeDark: return .markLight
        default: return self
        }
    }

    /// Minimum clear space equal to the cap height of "S" in SnapSpot, expressed as a fraction of
    /// the rendered height for each lockup's proportions.
    var clearSpaceFractionOfHeight: CGFloat {
        switch self {
        case .stackedDark, .stackedLight, .monochromeDark, .monochromeReversed: 0.14
        case .horizontalDark, .horizontalLight: 0.28
        case .markDark, .markLight: 0.18
        }
    }

    func uiImage(bundle: Bundle = .main) -> UIImage? {
        UIImage(named: assetName, in: bundle, with: nil)
    }
}

/// Renders an official SnapSpot Booth logo lockup while enforcing Brand Guidelines v1.0:
/// - Locked native aspect ratio (never stretched or skewed)
/// - Immutable Flash Coral / Electric Violet strokes
/// - Zero drop shadows or 3D bevels
/// - Clear space >= cap height of "S" on all four sides (default on)
/// - Automatic switch from stacked lockup to standalone S mark below 100 pt wide
struct SnapSpotLogo: View {
    let variant: SnapSpotLogoVariant
    /// Target width in points (optional). When set below 100 pt on a stacked lockup, switches to
    /// the standalone S viewfinder mark automatically.
    var width: CGFloat? = nil
    /// Target height in points (optional).
    var height: CGFloat? = nil
    /// Enforces minimum clear space equal to the height of "S" on all four sides.
    var enforcesClearSpace: Bool = true
    /// Wraps the logo in a dark Studio Obsidian scrim when placed over busy photography.
    var onPhotography: Bool = false

    var resolvedVariant: SnapSpotLogoVariant {
        variant.resolved(forWidth: width)
    }

    private var clearSpace: CGFloat {
        guard enforcesClearSpace else { return 0 }
        let basis = height ?? width ?? 120
        return (basis * resolvedVariant.clearSpaceFractionOfHeight).rounded()
    }

    var body: some View {
        let active = resolvedVariant
        Image(active.assetName)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: width, height: height)
            .padding(clearSpace)
            .background {
                if onPhotography {
                    RoundedRectangle(cornerRadius: max(12, clearSpace), style: .continuous)
                        .fill(SnapSpotBrand.studioObsidian.opacity(0.86))
                }
            }
            .accessibilityLabel(SnapSpotBrand.appDisplayName)
    }
}
