import SwiftUI

/// "Start over": drops the Session with nothing saved or printed and goes back to the Attract
/// Screen (`SessionFlow.cancelByGuest()`). A small chip in the Look's button shape, with a
/// guest-sized touch target around it.
struct StartOverButton: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothLook) private var look
    @Environment(\.guestMetrics) private var m

    var body: some View {
        let shape = look.buttonShape.shape(in: look)
        Button { flow.cancelByGuest() } label: {
            Label("Start over", systemImage: "arrow.counterclockwise")
                .font(look.body(.caption, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(look.ink)
                .padding(.horizontal, m.pick(28, compact: 16))
                .frame(height: m.pick(68, compact: 40))
                .background(look.ground.opacity(0.85), in: shape)
                .overlay { shape.stroke(look.accent.opacity(0.6), lineWidth: 1.5) }
                // The chip is small; the target around it is guest-sized.
                .frame(minWidth: m.buttonHeight, minHeight: m.buttonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("startOverButton")
    }
}

extension CameraPlacement {
    /// Where Start over sits on the capture screens: mid-height on the side away from the camera
    /// (the right, unless the camera is there), clear of the cue and the photo capsules at the top
    /// and bottom, and of the Status Light's corner.
    var startOverAlignment: Alignment { self == .right ? .leading : .trailing }
}

extension View {
    /// Start over on a capture screen (Countdown, Shot moment, GIF countdown, Get ready) while the
    /// flow lets the guest cancel. Pinned screen previews show it too, for screenshots.
    func startOverControl(_ placement: CameraPlacement) -> some View {
        modifier(StartOverPlacement(placement: placement))
    }
}

private struct StartOverPlacement: ViewModifier {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.guestMetrics) private var m
    let placement: CameraPlacement

    func body(content: Content) -> some View {
        content.overlay(alignment: placement.startOverAlignment) {
            if flow.canCancelByGuest || flow.isPinned {
                StartOverButton()
                    .padding(.leading, m.insets.leading)
                    .padding(.trailing, m.insets.trailing)
            }
        }
    }
}
