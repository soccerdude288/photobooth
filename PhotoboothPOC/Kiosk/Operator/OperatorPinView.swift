import SwiftUI

/// Passcode pad over the guest layer, which KioskRootView has already blurred.
struct OperatorPinView: View {
    @Environment(KioskRouter.self) private var router
    @State private var digits = ""
    @State private var shake: CGFloat = 0
    /// Bumped on each key press and on a wrong PIN, for the iPhone's haptics.
    @State private var keyTaps = 0
    @State private var wrongPINs = 0

    private let letters = ["", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ"]

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 560
            let keySize: CGFloat = compact ? min(64, (geometry.size.height - 42) / 4.8) : 80
            ZStack {
                SnapSpotBrand.studioObsidian.opacity(0.86)
                if compact {
                    HStack(alignment: .center, spacing: 24) {
                        VStack(alignment: .leading, spacing: 18) {
                            pinHeader(compact: true)
                            Text("Goes back to the booth after 20 seconds")
                                .font(.footnote).foregroundStyle(.secondary)
                            Button("Cancel") { router.cancelPIN() }
                                .buttonStyle(.glass)
                                .accessibilityIdentifier("pinCancel")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        keypad(size: keySize, columnSpacing: 10, rowSpacing: 10)
                    }
                    .padding(.horizontal, 72)
                    .padding(.vertical, 12)
                } else {
                    VStack(spacing: 28) {
                        pinHeader(compact: false)
                        keypad(size: keySize, columnSpacing: 28, rowSpacing: 18).padding(.top, 16)
                    }
                    VStack {
                        Spacer()
                        HStack {
                            Text("Goes back to the booth after 20 seconds").foregroundStyle(.secondary)
                            Spacer()
                            Button("Cancel") { router.cancelPIN() }
                                .buttonStyle(.glass)
                                .controlSize(.large)
                                .accessibilityIdentifier("pinCancel")
                        }
                        .padding(.horizontal, 40)
                        .padding(.bottom, 32)
                    }
                }
            }
            .foregroundStyle(SnapSpotBrand.softBackdrop)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in router.noteActivity() })
        .sensoryFeedback(.impact(weight: .light), trigger: keyTaps)
        .sensoryFeedback(.error, trigger: wrongPINs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.OperatorPin")
    }

    private func pinHeader(compact: Bool) -> some View {
        VStack(alignment: compact ? .leading : .center, spacing: compact ? 14 : 20) {
            SnapSpotLogo(variant: .markDark, height: compact ? 36 : 48, enforcesClearSpace: false)
            VStack(alignment: compact ? .leading : .center, spacing: 4) {
                Text("Operator Access")
                    .snapSpotEyebrow(size: 11, color: SnapSpotBrand.flashCoral)
                Text("Enter Operator PIN")
                    .font(SnapSpotBrand.display(24, weight: .bold))
                    .tracking(SnapSpotBrand.displayTracking(for: 24))
            }
            HStack(spacing: 24) {
                ForEach(0..<4, id: \.self) { index in
                    Circle()
                        .strokeBorder(index < digits.count ? SnapSpotBrand.flashCoral : SnapSpotBrand.softBackdrop.opacity(0.6), lineWidth: 1.5)
                        .background(Circle().fill(index < digits.count ? SnapSpotBrand.flashCoral : .clear))
                        .frame(width: 14, height: 14)
                }
            }
            .modifier(PINShake(count: shake))
            .accessibilityLabel("\(digits.count) of 4 digits entered")
            if router.failedPINAttempts > 0 {
                Text("Wrong PIN. Try again.").font(SnapSpotBrand.body(13, weight: .medium)).foregroundStyle(.red)
            }
        }
    }

    private func keypad(size: CGFloat, columnSpacing: CGFloat, rowSpacing: CGFloat) -> some View {
        Grid(horizontalSpacing: columnSpacing, verticalSpacing: rowSpacing) {
            ForEach(0..<3, id: \.self) { row in
                GridRow { ForEach(0..<3, id: \.self) { column in key(row * 3 + column + 1, size: size) } }
            }
            GridRow {
                Color.clear.frame(width: size, height: size)
                key(0, size: size)
                Button { digits = String(digits.dropLast()); keyTaps += 1; router.noteActivity() } label: {
                    Image(systemName: "delete.left").font(.system(size: 27)).frame(width: size, height: size)
                }
                .buttonStyle(PINKeyStyle(ring: false))
                .accessibilityLabel("Delete")
            }
        }
    }

    private func key(_ number: Int, size: CGFloat) -> some View {
        Button {
            router.noteActivity()
            guard digits.count < 4 else { return }
            keyTaps += 1
            digits += String(number)
            if digits.count == 4, !router.submitPIN(digits) {
                wrongPINs += 1
                withAnimation(.linear(duration: 0.45)) { shake += 1 }
                digits = ""
            }
        } label: {
            VStack(spacing: 0) {
                Text("\(number)").font(SnapSpotBrand.body(size * 0.42, weight: .medium))
                Text(number == 0 ? " " : letters[number - 1])
                    .font(SnapSpotBrand.mono(9, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(SnapSpotBrand.inkSecondary)
                    .frame(height: 14)
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(PINKeyStyle(ring: true))
        .accessibilityIdentifier("pin\(number)")
    }
}

/// Lights a key up the moment it's touched and fades it back after release, like the
/// system passcode pad, so even a quick tap visibly registers.
private struct PINKeyStyle: ButtonStyle {
    /// Digit keys always show their circle; Delete only shows one while pressed.
    let ring: Bool

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .background(Circle().fill(pressed ? SnapSpotBrand.electricViolet.opacity(0.45) : ring ? SnapSpotBrand.obsidianElevated : .clear))
            .overlay(Circle().strokeBorder(pressed ? SnapSpotBrand.electricViolet : ring ? SnapSpotBrand.obsidianBorder : .clear, lineWidth: 1.5))
            .scaleEffect(pressed ? 0.94 : 1)
            .contentShape(Circle())
            // Instant on touch, a slower fade on release.
            .animation(pressed ? nil : .easeOut(duration: 0.35), value: pressed)
    }
}

private struct PINShake: GeometryEffect {
    var count: CGFloat
    var animatableData: CGFloat {
        get { count }
        set { count = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(CGFloat(count) * .pi * 4), y: 0))
    }
}
