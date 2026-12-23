import SwiftUI

/// The big "Share" capsule on Review (and the GIF review). Tapping it sets `isPresented`; the
/// screen shows `ShareOptionsView` over itself with `.shareOverlay`.
struct ShareButton: View {
    @Environment(\.guestMetrics) private var m
    @Binding var isPresented: Bool

    var body: some View {
        Button { isPresented = true } label: {
            Label("Share", systemImage: "square.and.arrow.up")
                .frame(minWidth: m.scaled(240))
        }
        .buttonStyle(.boothPrimary)
        .accessibilityIdentifier("shareButton")
    }
}

extension View {
    /// Shows the share options over this screen while `isPresented`. Pauses the Session's
    /// auto-advance while it is up (`SessionFlow.beginGuestHold()`), and closes itself if the
    /// hold times out. Nothing shows when there is nothing to share.
    func shareOverlay(isPresented: Binding<Bool>, item: @escaping () -> ShareItem?) -> some View {
        modifier(ShareOverlay(isPresented: isPresented, item: item))
    }
}

private struct ShareOverlay: ViewModifier {
    @Environment(SessionFlow.self) private var flow
    @Environment(KioskRouter.self) private var router
    @Environment(\.guestMetrics) private var m
    @Binding var isPresented: Bool
    let item: () -> ShareItem?

    /// Upright, the choices are a sheet. It goes while the PIN pad is up, which it would cover.
    private var sheetPresented: Binding<Bool> {
        Binding(get: { m.isPortrait && isPresented && router.mode == .guest }, set: { if !$0 { isPresented = false } })
    }

    func body(content: Content) -> some View {
        content
            // The email keyboard mustn't squeeze the screen underneath (on a phone it would push
            // the screen, and the share card over it, off the top).
            .ignoresSafeArea(.keyboard)
            .overlay {
                if isPresented, !m.isPortrait, let item = item() {
                    ShareOptionsView(item: item, initialStage: ShareStage.preview ?? .options) { isPresented = false }
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: isPresented)
            .sheet(isPresented: sheetPresented) {
                if let item = item() {
                    ShareOptionsView(item: item, initialStage: ShareStage.preview ?? .options) { isPresented = false }
                }
            }
            .onChange(of: isPresented) { _, presented in
                if presented { flow.beginGuestHold() } else { flow.endGuestHold() }
            }
            // The hold timed out (a walked-away guest): close the share UI.
            .onChange(of: flow.isGuestHolding) { _, holding in
                if !holding, isPresented, !flow.isPinned { isPresented = false }
            }
            .onAppear {
                if isPresented { flow.beginGuestHold() }
            }
    }
}
