import Observation
import UIKit

/// The collage builder's state: the Layout, which Original Shot fills each Shot index, the live
/// preview and saving. `CollageBuilder` does the rendering and saving; this decides what goes in.
///
/// A pick belongs to a Shot index, not a slot: a Layout that repeats a Shot index shows that one
/// Shot in each of its slots, and that is the only way one Shot fills two slots.
@Observable
@MainActor
final class CollageBuilderModel {
    enum Phase: Equatable {
        case loading
        /// A Protected Event that isn't unlocked.
        case locked
        /// No Original Shots to pick from, and why.
        case empty(OriginalShotCatalog.EmptyReason)
        case ready
    }

    /// What a save did, for the Gallery's notice.
    struct Outcome: Equatable {
        let composite: Composite?
        let rescued: Bool
        let print: Print?
        let notice: String
    }

    /// The smallest scale the preview renders at (1 is the 300 dpi print).
    static let minimumPreviewScale: CGFloat = 0.25

    /// The scale that draws `canvas` at one pixel per screen pixel in a pane of `pane` points, which
    /// it fills as `scaledToFit` does: never below `minimumPreviewScale` or above 1 (the print).
    nonisolated static func previewScale(pane: CGSize, displayScale: CGFloat, canvas: CGSize) -> CGFloat {
        guard canvas.width > 0, canvas.height > 0, pane.width > 0, pane.height > 0 else { return minimumPreviewScale }
        let fit = min(pane.width / canvas.width, pane.height / canvas.height) * max(displayScale, 1)
        return min(1, max(minimumPreviewScale, fit))
    }

    private(set) var phase: Phase = .loading
    /// The Event's Sessions with Original Shots, newest first.
    private(set) var groups: [OriginalShotGroup] = []
    private(set) var layout: Layout
    /// The Original Shot chosen for each Shot index.
    private(set) var picks: [Int: OriginalShot] = [:]
    /// The latest preview render.
    private(set) var preview: UIImage?
    /// The space the preview is shown in, in points, and the screen's scale (`setPreviewPane`).
    private(set) var previewPane: CGSize = .zero
    private(set) var displayScale: CGFloat = 2
    /// The Event has an Overlay and this Layout is the other way up, so it is left off.
    private(set) var overlayLeftOff = false
    private(set) var isSaving = false
    /// The last thing that went wrong, for the builder to show.
    var error: String?
    /// Prints for Save and print.
    var copies: Int

    let store: EventStore
    private let builder: CollageBuilder
    /// Each picked Shot's JPEG, by Original Shot id, read once when it is picked.
    @ObservationIgnored private var jpegs: [UUID: Data] = [:]
    @ObservationIgnored private var placeholder: Data?

    init(store: EventStore, builder: CollageBuilder) {
        self.store = store
        self.builder = builder
        layout = store.collageLayout
        copies = store.event.copiesPerSession
        overlayLeftOff = Self.overlayLeftOff(for: layout, store: store)
    }

    /// Reads the Event's Original Shots (`EventStore.originalShotGroups()`).
    func load() async {
        switch await store.originalShotGroups() {
        case .groups(let found):
            groups = found
            // A Shot whose Session was deleted meanwhile can't be used any more.
            let ids = Set(found.flatMap(\.shots).map(\.id))
            picks = picks.filter { ids.contains($0.value.id) }
            phase = .ready
        case .locked:
            groups = []
            phase = .locked
        case .empty(let reason):
            groups = []
            picks = [:]
            phase = .empty(reason)
        }
    }

    // MARK: - Layout and picks

    /// The Shot indices to fill, in order.
    var shotIndices: Range<Int> { 0..<layout.shotCount }

    /// How many slots of the Layout show Shot index `index`.
    func slotCount(for index: Int) -> Int { layout.slots.filter { $0.shot == index }.count }

    var isComplete: Bool { shotIndices.allSatisfy { picks[$0] != nil } }

    /// Switches Layout, keeping the picks for Shot indices it still has.
    func choose(_ layout: Layout) {
        self.layout = layout
        picks = picks.filter { $0.key < layout.shotCount }
        overlayLeftOff = Self.overlayLeftOff(for: layout, store: store)
    }

    /// The Shot index other than `index` that `shot` already fills, if any.
    func index(using shot: OriginalShot, otherThan index: Int) -> Int? {
        picks.first { $0.key != index && $0.value.id == shot.id }?.key
    }

    /// One Shot may fill only one Shot index (the Layout repeating that index is the exception).
    func canPick(_ shot: OriginalShot, for index: Int) -> Bool {
        shotIndices.contains(index) && self.index(using: shot, otherThan: index) == nil
    }

    /// Fills Shot index `index` with `shot`, reading its JPEG for the renderer.
    func pick(_ shot: OriginalShot, for index: Int) async {
        guard canPick(shot, for: index) else { return }
        picks[index] = shot
        guard jpegs[shot.id] == nil else { return }
        do {
            jpegs[shot.id] = try await store.originalShotData(shot)
        } catch {
            picks = picks.filter { $0.value.id != shot.id }
            self.error = error.localizedDescription
        }
    }

    func clear(_ index: Int) { picks[index] = nil }

    /// What tapping a Shot in the multi-select picker did.
    enum TapResult: Equatable {
        /// The Shot now fills this Shot index.
        case picked(Int)
        /// The Shot was taken out of this Shot index, and the picks after it moved up.
        case removed(Int)
        /// Every Shot index is filled already, so the Shot wasn't added.
        case full
        /// Its JPEG couldn't be read (`error` says why).
        case failed
    }

    /// The multi-select picker's tap: a picked Shot is taken out and the later picks move up one;
    /// any other Shot fills the first empty Shot index (so photos fill 1, 2, 3… in tap order, and
    /// after a per-photo pick leaves a gap, the next tap fills the gap). Refused when none is left.
    func tap(_ shot: OriginalShot) async -> TapResult {
        if let taken = picks.first(where: { $0.value.id == shot.id })?.key {
            deselect(taken)
            return .removed(taken)
        }
        guard let index = shotIndices.first(where: { picks[$0] == nil }) else { return .full }
        await pick(shot, for: index)
        return picks[index]?.id == shot.id ? .picked(index) : .failed
    }

    /// Takes out Shot index `index`'s pick and moves every later pick up one Shot index.
    func deselect(_ index: Int) {
        guard picks[index] != nil else { return }
        var moved: [Int: OriginalShot] = [:]
        for (key, shot) in picks where key != index { moved[key > index ? key - 1 : key] = shot }
        picks = moved
    }

    func clearAll() { picks = [:] }

    /// Swaps the picks of two Shot indices; with one empty, the photo moves there. (A slot's own
    /// crop, once there is one, resets when its photo changes.)
    @discardableResult
    func swap(_ a: Int, _ b: Int) -> Bool {
        guard a != b, shotIndices.contains(a), shotIndices.contains(b), picks[a] != nil || picks[b] != nil else { return false }
        (picks[a], picks[b]) = (picks[b], picks[a])
        return true
    }

    /// The Shot index of the slot at `point` (0...1 on the canvas), the topmost where slots overlap.
    func shotIndex(atUnit point: CGPoint) -> Int? { Self.shotIndex(atUnit: point, in: layout) }

    nonisolated static func shotIndex(atUnit point: CGPoint, in layout: Layout) -> Int? {
        layout.slots.last { slot in
            point.x >= slot.rect.x && point.x <= slot.rect.x + slot.rect.width
                && point.y >= slot.rect.y && point.y <= slot.rect.y + slot.rect.height
        }?.shot
    }

    /// `-screen collageBuilder`: fills every photo, taking turns between the Sessions, so the
    /// screenshot shows a finished preview mixed from more than one.
    func pickSamplesForPreview() async {
        guard !groups.isEmpty else { return }
        for index in shotIndices where picks[index] == nil {
            let group = groups[index % groups.count]
            guard let shot = group.shots.first(where: { canPick($0, for: index) }) else { continue }
            await pick(shot, for: index)
        }
    }

    /// The group (Session) a picked Shot came from.
    func group(of shot: OriginalShot) -> OriginalShotGroup? { groups.first { $0.id == shot.compositeID } }

    // MARK: - Preview

    /// The preview pane's size in points, from the view. The preview is drawn again for it.
    func setPreviewPane(_ size: CGSize, displayScale: CGFloat) {
        let size = CGSize(width: size.width.rounded(), height: size.height.rounded())
        guard size != previewPane || displayScale != self.displayScale else { return }
        previewPane = size
        self.displayScale = displayScale
    }

    /// The scale the preview renders at: the pane's size at the screen's scale, in steps of 5 % so a
    /// pixel of layout jitter doesn't draw it again.
    var previewScale: CGFloat {
        let exact = Self.previewScale(pane: previewPane, displayScale: displayScale, canvas: layout.canvasSize)
        return min(1, (exact * 20).rounded(.up) / 20)
    }

    /// Changes whenever the preview needs drawing again.
    var previewKey: String {
        let slots = shotIndices.map { index -> String in
            guard let shot = picks[index] else { return "-" }
            return jpegs[shot.id] == nil ? "…" : shot.id.uuidString
        }
        return ([layout.id, "\(store.layouts.revision)", "\(previewScale)"] + slots).joined(separator: "|")
    }

    /// Draws the preview at `previewScale` after `debounce`, so a burst of changes (a window being
    /// resized, photos tapped quickly) draws once. The old preview stays up until the new one is ready.
    func renderPreview(debounce: Duration = .zero) async {
        if debounce > .zero {
            try? await Task.sleep(for: debounce)
            if Task.isCancelled { return }
        }
        let layout = self.layout
        let scale = previewScale
        do {
            let rendered = try await builder.preview(layout: layout, shots: currentShots(), scale: scale)
            guard layout.id == self.layout.id, !Task.isCancelled else { return }
            preview = rendered.image
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    /// The collage at print resolution (the Layout's whole canvas), for the full-size view. Drawn from
    /// the picked Shots already read from the unlocked cache and returned, never written to disk:
    /// whoever holds it keeps it in memory only. Nil when it couldn't be drawn (`error` says why).
    func renderFullSize() async -> UIImage? {
        do {
            return try await builder.preview(layout: layout, shots: currentShots(), scale: 1).image
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    /// A grey photo stands in for each Shot index not filled yet.
    private func currentShots() -> [CollageShot] {
        shotIndices.map { index -> CollageShot in
            if let shot = picks[index], let jpeg = jpegs[shot.id] { return CollageShot(shot, jpeg: jpeg) }
            return CollageShot(compositeID: UUID(), jpeg: placeholderJPEG())
        }
    }

    // MARK: - Save

    /// Renders the collage at full size and saves it to the Gallery; with `print`, queues `copies`.
    func save(print: Bool) async -> Outcome? {
        guard isComplete, !isSaving else { return nil }
        isSaving = true
        defer { isSaving = false }
        do {
            var shots: [CollageShot] = []
            for index in shotIndices {
                guard let shot = picks[index] else { return nil }
                let jpeg: Data
                if let read = jpegs[shot.id] { jpeg = read } else {
                    jpeg = try await store.originalShotData(shot)
                    jpegs[shot.id] = jpeg
                }
                shots.append(CollageShot(shot, jpeg: jpeg))
            }
            let collage = try await builder.render(layout: layout, shots: shots)
            let saved = await builder.save(collage)
            var queued: Print?
            if print, let composite = saved.composite { queued = builder.queuePrints(of: composite, copies: copies) }
            return Outcome(composite: saved.composite, rescued: saved.rescued, print: queued,
                           notice: Self.notice(saved: saved.composite != nil, rescued: saved.rescued, copies: queued?.copies))
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    static func notice(saved: Bool, rescued: Bool, copies: Int?) -> String {
        let printed = copies.map { " and sent \($0) \($0 == 1 ? "copy" : "copies") to the Print Queue" } ?? ""
        if rescued {
            return saved ? "The collage couldn't be saved to the Event, so it went to Recovery\(printed)."
                : "The collage couldn't be saved. See Status for the error."
        }
        return "Saved the collage to the Gallery\(printed)."
    }

    // MARK: -

    private static func overlayLeftOff(for layout: Layout, store: EventStore) -> Bool {
        !CompositeRecipe.overlayFits(layout, eventCollageLayout: store.collageLayout) && store.overlayImage() != nil
    }

    private func placeholderJPEG() -> Data {
        if let placeholder { return placeholder }
        let size = CGSize(width: 300, height: 200)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.32, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.jpegData(compressionQuality: 0.8) ?? Data()
        placeholder = data
        return data
    }
}
