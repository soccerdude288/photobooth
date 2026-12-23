import SwiftUI
import UIKit

// Shared look for the Photo Session screens and the guest failure screens.
// Names carry a `Photo` prefix so they can't clash with other guest slices.

/// Colours and helpers from the design files.
enum PhotoGuestStyle {
    /// Secondary guest text, rgba(235,235,245,0.7). Kept for backdrops over live video; prefer `theme.ink.opacity(0.74)`.
    static let secondaryText = Color(red: 235 / 255, green: 235 / 255, blue: 245 / 255).opacity(0.7)
    /// Track behind progress bars, rgba(120,120,128).
    static let track = Color(red: 120 / 255, green: 120 / 255, blue: 128 / 255)
    /// The warm white of the Shot flash, rgba(255,250,235).
    static let flashWarm = Color(red: 1, green: 250 / 255, blue: 235 / 255)

    static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

/// The screen copy that depends on Session state.
enum PhotoScreenText {
    /// Shot moment: "Looking good. 2 more" after the first of three Shots, "One more!" when one is left,
    /// "Nailed it." after the last.
    static func shotMomentTitle(shot: Int, of total: Int) -> String {
        let left = total - shot
        switch left {
        case 2...: return "Looking good. \(left) more"
        case 1: return "One more!"
        default: return "Nailed it."
        }
    }

    /// Countdown: "Photo 1 of 3".
    static func photoNumber(shot: Int, of total: Int) -> String { "Photo \(shot) of \(total)" }

    /// The countdown ring's fill, 0...1: remaining / total (0 when there's no total).
    static func ringFraction(remaining: Int, total: Int) -> Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(remaining) / Double(total)))
    }
}

/// One dot per Shot: Shots already taken white, the current one yellow, later ones dim.
struct PhotoProgressDots: View {
    enum DotState: Equatable { case taken, current, upcoming }

    let current: Int
    let total: Int
    @Environment(\.boothTheme) private var theme
    @Environment(\.guestMetrics) private var m
    /// Dot diameter at booth size.
    var size: CGFloat = 16
    /// True when sitting over the Look's ground (portrait deck) instead of over live camera video.
    var onGround: Bool = false

    static func state(ofDot dot: Int, current: Int) -> DotState {
        dot < current ? .taken : dot == current ? .current : .upcoming
    }

    var body: some View {
        let diameter = m.pick(size, compact: (size * 0.6).rounded())
        HStack(spacing: m.pick(10, compact: 6)) {
            ForEach(1...max(total, 1), id: \.self) { dot in
                Circle()
                    .fill(color(for: Self.state(ofDot: dot, current: current)))
                    .frame(width: diameter, height: diameter)
            }
        }
        .accessibilityHidden(true)
    }

    private func color(for state: DotState) -> Color {
        let base: Color = (onGround && theme.isLightGround) ? theme.ink : .white
        switch state {
        case .taken: return base
        case .current: return theme.accent
        case .upcoming: return base.opacity(0.3)
        }
    }
}

/// An image filling the screen (aspect fill, clipped) without pushing the layout past the
/// screen edges. Used for Shots, which are never mirrored.
struct PhotoFillImage: View {
    let image: UIImage

    var body: some View {
        Color.black
            .overlay {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
            .clipped()
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// A blurred, dimmed backdrop (Thank you, Hang on). The real preview is an AVFoundation layer
/// that a SwiftUI blur may not reach, so a material sits on top as well: that one blurs
/// whatever is behind it.
struct PhotoBlurredBackdrop<Content: View>: View {
    var radius: CGFloat = 40
    var dim: Double = 0.45
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .blur(radius: radius, opaque: true)
            .overlay { Rectangle().fill(.ultraThinMaterial) }
            .overlay { Color.black.opacity(dim) }
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// A thin left-to-right bar (Making your print, Review's auto-advance).
struct PhotoProgressBar: View {
    var fraction: Double
    var height: CGFloat
    var trackOpacity: Double
    var fill: Color
    var rounded = true

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: rounded ? height / 2 : 0)
        shape
            .fill(PhotoGuestStyle.track.opacity(trackOpacity))
            .overlay(alignment: .leading) {
                shape
                    .fill(fill)
                    .scaleEffect(x: max(0, min(1, fraction)), y: 1, anchor: .leading)
            }
            .clipShape(shape)
            .frame(height: height)
            .accessibilityHidden(true)
    }
}
