import SwiftUI

/// The builder's scaled 4×6 canvas: the live preview with a selection layer on top. One drag gesture
/// handles everything: touching an element selects it and moves it, touching a handle of the selected
/// element resizes or rotates it, touching bare canvas deselects. Edges snap to the grid, the safe
/// area, the canvas centre and other elements, with guide lines drawn while they hold.
struct LayoutCanvasView: View {
    let editor: LayoutEditor
    let preview: UIImage?
    var onActivity: () -> Void = {}

    private enum Mode {
        case move
        case resize(ResizeCorner)
        case rotate
        case none
    }

    private struct DragState {
        var mode: Mode
        var element: LayoutElement?
        var originalRect: CGRect
        var originalRotation: Double
        var moved = false
    }

    @State private var drag: DragState?
    @State private var guides = SnapGuides()

    /// Finger-sized hit area around a handle, in points.
    private let handleHit: CGFloat = 32
    private let handleDot: CGFloat = 24
    private let rotateDistance: CGFloat = 44

    var body: some View {
        GeometryReader { proxy in
            let canvas = editor.layout.canvasSize
            let scale = min(proxy.size.width / canvas.width, proxy.size.height / canvas.height)
            let size = CGSize(width: canvas.width * scale, height: canvas.height * scale)
            ZStack(alignment: .topLeading) {
                Color(white: 0.15)
                if let preview {
                    Image(uiImage: preview).resizable().interpolation(.medium).frame(width: size.width, height: size.height)
                }
                overlay(scale: scale, canvas: canvas)
            }
            .frame(width: size.width, height: size.height)
            .clipShape(Rectangle())
            .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { changed(value: $0, scale: scale) }
                    .onEnded { _ in drag = nil; guides = SnapGuides() }
            )
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Layout canvas")
            .accessibilityValue(Self.selectionSummary(editor))
            .accessibilityIdentifier("builderCanvas")
        }
    }

    // MARK: Drawing

    private func overlay(scale: CGFloat, canvas: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            let safe = editor.snap.safeArea
            Rectangle()
                .strokeBorder(.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [6, 6]))
                .frame(width: safe.width * scale, height: safe.height * scale)
                .offset(x: safe.minX * scale, y: safe.minY * scale)
                .allowsHitTesting(false)

            ForEach(editor.elements, id: \.self) { element in
                if let rect = editor.rect(of: element) {
                    let selected = element == editor.selection
                    Rectangle()
                        .strokeBorder(selected ? SnapSpotBrand.electricViolet : .white.opacity(0.45), lineWidth: selected ? 3 : 1)
                        .frame(width: rect.width * scale, height: rect.height * scale)
                        .rotationEffect(.degrees(editor.rotation(of: element)))
                        .position(x: rect.midX * scale, y: rect.midY * scale)
                        .allowsHitTesting(false)
                }
            }

            ForEach(Array(guides.xs.enumerated()), id: \.offset) { _, x in
                Rectangle().fill(SnapSpotBrand.flashCoral).frame(width: 1.5, height: canvas.height * scale)
                    .offset(x: x * scale - 0.75).allowsHitTesting(false)
            }
            ForEach(Array(guides.ys.enumerated()), id: \.offset) { _, y in
                Rectangle().fill(SnapSpotBrand.flashCoral).frame(width: canvas.width * scale, height: 1.5)
                    .offset(y: y * scale - 0.75).allowsHitTesting(false)
            }

            if let selection = editor.selection, let rect = editor.rect(of: selection) {
                handles(for: selection, rect: rect, scale: scale)
            }
        }
    }

    private func handles(for element: LayoutElement, rect: CGRect, scale: CGFloat) -> some View {
        let rotation = editor.rotation(of: element)
        return ZStack {
            ForEach(ResizeCorner.allCases, id: \.self) { corner in
                let point = Self.handlePoint(corner, rect: rect, rotation: rotation)
                Circle().fill(.white).overlay(Circle().strokeBorder(SnapSpotBrand.electricViolet, lineWidth: 3))
                    .frame(width: handleDot, height: handleDot)
                    .position(x: point.x * scale, y: point.y * scale)
            }
            if element.isRotatable {
                let top = Self.rotationHandle(rect: rect, rotation: rotation, distance: rotateDistance / scale)
                let edge = Self.rotatePoint(CGPoint(x: rect.midX, y: rect.minY), about: CGPoint(x: rect.midX, y: rect.midY), degrees: rotation)
                Path { path in
                    path.move(to: CGPoint(x: edge.x * scale, y: edge.y * scale))
                    path.addLine(to: CGPoint(x: top.x * scale, y: top.y * scale))
                }
                .stroke(SnapSpotBrand.electricViolet, lineWidth: 2)
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(.black)
                    .frame(width: handleDot, height: handleDot)
                    .background(Circle().fill(SnapSpotBrand.electricViolet))
                    .position(x: top.x * scale, y: top.y * scale)
            }
        }
        .allowsHitTesting(false)
    }

    /// The selected element's kind, size and position in canvas pixels, for VoiceOver and UI tests.
    static func selectionSummary(_ editor: LayoutEditor) -> String {
        guard let selection = editor.selection, let rect = editor.rect(of: selection) else { return "Nothing selected" }
        let kind = switch selection {
        case .slot: "Photo"
        case .text: "Caption"
        case .sticker: "Sticker"
        }
        func px(_ value: CGFloat) -> Int { Int(value.rounded()) }
        return "\(kind) selected, \(px(rect.width)) by \(px(rect.height)) at \(px(rect.minX)), \(px(rect.minY))"
    }

    // MARK: Handle geometry (canvas pixels)

    static func rotatePoint(_ point: CGPoint, about centre: CGPoint, degrees: Double) -> CGPoint {
        let radians = degrees * .pi / 180
        let dx = point.x - centre.x, dy = point.y - centre.y
        return CGPoint(x: centre.x + dx * cos(radians) - dy * sin(radians), y: centre.y + dx * sin(radians) + dy * cos(radians))
    }

    static func handlePoint(_ corner: ResizeCorner, rect: CGRect, rotation: Double) -> CGPoint {
        let raw = CGPoint(x: corner.movesLeft ? rect.minX : rect.maxX, y: corner.movesTop ? rect.minY : rect.maxY)
        return rotatePoint(raw, about: CGPoint(x: rect.midX, y: rect.midY), degrees: rotation)
    }

    static func rotationHandle(rect: CGRect, rotation: Double, distance: CGFloat) -> CGPoint {
        rotatePoint(CGPoint(x: rect.midX, y: rect.minY - distance), about: CGPoint(x: rect.midX, y: rect.midY), degrees: rotation)
    }

    // MARK: Gesture

    private func changed(value: DragGesture.Value, scale: CGFloat) {
        guard scale > 0 else { return }
        if drag == nil { begin(at: CGPoint(x: value.startLocation.x / scale, y: value.startLocation.y / scale), scale: scale) }
        guard var state = drag, let element = state.element else { return }
        let translation = CGSize(width: value.translation.width / scale, height: value.translation.height / scale)
        if !state.moved {
            guard hypot(value.translation.width, value.translation.height) > 4 else { return }
            state.moved = true
            editor.checkpoint()
            onActivity()
        }
        let others = editor.otherRects(excluding: element)
        let location = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
        let centre = CGPoint(x: state.originalRect.midX, y: state.originalRect.midY)

        switch state.mode {
        case .move:
            let result = editor.snap.snapMove(state.originalRect, by: translation, others: others)
            editor.setRect(result.rect, of: element)
            guides = result.guides
        case .resize(let corner):
            let lockAspect = element.isSticker
            if state.originalRotation != 0, element.isSticker {
                let start = CGPoint(x: value.startLocation.x / scale, y: value.startLocation.y / scale)
                let ratio = hypot(location.x - centre.x, location.y - centre.y) / max(hypot(start.x - centre.x, start.y - centre.y), 1)
                editor.setRect(editor.snap.scaled(state.originalRect, by: ratio), of: element)
                guides = SnapGuides()
            } else {
                let result = editor.snap.snapResize(state.originalRect, corner: corner, by: translation,
                                                    lockAspect: lockAspect, others: others)
                editor.setRect(result.rect, of: element)
                guides = result.guides
            }
        case .rotate:
            var degrees = atan2(location.y - centre.y, location.x - centre.x) * 180 / .pi + 90
            if degrees > 180 { degrees -= 360 }
            if element.isSticker {
                let nearest = (degrees / 15).rounded() * 15
                if abs(degrees - nearest) < 3 { degrees = nearest }
            } else if abs(degrees) < 1 {
                degrees = 0
            }
            editor.setRotation(degrees, of: element)
            guides = SnapGuides()
        case .none:
            break
        }
        drag = state
    }

    /// Decides what a touch at `point` (canvas pixels) means: a handle, an element, or empty canvas.
    private func begin(at point: CGPoint, scale: CGFloat) {
        let hit = handleHit / scale
        if let selection = editor.selection, let rect = editor.rect(of: selection) {
            let rotation = editor.rotation(of: selection)
            if selection.isRotatable {
                let top = Self.rotationHandle(rect: rect, rotation: rotation, distance: rotateDistance / scale)
                if hypot(point.x - top.x, point.y - top.y) <= hit {
                    drag = DragState(mode: .rotate, element: selection, originalRect: rect, originalRotation: rotation)
                    return
                }
            }
            for corner in ResizeCorner.allCases {
                let handle = Self.handlePoint(corner, rect: rect, rotation: rotation)
                if hypot(point.x - handle.x, point.y - handle.y) <= hit {
                    drag = DragState(mode: .resize(corner), element: selection, originalRect: rect, originalRotation: rotation)
                    return
                }
            }
        }
        // The selected element wins a tie; otherwise the topmost element under the finger.
        let candidates = (editor.selection.map { [$0] } ?? []) + editor.elements.reversed()
        for element in candidates {
            guard let rect = editor.rect(of: element) else { continue }
            let local = Self.rotatePoint(point, about: CGPoint(x: rect.midX, y: rect.midY), degrees: -editor.rotation(of: element))
            // Small elements still get a finger-sized target.
            let target = rect.insetBy(dx: min(0, -(handleHit / scale - rect.width) / 2), dy: min(0, -(handleHit / scale - rect.height) / 2))
            if target.contains(local) {
                editor.selection = element
                drag = DragState(mode: .move, element: element, originalRect: rect, originalRotation: editor.rotation(of: element))
                return
            }
        }
        editor.selection = nil
        drag = DragState(mode: .none, element: nil, originalRect: .zero, originalRotation: 0)
    }
}

extension LayoutElement {
    var isSticker: Bool {
        if case .sticker = self { return true }
        return false
    }

    /// Slots tilt and stickers rotate; captions don't.
    var isRotatable: Bool {
        if case .text = self { return false }
        return true
    }
}
