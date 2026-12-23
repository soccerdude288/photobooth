import CoreGraphics
import Foundation
import Observation

enum LayoutElement: Hashable, Sendable {
    case slot(UUID)
    case text(UUID)
    case sticker(UUID)
}

/// The builder's working copy of a Layout: selection, element edits and a short undo history.
/// All geometry goes through `SnapEngine`, so every element stays inside the safe area.
@Observable
@MainActor
final class LayoutEditor {
    private(set) var layout: Layout
    var selection: LayoutElement?
    private(set) var undoStack: [Layout] = []
    /// The Layout as opened, to tell whether anything changed.
    @ObservationIgnored private let original: Layout
    @ObservationIgnored private var lastCoalescedKey: String?
    @ObservationIgnored private var lastCoalescedAt = Date.distantPast
    @ObservationIgnored private let now: @Sendable () -> Date

    static let undoDepth = 30

    init(layout: Layout, now: @escaping @Sendable () -> Date = { Date() }) {
        self.layout = layout
        original = layout
        self.now = now
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var hasChanges: Bool { layout != original }
    var snap: SnapEngine { SnapEngine(canvas: layout.canvasSize) }
    var canAddSlot: Bool { layout.shotCount < Layout.maxShots }
    var canRemoveSlot: Bool { layout.slots.count > 1 }

    // MARK: Undo

    /// Records the current state so the next edit can be undone.
    func checkpoint() {
        undoStack.append(layout)
        if undoStack.count > Self.undoDepth { undoStack.removeFirst() }
        lastCoalescedKey = nil
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        layout = previous
        lastCoalescedKey = nil
        if let selection, !contains(selection) { self.selection = nil }
    }

    /// Applies `change`, recording one undo step. Edits sharing a `key` within a second (a slider being
    /// dragged, text being typed) count as one step.
    func mutate(_ key: String? = nil, _ change: (inout Layout) -> Void) {
        let time = now()
        if let key, key == lastCoalescedKey, time.timeIntervalSince(lastCoalescedAt) < 1 {
            lastCoalescedAt = time
        } else {
            checkpoint()
            lastCoalescedKey = key
            lastCoalescedAt = time
        }
        change(&layout)
    }

    /// Edits during a drag, after `checkpoint()` was called once at its start.
    func update(_ change: (inout Layout) -> Void) { change(&layout) }

    // MARK: Elements

    func contains(_ element: LayoutElement) -> Bool {
        switch element {
        case .slot(let id): return layout.slots.contains { $0.id == id }
        case .text(let id): return layout.texts.contains { $0.id == id }
        case .sticker(let id): return layout.stickers.contains { $0.id == id }
        }
    }

    /// Every element in drawing order (stickers last, so topmost).
    var elements: [LayoutElement] {
        layout.slots.map { .slot($0.id) } + layout.texts.map { .text($0.id) } + layout.stickers.map { .sticker($0.id) }
    }

    func rect(of element: LayoutElement) -> CGRect? {
        let size = layout.canvasSize
        func pixels(_ r: LayoutRect) -> CGRect {
            snap.clamped(CGRect(x: r.x * size.width, y: r.y * size.height, width: r.width * size.width, height: r.height * size.height))
        }
        switch element {
        case .slot(let id): return layout.slots.first { $0.id == id }.map { pixels($0.rect) }
        case .text(let id): return layout.texts.first { $0.id == id }.map { pixels($0.rect) }
        case .sticker(let id): return layout.stickers.first { $0.id == id }.map { pixels($0.rect) }
        }
    }

    /// Rotation in degrees (slot tilt or sticker rotation); 0 for text.
    func rotation(of element: LayoutElement) -> Double {
        switch element {
        case .slot(let id): return layout.slots.first { $0.id == id }.map { layout.style(for: $0).tilt } ?? 0
        case .sticker(let id): return layout.stickers.first { $0.id == id }?.rotation ?? 0
        case .text: return 0
        }
    }

    /// Rects of every element except `element`, for snapping to.
    func otherRects(excluding element: LayoutElement) -> [CGRect] {
        elements.filter { $0 != element }.compactMap { rect(of: $0) }
    }

    func setRect(_ rect: CGRect, of element: LayoutElement) {
        let normalized = LayoutGeometry.normalized(snap.clamped(rect), canvas: layout.canvasSize)
        switch element {
        case .slot(let id): if let i = layout.slots.firstIndex(where: { $0.id == id }) { layout.slots[i].rect = normalized }
        case .text(let id): if let i = layout.texts.firstIndex(where: { $0.id == id }) { layout.texts[i].rect = normalized }
        case .sticker(let id): if let i = layout.stickers.firstIndex(where: { $0.id == id }) { layout.stickers[i].rect = normalized }
        }
    }

    func setRotation(_ degrees: Double, of element: LayoutElement) {
        switch element {
        case .slot(let id):
            guard let i = layout.slots.firstIndex(where: { $0.id == id }) else { return }
            var style = layout.style(for: layout.slots[i])
            style.tilt = min(max(degrees, -SlotStyle.maxTilt), SlotStyle.maxTilt)
            layout.slots[i].style = style
        case .sticker(let id):
            if let i = layout.stickers.firstIndex(where: { $0.id == id }) { layout.stickers[i].rotation = degrees }
        case .text:
            break
        }
    }

    // MARK: Adding and removing

    /// Adds a photo slot showing the next Shot. Returns false at the 4-Shot limit.
    @discardableResult
    func addSlot() -> Bool {
        guard canAddSlot else { return false }
        checkpoint()
        let size = layout.canvasSize
        let width: CGFloat = layout.isPortrait ? 540 : 600
        let offset = CGFloat(layout.slots.count) * 40
        let rect = snap.clamped(CGRect(x: (size.width - width) / 2 + offset, y: (size.height - width * 2 / 3) / 2 + offset,
                                       width: width, height: width * 2 / 3))
        let slot = LayoutSlot(rect: LayoutGeometry.normalized(rect, canvas: size), shot: layout.shotCount)
        layout.slots.append(slot)
        selection = .slot(slot.id)
        return true
    }

    func addText() {
        checkpoint()
        let size = layout.canvasSize
        let rect = snap.clamped(CGRect(x: (size.width - 900) / 2, y: size.height - 40 - 200, width: 900, height: 160))
        let text = LayoutText(rect: LayoutGeometry.normalized(rect, canvas: size), size: 90)
        layout.texts.append(text)
        selection = .text(text.id)
    }

    /// Adds a sticker for a stored image of `imageSize` pixels, about a quarter of the canvas wide.
    func addSticker(imageFileName: String, imageSize: CGSize) {
        checkpoint()
        let size = layout.canvasSize
        let aspect = imageSize.width > 0 && imageSize.height > 0 ? imageSize.width / imageSize.height : 1
        var width = min(size.width, size.height) * 0.4
        var height = width / aspect
        if height > size.height * 0.4 { height = size.height * 0.4; width = height * aspect }
        let rect = snap.clamped(CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height))
        let sticker = LayoutSticker(imageFileName: imageFileName, rect: LayoutGeometry.normalized(rect, canvas: size))
        layout.stickers.append(sticker)
        selection = .sticker(sticker.id)
    }

    var canRemoveSelection: Bool {
        guard let selection else { return false }
        if case .slot = selection { return canRemoveSlot }
        return true
    }

    func removeSelection() {
        guard let selection, canRemoveSelection else { return }
        checkpoint()
        switch selection {
        case .slot(let id):
            layout.slots.removeAll { $0.id == id }
            Self.compactShotIndices(&layout)
        case .text(let id): layout.texts.removeAll { $0.id == id }
        case .sticker(let id): layout.stickers.removeAll { $0.id == id }
        }
        self.selection = nil
    }

    /// After removing a slot, renumbers Shots so they run 0, 1, 2… without gaps.
    static func compactShotIndices(_ layout: inout Layout) {
        let used = Set(layout.slots.map(\.shot)).sorted()
        for i in layout.slots.indices {
            layout.slots[i].shot = used.firstIndex(of: layout.slots[i].shot) ?? 0
        }
    }

    // MARK: Whole-Layout edits

    /// Switches landscape/portrait. Elements keep their centre (as a fraction of the canvas) and shrink
    /// by 2/3 so they still fit the other shape; the Operator rearranges from there.
    func setPortrait(_ portrait: Bool) {
        guard portrait != layout.isPortrait else { return }
        checkpoint()
        let k = 2.0 / 3.0
        let old = layout.canvasSize
        layout.isPortrait = portrait
        let new = layout.canvasSize
        let engine = SnapEngine(canvas: new)

        func convert(_ r: LayoutRect) -> LayoutRect {
            let width = r.width * old.width * k, height = r.height * old.height * k
            let cx = (r.x + r.width / 2) * new.width, cy = (r.y + r.height / 2) * new.height
            let px = engine.clamped(CGRect(x: cx - width / 2, y: cy - height / 2, width: width, height: height))
            return LayoutGeometry.normalized(px, canvas: new)
        }
        for i in layout.slots.indices { layout.slots[i].rect = convert(layout.slots[i].rect) }
        for i in layout.texts.indices {
            layout.texts[i].rect = convert(layout.texts[i].rect)
            layout.texts[i].size *= k
        }
        for i in layout.stickers.indices { layout.stickers[i].rect = convert(layout.stickers[i].rect) }
    }

    /// Replaces the design with a copy of `template`, keeping this Layout's id and name.
    func applyTemplate(_ template: Layout) {
        checkpoint()
        var next = template.copy(named: layout.name)
        next.id = layout.id
        layout = next
        selection = nil
    }
}
