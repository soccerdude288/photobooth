import SwiftUI

// The booth's design system: type scale, surfaces, buttons, motion.
// Guest screens read the Look from `\.boothLook` and build only from these pieces.

/// The four guest type steps, at their booth sizes. Nothing on a guest screen is smaller than
/// `.caption`. `look.display(_:)` and `look.body(_:)` size them for the window (`GuestMetrics.type`).
enum GuestTextStep: CGFloat, Sendable {
    case display = 96, title = 56, body = 36, caption = 28
    var size: CGFloat { rawValue }
}

/// Motion durations shared by every Look; the Look's personality (`LookMotion`) supplies the curves.
enum BoothMotion {
    static let fast = 0.18
    static let base = 0.35
    static let slow = 0.6
}

/// The booth's guest touch target and margin. Read `GuestMetrics` (`buttonHeight`, `insets`)
/// instead, which gives these on the booth and phone sizes on an iPhone.
enum BoothMetrics {
    static let buttonHeight: CGFloat = 120
    static let screenInset: CGFloat = GuestMetrics.boothInset
}

// MARK: Surfaces

/// Opaque dark under text that sits over the live feed.
private struct BoothScrim: ViewModifier {
    @Environment(\.boothLook) private var look
    let radius: CGFloat?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: look.metrics.scaled(radius ?? look.cornerRadius), style: .continuous)
        content
            .background(look.ground.opacity(0.9), in: shape)
            .overlay { shape.strokeBorder(look.accent.opacity(0.35), lineWidth: 1.5) }
    }
}

/// A solid card, one step above the ground.
private struct BoothCard: ViewModifier {
    @Environment(\.boothLook) private var look
    let radius: CGFloat?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: look.metrics.scaled(radius ?? look.cornerRadius), style: .continuous)
        content
            .background(look.card, in: shape)
            .overlay { shape.strokeBorder(look.ink.opacity(0.14), lineWidth: 1.5) }
    }
}

/// Real glass, for the few floating controls over regions that don't carry meaning.
private struct BoothGlass: ViewModifier {
    @Environment(\.boothLook) private var look
    let radius: CGFloat?

    func body(content: Content) -> some View {
        content.glassEffect(.regular, in: .rect(cornerRadius: look.metrics.scaled(radius ?? look.cornerRadius)))
    }
}

extension View {
    /// Opaque dark surface for text over the live feed.
    func boothScrim(radius: CGFloat? = nil) -> some View { modifier(BoothScrim(radius: radius)) }
    /// Solid card surface.
    func boothCard(radius: CGFloat? = nil) -> some View { modifier(BoothCard(radius: radius)) }
    /// Glass for floating controls only. Never for primary buttons or reading text.
    func boothGlass(radius: CGFloat? = nil) -> some View { modifier(BoothGlass(radius: radius)) }
}

/// A band of the Look's ground that fades to nothing: the local scrim behind a headline or button row.
struct BoothScrimBand: View {
    enum Edge { case top, bottom }
    @Environment(\.boothLook) private var look
    var edge: Edge
    var strength: Double = 0.88

    var body: some View {
        LinearGradient(stops: [.init(color: look.ground.opacity(strength), location: 0),
                               .init(color: look.ground.opacity(strength * 0.85), location: 0.55),
                               .init(color: look.ground.opacity(0), location: 1)],
                       startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: Buttons

enum BoothButtonKind: Sendable { case primary, secondary, tertiary }

/// Cut-corner rectangle for the Black Tie ticket buttons.
struct ChamferedRectangle: Shape {
    var cut: CGFloat
    func path(in rect: CGRect) -> Path {
        let c = min(cut, rect.height / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + c, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - c, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + c))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - c))
        p.addLine(to: CGPoint(x: rect.maxX - c, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + c, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - c))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + c))
        p.closeSubpath()
        return p
    }
}

/// Round shoulders over a flat foot with small corners: Halloween's tombstone-and-church-window
/// buttons. The shoulders are as round as the shape is tall, so a wide button reads as an arch.
struct ArchedRectangle: Shape {
    var foot: CGFloat
    func path(in rect: CGRect) -> Path {
        let top = min(rect.height * 0.5, rect.width / 2)
        let bottom = min(foot, rect.height / 2, rect.width / 2)
        return Path(roundedRect: rect, cornerRadii: RectangleCornerRadii(topLeading: top, bottomLeading: bottom,
                                                                          bottomTrailing: bottom, topTrailing: top),
                    style: .continuous)
    }
}

/// Fall's leaf buttons: the top-leading and bottom-trailing corners swept round (as round as the
/// shape is tall allows), the other two nearly square, like a leaf blade lying on its side.
struct LeafRectangle: Shape {
    var corner: CGFloat
    func path(in rect: CGRect) -> Path {
        let swept = min(rect.height * 0.5, rect.width / 2)
        let square = min(corner, rect.height / 2, rect.width / 2)
        return Path(roundedRect: rect, cornerRadii: RectangleCornerRadii(topLeading: swept, bottomLeading: square,
                                                                          bottomTrailing: swept, topTrailing: square),
                    style: .continuous)
    }
}

/// Vintage Harvest Tea's lace buttons: soft ends, and the top and bottom edges a row of small
/// scallops bulging out by `depth`, like the edge of a lace runner.
struct ScallopedRectangle: Shape {
    var depth: CGFloat
    var corner: CGFloat
    /// About how wide each scallop is.
    var scallop: CGFloat

    func path(in rect: CGRect) -> Path {
        let d = min(depth, rect.height / 6)
        let body = CGRect(x: rect.minX, y: rect.minY + d, width: rect.width, height: rect.height - 2 * d)
        let r = min(corner, body.height / 2, body.width / 2)
        let left = body.minX + r, right = body.maxX - r
        let count = max(Int(((right - left) / max(scallop, 1)).rounded()), 1)
        let step = (right - left) / CGFloat(count)
        var path = Path()
        path.move(to: CGPoint(x: left, y: body.minY))
        for index in 0..<count {
            let a = left + step * CGFloat(index), b = a + step
            path.addQuadCurve(to: CGPoint(x: b, y: body.minY), control: CGPoint(x: (a + b) / 2, y: body.minY - 2 * d))
        }
        path.addQuadCurve(to: CGPoint(x: body.maxX, y: body.minY + r), control: CGPoint(x: body.maxX, y: body.minY))
        path.addLine(to: CGPoint(x: body.maxX, y: body.maxY - r))
        path.addQuadCurve(to: CGPoint(x: right, y: body.maxY), control: CGPoint(x: body.maxX, y: body.maxY))
        for index in 0..<count {
            let a = right - step * CGFloat(index), b = a - step
            path.addQuadCurve(to: CGPoint(x: b, y: body.maxY), control: CGPoint(x: (a + b) / 2, y: body.maxY + 2 * d))
        }
        path.addQuadCurve(to: CGPoint(x: body.minX, y: body.maxY - r), control: CGPoint(x: body.minX, y: body.maxY))
        path.addLine(to: CGPoint(x: body.minX, y: body.minY + r))
        path.addQuadCurve(to: CGPoint(x: left, y: body.minY), control: CGPoint(x: body.minX, y: body.minY))
        path.closeSubpath()
        return path
    }
}

extension ButtonShapeLanguage {
    func shape(in look: BoothLook) -> AnyShape {
        let m = look.metrics
        return switch self {
        case .snapSpotBlock: AnyShape(RoundedRectangle(cornerRadius: m.scaled(16), style: .continuous))
        case .plain: AnyShape(RoundedRectangle(cornerRadius: m.scaled(10)))
        case .capsule: AnyShape(Capsule())
        case .neonBlock: AnyShape(RoundedRectangle(cornerRadius: m.scaled(36), style: .continuous))
        case .chamfer: AnyShape(ChamferedRectangle(cut: m.scaled(26)))
        case .popBlock: AnyShape(RoundedRectangle(cornerRadius: m.scaled(52), style: .continuous))
        case .arch: AnyShape(ArchedRectangle(foot: m.scaled(12)))
        case .leaf: AnyShape(LeafRectangle(corner: m.scaled(10)))
        case .scallop: AnyShape(ScallopedRectangle(depth: m.scaled(8), corner: m.scaled(40), scallop: m.scaled(30)))
        case .placeCard: AnyShape(NotchedPlate(radius: m.scaled(14)))
        }
    }
}

/// Primary (solid accent), secondary (solid card with an outline) and tertiary (text) buttons,
/// each at least `GuestMetrics.buttonHeight` tall (120 pt on the booth). The Look decides the
/// silhouette, outline and lip.
struct BoothButtonStyle: ButtonStyle {
    @Environment(\.boothLook) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let kind: BoothButtonKind
    var minWidth: CGFloat = 0

    func makeBody(configuration: Configuration) -> some View {
        let shape = look.buttonShape.shape(in: look)
        let pressed = configuration.isPressed
        configuration.label
            .font(labelFont)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .foregroundStyle(foreground)
            .padding(.horizontal, kind == .tertiary ? look.metrics.scaled(24) : look.metrics.buttonPadding)
            .frame(minWidth: look.metrics.scaled(minWidth), minHeight: look.metrics.buttonHeight)
            .background { background(shape: shape) }
            .contentShape(shape)
            .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : look.motion.press, value: pressed)
    }

    /// Some Looks set button labels in their body face (see `BoothLook.labelsInBodyFace`).
    private var labelFont: Font {
        let step: GuestTextStep = kind == .tertiary ? .body : .title
        return look.labelsInBodyFace ? look.body(step, weight: .semibold) : look.display(step)
    }

    private var foreground: Color {
        switch kind {
        case .primary: look.accentInk
        case .secondary: look.ink
        case .tertiary: look.accent
        }
    }

    @ViewBuilder
    private func background(shape: AnyShape) -> some View {
        switch kind {
        case .primary:
            ZStack {
                if look.buttonShape == .popBlock {
                    shape.fill(look.glow).offset(y: look.metrics.scaled(9))
                }
                shape.fill(look.accent)
                if look.buttonShape == .capsule || look.buttonShape == .chamfer || look.buttonShape == .arch
                    || look.buttonShape == .leaf || look.buttonShape == .scallop || look.buttonShape == .placeCard {
                    shape.stroke(look.accentInk.opacity(look.buttonShape == .placeCard ? 0.55 : 0.35),
                                 lineWidth: look.buttonShape == .placeCard ? 1.25 : 1.5)
                        .padding(look.metrics.scaled(look.buttonShape == .placeCard ? 8 : 7))
                }
                if look.buttonShape == .neonBlock {
                    shape.stroke(.white.opacity(0.85), lineWidth: 3).padding(1.5)
                }
            }
            // The arch glows like a lit jack-o'-lantern.
            .shadow(color: look.buttonShape == .arch ? look.accent.opacity(0.5) : .clear, radius: look.metrics.scaled(22))
            .shadow(color: look.buttonShape == .plain || look.buttonShape == .snapSpotBlock ? .clear
                        : look.buttonShape == .neonBlock ? look.accent.opacity(0.7)
                        : look.buttonShape == .placeCard ? look.ink.opacity(0.16)
                        : .black.opacity(0.35),
                    radius: look.buttonShape == .plain || look.buttonShape == .snapSpotBlock ? 0 : look.buttonShape == .neonBlock ? 26 : look.buttonShape == .placeCard ? 12 : 14,
                    y: look.buttonShape == .neonBlock ? 0 : look.buttonShape == .placeCard ? 5 : 8)
        case .secondary:
            ZStack {
                shape.fill(look.card)
                shape.stroke(look.buttonShape == .neonBlock ? look.glow
                                : look.buttonShape == .snapSpotBlock ? look.ink.opacity(0.24)
                                : look.accent.opacity(look.buttonShape == .placeCard ? 0.72 : 0.85),
                             lineWidth: look.buttonShape == .plain ? 1 : look.buttonShape == .snapSpotBlock ? 1.5 : look.buttonShape == .popBlock ? 5 : look.buttonShape == .placeCard ? 1.5 : 3)
                    .padding(look.buttonShape == .popBlock ? 2.5 : 1.5)
                if look.buttonShape == .placeCard {
                    shape.stroke(look.accent.opacity(0.34), lineWidth: 0.9)
                        .padding(look.metrics.scaled(8))
                }
            }
            .shadow(color: look.buttonShape == .plain || look.buttonShape == .snapSpotBlock ? .clear
                        : look.buttonShape == .neonBlock ? look.glow.opacity(0.5)
                        : look.buttonShape == .placeCard ? look.ink.opacity(0.10)
                        : .black.opacity(0.3),
                    radius: look.buttonShape == .plain || look.buttonShape == .snapSpotBlock ? 0 : look.buttonShape == .neonBlock ? 20 : look.buttonShape == .placeCard ? 8 : 10,
                    y: look.buttonShape == .neonBlock ? 0 : look.buttonShape == .placeCard ? 4 : 6)
        case .tertiary:
            Color.clear
        }
    }
}

extension ButtonStyle where Self == BoothButtonStyle {
    static var boothPrimary: BoothButtonStyle { BoothButtonStyle(kind: .primary) }
    static var boothSecondary: BoothButtonStyle { BoothButtonStyle(kind: .secondary) }
    static var boothTertiary: BoothButtonStyle { BoothButtonStyle(kind: .tertiary) }
    static func booth(_ kind: BoothButtonKind, minWidth: CGFloat = 0) -> BoothButtonStyle { BoothButtonStyle(kind: kind, minWidth: minWidth) }
}

/// A titled button with an optional symbol, in one of the three kinds.
struct BoothButton: View {
    @Environment(\.boothLook) private var look
    let title: String
    var symbol: String?
    var kind: BoothButtonKind = .primary
    var minWidth: CGFloat = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: look.metrics.scaled(16)) {
                if let symbol { Image(systemName: symbol).font(look.symbol(40)) }
                Text(title)
            }
        }
        .buttonStyle(.booth(kind, minWidth: minWidth))
    }
}

/// Idle "breathing" for the primary button, per the Look's motion personality.
struct BoothPulse: ViewModifier {
    @Environment(\.boothLook) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var up = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(up && !reduceMotion ? look.motion.pulseScale : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: look.motion.pulsePeriod / 2).repeatForever(autoreverses: true)) { up = true }
            }
    }
}

extension View {
    func boothPulse() -> some View { modifier(BoothPulse()) }
}

// MARK: Existing component names, rebuilt on the system

/// A scrim panel over live preview (replaces the old glass slab).
struct GuestThemePanel<Content: View>: View {
    @Environment(\.guestMetrics) private var metrics
    var padding: CGFloat = 28
    @ViewBuilder var content: () -> Content

    var body: some View {
        content().padding(metrics.scaled(padding)).boothScrim()
    }
}

/// Large, high-contrast guest choice used on the Session choice screens.
struct GuestThemeChoice: View {
    @Environment(\.boothLook) private var look
    let title: String
    let detail: String?
    let symbol: String
    let prominent: Bool
    let width: CGFloat
    let height: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: look.metrics.scaled(detail == nil ? 12 : 6)) {
                Image(systemName: symbol).font(look.symbol(52))
                Text(title).font(look.display(.title)).lineLimit(1).minimumScaleFactor(0.6)
                if let detail {
                    Text(detail).font(look.body(.caption, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7).opacity(0.85)
                }
            }
            .frame(width: width, height: max(height, look.metrics.buttonHeight))
        }
        .buttonStyle(.booth(prominent ? .primary : .secondary))
    }
}

/// Secondary, guest-sized way to finish a Review before its automatic timeout.
struct GuestDoneButton: View {
    @Environment(\.guestMetrics) private var metrics
    let action: () -> Void

    var body: some View {
        Button(action: action) { Text("Done").frame(minWidth: metrics.scaled(180)) }
            .buttonStyle(.boothSecondary)
            .accessibilityIdentifier("continueButton")
    }
}

/// Dark layers frame faces over live video while leaving the centre clear. Local scrims, not a
/// heavy global dim, carry text legibility. Uses `look.scrim` so light stationery Looks never wash
/// video out in a milky veil.
struct ThemeAtmosphere: View {
    @Environment(\.boothLook) private var look
    @Environment(\.guestMetrics) private var metrics
    var body: some View {
        ZStack {
            LinearGradient(colors: [look.scrim.opacity(0.55), .clear, look.scrim.opacity(0.55)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [.clear, look.glow.opacity(look.isLightGround ? 0.14 : 0.18)], center: .center,
                           startRadius: metrics.scaled(220), endRadius: metrics.scaled(760))
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
