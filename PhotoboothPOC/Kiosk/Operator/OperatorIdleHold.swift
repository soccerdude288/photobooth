import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// Keeps Operator Mode open while a system presentation or keyboard owns the touches.
private struct OperatorIdleHold: ViewModifier {
    @Environment(KioskRouter.self) private var router
    @State private var holding = false
    let isPresented: Bool

    func body(content: Content) -> some View {
        content
            .onAppear { updateHold() }
            .onChange(of: isPresented) { _, _ in updateHold() }
            .onDisappear {
                if holding { router.endIdleHold(); holding = false }
            }
    }

    private func updateHold() {
        guard holding != isPresented else { return }
        if isPresented { router.beginIdleHold() }
        else { router.endIdleHold() }
        holding = isPresented
    }
}

extension View {
    func operatorIdleHold(_ isPresented: Bool) -> some View {
        modifier(OperatorIdleHold(isPresented: isPresented))
    }
}

/// Calls `action` on every touch-down beneath it without taking part in gesture recognition, so
/// any Operator touch resets the idle timeout. A SwiftUI zero-distance drag can't do this: it
/// swallows List selection in a collapsed split view, and a scroll view's pan cancels it.
struct TouchActivity: UIGestureRecognizerRepresentable {
    let action: () -> Void

    func makeUIGestureRecognizer(context: Context) -> Recognizer { Recognizer(action: action) }

    func updateUIGestureRecognizer(_ recognizer: Recognizer, context: Context) { recognizer.action = action }

    final class Recognizer: UIGestureRecognizer {
        var action: () -> Void

        init(action: @escaping () -> Void) {
            self.action = action
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesEnded = false
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            action()
            state = .failed
        }
    }
}
