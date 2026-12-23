import SwiftUI

/// Shown once on the Attract Screen after first-time setup, beside the Status Light: how to get
/// back into Operator Mode. Goes away on Got it or the first hold that opens the PIN pad.
struct OperatorHoldHint: View {
    let onDismiss: () -> Void

    static let width: CGFloat = 320
    static let height: CGFloat = 132

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "hand.tap.fill")
                .font(.system(size: 22))
                .foregroundStyle(SnapSpotBrand.flashCoral)
            VStack(alignment: .leading, spacing: 6) {
                Text("Operator Mode")
                    .font(SnapSpotBrand.display(16, weight: .semibold))
                Text("Press and hold this light for 2 seconds, then enter your PIN.")
                    .font(SnapSpotBrand.body(14, weight: .regular))
                    .foregroundStyle(SnapSpotBrand.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Got it", action: onDismiss)
                    .font(.system(size: 15, weight: .semibold))
                    .buttonStyle(.glass)
                    .padding(.top, 4)
                    .accessibilityIdentifier("operatorHoldHintDismiss")
            }
            Image(systemName: "arrow.right")
                .font(.system(size: 20, weight: .bold))
                .padding(.top, 2)
        }
        .foregroundStyle(SnapSpotBrand.softBackdrop)
        .padding(16)
        .frame(width: Self.width, height: Self.height, alignment: .topLeading)
        .background(SnapSpotBrand.studioObsidian.opacity(0.92), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(SnapSpotBrand.electricViolet.opacity(0.65), lineWidth: 1.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("operatorHoldHint")
    }

    /// Left of the hold zone, top-aligned with the dot, inside the safe area: where the hand
    /// reaching for the light won't cover it.
    static func center(light: CGPoint, metrics: GuestMetrics) -> CGPoint {
        let gap: CGFloat = 8
        let x = light.x - OperatorEntryHold.zoneSize / 2 - gap - width / 2
        let minX: CGFloat = metrics.safeArea.leading + width / 2 + 12
        let top: CGFloat = max(max(metrics.safeArea.top, 0) + 12, light.y - 24)
        return CGPoint(x: max(minX, x), y: top + height / 2)
    }
}
