import SwiftUI

/// The builder's preview: the collage drawn at the size it's shown (`CollageBuilderModel.previewScale`),
/// tap to open it full size, touch and hold a filled photo and drag it onto another to swap them (or
/// onto an empty one to move it there). One overlay per slot gives the gestures their hit areas.
struct CollagePreviewView: View {
    @Environment(KioskRouter.self) private var router
    @Environment(\.displayScale) private var displayScale

    let model: CollageBuilderModel
    let openFullSize: () -> Void

    /// A photo being dragged: its Shot index and where the finger is, in `Self.space`.
    private struct Lift: Equatable {
        let source: Int
        let location: CGPoint
    }

    @GestureState private var lift: Lift?

    private static let space = "collagePreview"

    var body: some View {
        GeometryReader { proxy in
            let fit = Self.fitted(model.layout.canvasSize, in: proxy.size)
            ZStack {
                content(fit)
                    .frame(width: fit.width, height: fit.height)
                    .coordinateSpace(.named(Self.space))
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            // The preview is redrawn for this pane: its size in points × the screen's scale.
            .onChange(of: proxy.size, initial: true) { _, size in model.setPreviewPane(size, displayScale: displayScale) }
        }
    }

    @ViewBuilder
    private func content(_ fit: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            if let preview = model.preview {
                Image(uiImage: preview)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: fit.width, height: fit.height)
                    .shadow(radius: 6)
                    .accessibilityLabel("Collage preview")
                    .accessibilityHint("Opens it full size")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("openFullSize")
                    .onTapGesture { open() }
                ForEach(Array(model.layout.slots.enumerated()), id: \.offset) { ordinal, slot in
                    slotOverlay(ordinal: ordinal, shot: slot.shot, rect: Self.frame(of: slot, in: fit), fit: fit)
                }
                if let lift {
                    liftedPhoto(lift, fit: fit)
                }
            } else {
                ProgressView().frame(width: fit.width, height: fit.height)
            }
        }
    }

    /// A slot's hit area. Touch and hold, then drag: the long press keeps a plain drag free to scroll
    /// the page on a phone.
    private func slotOverlay(ordinal: Int, shot: Int, rect: CGRect, fit: CGSize) -> some View {
        let filled = model.picks[shot] != nil
        let target = lift.flatMap { model.shotIndex(atUnit: Self.unit($0.location, in: fit)) }
        return Color.clear
            .contentShape(Rectangle())
            .frame(width: rect.width, height: rect.height)
            .overlay {
                if let lift, lift.source == shot {
                    Rectangle().fill(.black.opacity(0.45))
                } else if lift != nil, target == shot {
                    Rectangle().strokeBorder(SnapSpotBrand.electricViolet, lineWidth: 4)
                }
            }
            .offset(x: rect.minX, y: rect.minY)
            .onTapGesture { open() }
            .gesture(swapGesture(from: shot, fit: fit), isEnabled: filled)
            .accessibilityElement()
            .accessibilityLabel("Photo \(shot + 1) in the preview")
            .accessibilityValue(filled ? "Chosen" : "Empty")
            .accessibilityHint(filled ? "Touch and hold, then drag onto another photo to swap them" : "")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("collagePreviewSlot.\(ordinal)")
    }

    private func swapGesture(from shot: Int, fit: CGSize) -> some Gesture {
        LongPressGesture(minimumDuration: 0.4)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)))
            .updating($lift) { value, state, _ in
                if case .second(true, let drag?) = value { state = Lift(source: shot, location: drag.location) }
            }
            .onEnded { value in
                router.noteActivity()
                guard case .second(true, let drag?) = value,
                      let target = model.shotIndex(atUnit: Self.unit(drag.location, in: fit)) else { return }
                model.swap(shot, target)
            }
    }

    /// The photo under the finger while it's dragged.
    private func liftedPhoto(_ lift: Lift, fit: CGSize) -> some View {
        Group {
            if let shot = model.picks[lift.source] {
                OriginalShotThumbnail(shot: shot)
                    .frame(width: 96, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white, lineWidth: 2))
                    .shadow(radius: 6)
                    .position(lift.location)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func open() {
        router.noteActivity()
        openFullSize()
    }

    // MARK: - Geometry

    /// `canvas` scaled to fit inside `container`, as `scaledToFit` does.
    static func fitted(_ canvas: CGSize, in container: CGSize) -> CGSize {
        guard canvas.width > 0, canvas.height > 0, container.width > 0, container.height > 0 else { return .zero }
        let scale = min(container.width / canvas.width, container.height / canvas.height)
        return CGSize(width: canvas.width * scale, height: canvas.height * scale)
    }

    static func frame(of slot: LayoutSlot, in size: CGSize) -> CGRect {
        CGRect(x: slot.rect.x * size.width, y: slot.rect.y * size.height,
               width: slot.rect.width * size.width, height: slot.rect.height * size.height)
    }

    /// `point` as a 0...1 position in `size`.
    static func unit(_ point: CGPoint, in size: CGSize) -> CGPoint {
        guard size.width > 0, size.height > 0 else { return CGPoint(x: -1, y: -1) }
        return CGPoint(x: point.x / size.width, y: point.y / size.height)
    }
}
