import SwiftUI

/// Sizes for the guest screens, worked out from the window they're drawn in.
///
/// The booth iPad (any window with a short side of at least `compactBelow`) gets today's numbers
/// exactly: every helper returns its booth argument unchanged. A short window (an iPhone in
/// landscape) is *compact*: lengths shrink with the window's height, type shrinks less and has a
/// floor, and content keeps clear of the safe area (Dynamic Island, rounded corners, home indicator).
///
/// Screens read it with `@Environment(\.guestMetrics)` and write booth numbers through it:
/// `m.scaled(570)`, `m.pick(.horizontal, compact: .vertical)`. Fonts from `look.display(_:)` and
/// `look.body(_:)` are already sized, because the guest layer sizes the Look with the same metrics.
struct GuestMetrics: Equatable, Sendable {
    /// The window, in points. The guest layer ignores the safe area, so its coordinates are the window's.
    let size: CGSize
    /// The window's safe-area insets.
    let safeArea: EdgeInsets
    /// 1 on the booth; on a compact window, its short side over the booth's 834 pt.
    let scale: CGFloat

    /// The booth iPad the guest screens were designed on (iPad Pro 11", landscape).
    static let designSize = CGSize(width: 1194, height: 834)
    /// A window whose short side is under this is compact. The smallest iPad (mini, 744 pt) isn't.
    static let compactBelow: CGFloat = 600
    /// Type never shrinks below this on a compact window.
    static let minimumType: CGFloat = 15

    static let booth = GuestMetrics(size: designSize, safeArea: EdgeInsets())

    init(size: CGSize, safeArea: EdgeInsets) {
        self.size = size
        self.safeArea = safeArea
        let short = min(size.width, size.height)
        scale = short > 0 && short < Self.compactBelow ? short / Self.designSize.height : 1
    }

    /// How much the guest layer shrinks to fit a booth-sized window smaller than `designSize` (an
    /// iPad mini, or an iPad Pro 11" with Display Zoom): the layer is laid out at `size / fit` and
    /// scaled down, so its numbers stay the booth's. 1 on the booth, a bigger iPad and a compact window.
    static func fit(_ size: CGSize) -> CGFloat {
        let short = min(size.width, size.height), long = max(size.width, size.height)
        guard short >= compactBelow else { return 1 }
        return min(1, short / designSize.height, long / designSize.width)
    }

    /// A phone-sized window. Use it to change structure, not just size; in landscape it's short.
    var isCompact: Bool { scale < 1 }

    /// An upright window (`BoothOrientation`), on a phone or an iPad: guest screens stack, with the
    /// live preview above the controls (`PortraitStage`).
    var isPortrait: Bool { size.height > size.width }

    /// A phone in landscape, too short to stack a screen's parts.
    var isShort: Bool { isCompact && !isPortrait }

    /// `booth` on the booth, `compact` on a compact window.
    func pick<T>(_ booth: T, compact: T) -> T { isCompact ? compact : booth }

    /// A length designed for the booth, at this window's scale.
    func scaled(_ length: CGFloat) -> CGFloat { isCompact ? length * scale : length }

    /// A type size designed for the booth. Shrinks about 0.4× on a phone (less than lengths do,
    /// since a phone booth is read at arm's length) and never below `minimumType`.
    func type(_ size: CGFloat) -> CGFloat {
        guard isCompact else { return size }
        return max(Self.minimumType, 12 + (size - 12) * scale * 0.86)
    }

    // MARK: Buttons

    /// Guest button height: 120 pt on the booth; on a phone a thumb-sized 64 pt or more.
    var buttonHeight: CGFloat { isCompact ? max(64, min(size.width, size.height) * 0.16) : 120 }
    /// Horizontal padding inside a primary or secondary button.
    var buttonPadding: CGFloat { isCompact ? 22 : 44 }

    // MARK: Insets

    /// The booth's margin between the screen edge and guest content.
    static let boothInset: CGFloat = 46

    /// From each screen edge to guest content: 46 pt on the booth, the safe area plus 16 pt on a phone.
    var insets: EdgeInsets {
        guard isCompact else {
            return EdgeInsets(top: Self.boothInset, leading: Self.boothInset, bottom: Self.boothInset, trailing: Self.boothInset)
        }
        // Upright, the top inset already clears the Dynamic Island, with the Status Light beside it.
        return EdgeInsets(top: max(safeArea.top, 0) + (isPortrait ? 8 : 16), leading: safeArea.leading + 16,
                          bottom: max(safeArea.bottom, 0) + 12, trailing: safeArea.trailing + 16)
    }

    /// The window less `insets`: the room guest content has.
    var content: CGRect {
        let i = insets
        return CGRect(x: i.leading, y: i.top, width: max(0, size.width - i.leading - i.trailing),
                      height: max(0, size.height - i.top - i.bottom))
    }

    // MARK: Status Light

    /// From the top and right edges to the centre of the Status Light's dot on the booth.
    static let statusLightInset: CGFloat = StatusLightView.edgeInset + StatusLightView.diameter / 2

    /// The centre of the Status Light's dot. On a phone it clears the Dynamic Island and the
    /// display's rounded corner. The dot stays 18 pt everywhere: it's read from across the room.
    var statusLightCenter: CGPoint {
        let inset = Self.statusLightInset
        guard isCompact else { return CGPoint(x: size.width - inset, y: inset) }
        // Upright, it sits in the ear beside the Dynamic Island, above the guest content.
        if isPortrait { return CGPoint(x: size.width - inset - 5, y: max(inset, safeArea.top / 2 + 4)) }
        return CGPoint(x: size.width - max(inset, safeArea.trailing + 17), y: max(inset, safeArea.top + 17))
    }

    /// Where a press and hold opens the PIN pad: a square centred on the Status Light's dot.
    var operatorHoldZone: CGRect {
        let c = statusLightCenter, side = OperatorEntryHold.zoneSize
        return CGRect(x: c.x - side / 2, y: c.y - side / 2, width: side, height: side)
    }
}

extension EnvironmentValues {
    /// Set by the guest layer from its window. Operator Mode keeps `.booth`.
    @Entry var guestMetrics: GuestMetrics = .booth
}

extension View {
    /// Draws content laid out for the booth's proportions, shrunk to fit a compact window: for
    /// decoration drawn with absolute booth coordinates (grounds, motifs, glows). No change on the booth.
    func boothDesignScaled(_ metrics: GuestMetrics) -> some View {
        modifier(BoothDesignScaled(metrics: metrics))
    }
}

private struct BoothDesignScaled: ViewModifier {
    let metrics: GuestMetrics

    func body(content: Content) -> some View {
        if metrics.isCompact {
            GeometryReader { proxy in
                content
                    .frame(width: proxy.size.width / metrics.scale, height: proxy.size.height / metrics.scale)
                    .scaleEffect(metrics.scale, anchor: .topLeading)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }
        } else {
            content
        }
    }
}
