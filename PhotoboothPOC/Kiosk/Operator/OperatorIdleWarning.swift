import SwiftUI

/// The last 10 s of Operator Mode's idle timeout: a banner above the screen counting down, with a
/// large Stay button. Any touch also dismisses it (`TouchActivity` on the screen below).
private struct OperatorIdleWarning: ViewModifier {
    @Environment(KioskRouter.self) private var router

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            if let left = router.idleWarningSecondsLeft {
                HStack(spacing: 16) {
                    Label("Closing Operator Mode in \(left) s", systemImage: "timer")
                        .font(SnapSpotBrand.monoRelative(15, relativeTo: .headline, weight: .bold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("idleWarningText")
                    Button("Stay") { router.noteActivity() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .tint(SnapSpotBrand.flashCoral)
                        .foregroundStyle(SnapSpotBrand.inkOnCoral)
                        .accessibilityIdentifier("idleStay")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .foregroundStyle(SnapSpotBrand.softBackdrop)
                .background(SnapSpotBrand.obsidianElevated)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(SnapSpotBrand.flashCoral).frame(height: 2)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("idleWarning")
            }
            content
        }
    }
}

extension View {
    func operatorIdleWarning() -> some View { modifier(OperatorIdleWarning()) }
}
