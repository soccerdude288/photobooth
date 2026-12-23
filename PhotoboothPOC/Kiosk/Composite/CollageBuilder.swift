import UIKit

/// An Original Shot chosen for a collage: the Composite whose Session took it, and its JPEG.
struct CollageShot: Sendable {
    let compositeID: UUID
    let jpeg: Data
    /// The Original Shot's focus, so the collage crops it as its Session did.
    let focus: NormalisedRect?

    init(compositeID: UUID, jpeg: Data, focus: NormalisedRect? = nil) {
        self.compositeID = compositeID
        self.jpeg = jpeg
        self.focus = focus
    }

    init(_ original: OriginalShot, jpeg: Data) {
        self.init(compositeID: original.compositeID, jpeg: jpeg, focus: original.focus)
    }
}

/// Makes a new Composite after the Event from Original Shots of any of its Sessions, in any Layout:
/// renders it the way a Photo Session does (`CompositeRecipe`), saves it to the Gallery as a
/// Composite that names its sources, and queues Prints of it as the Gallery's reprint does. The
/// Composites the Shots came from are untouched.
@MainActor
struct CollageBuilder {
    enum CollageError: LocalizedError, Equatable {
        case wrongShotCount(expected: Int, got: Int)
        /// The Shot for this Shot index isn't a JPEG the booth can read.
        case unreadableShot(index: Int)

        var errorDescription: String? {
            switch self {
            case .wrongShotCount(let expected, let got): return "This Layout takes \(expected) photos, not \(got)."
            case .unreadableShot(let index): return "Photo \(index + 1) can't be read."
            }
        }
    }

    /// A rendered collage, ready to save.
    struct Collage: @unchecked Sendable {
        let layout: Layout
        let image: UIImage
        let jpeg: Data
        /// The Event has an Overlay but this Layout is the other way up, so it was left off.
        let overlayLeftOff: Bool
        /// The Composites the Shots came from, each once, in Shot order.
        let sourceCompositeIDs: [UUID]
        /// The Event it was made for.
        let event: Event
    }

    /// A small render for the builder's preview.
    struct Preview: @unchecked Sendable {
        let image: UIImage
        let overlayLeftOff: Bool
    }

    struct Saved {
        /// The new Gallery item, or its recovery copy when saving to the Event failed. Nil when even
        /// the recovery copy is only temporary.
        let composite: Composite?
        /// Saving to the Event failed and the collage went to Recovery.
        let rescued: Bool
        /// The copy going to Photos, when the Event saves there.
        let photosSave: Task<Void, Never>?
    }

    let store: EventStore
    let printQueue: PrintQueue
    var renderer = CompositeRenderer()
    var savePhoto: @Sendable (Data) async throws -> Void = { try await PhotoLibrary.save(photo: $0) }
    var photosIndex: PhotoLibraryIndex = .shared

    /// `shots[i]` goes in every slot with Shot index `i`; there must be `layout.shotCount` of them.
    /// Renders off the main actor.
    func render(layout: Layout, shots: [CollageShot]) async throws -> Collage {
        let (recipe, overlayLeftOff) = try recipe(for: layout, shots: shots)
        let event = store.event, renderer = self.renderer
        let rendered = try await Task.detached(priority: .userInitiated) { () throws -> UncheckedBox<(image: UIImage, jpeg: Data)> in
            let images = try Self.decode(shots) { UIImage(data: $0) }
            return UncheckedBox(recipe.renderJPEG(shots: images, focuses: shots.map(\.focus), renderer: renderer))
        }.value.value
        return Collage(layout: layout, image: rendered.image, jpeg: rendered.jpeg, overlayLeftOff: overlayLeftOff,
                       sourceCompositeIDs: Self.sources(of: shots), event: event)
    }

    /// The collage at `scale` (1 is the 300 dpi print), from downscaled Shots. Renders off the main actor.
    func preview(layout: Layout, shots: [CollageShot], scale: CGFloat) async throws -> Preview {
        let (recipe, overlayLeftOff) = try recipe(for: layout, shots: shots)
        let renderer = self.renderer
        let maxPixel = Int((max(layout.canvasSize.width, layout.canvasSize.height) * scale).rounded(.up))
        let image = try await Task.detached(priority: .userInitiated) { () throws -> UncheckedBox<UIImage> in
            let images = try Self.decode(shots) { Shot.thumbnail(of: $0, maxPixelSize: max(1, maxPixel)) }
            return UncheckedBox(recipe.render(shots: images, focuses: shots.map(\.focus), renderer: renderer, scale: scale))
        }.value.value
        return Preview(image: image, overlayLeftOff: overlayLeftOff)
    }

    /// Saves `collage` to its Event's Gallery as a Composite naming its sources, then sends it to
    /// Photos when the Event saves there, like a finished Session. A failed save goes to Recovery.
    func save(_ collage: Collage) async -> Saved {
        let event = collage.event
        var composite: Composite?
        var rescued = false
        do {
            let stored = try store.saveComposite(jpegData: collage.jpeg, layout: collage.layout,
                                                 sourceCompositeIDs: collage.sourceCompositeIDs)
            composite = stored
            if event.isProtected {
                // A Protected Event's save returns a plaintext Session scratch copy, which only a guest
                // Session's end clears. No Session ends here, so it goes now. The unlocked Gallery lists
                // its unlocked copies: add this one now, as a reimport from Recovery does.
                store.syncUnlockedCache()
                try? FileManager.default.removeItem(at: stored.fileURL)
                composite = store.composites().first { $0.id == stored.id } ?? store.printable(stored, event: event)
            }
        } catch {
            rescued = true
            do {
                let recovered = try store.recoverComposite(jpegData: collage.jpeg, layout: collage.layout, isTest: false, event: event,
                                                           sourceCompositeIDs: collage.sourceCompositeIDs,
                                                           reason: error.localizedDescription)
                composite = store.isDurableMedia(at: recovered.fileURL) ? recovered : nil
                store.reportSaveFailure(error, operation: "the collage; recovery copy at \(recovered.fileURL.path)", event: event)
            } catch {
                store.reportSaveFailure(error, operation: "the collage's temporary copy", event: event)
            }
        }
        // The collage's own Photos copy, so Delete everywhere finds it. Not its Shots' digests: those
        // belong to the source Composites, and deleting a collage leaves its sources alone. A Protected
        // Event never touches Photos, so it leaves no trace in the index either.
        if let id = composite?.id, !event.isProtected {
            let index = photosIndex, digest = PhotoLibraryIndex.digest(collage.jpeg)
            await Task.detached { index.link(compositeID: id, shotDigests: [digest]) }.value
        }
        var photosSave: Task<Void, Never>?
        if event.saveToPhotos, !event.isProtected {
            let save = savePhoto, jpeg = collage.jpeg, store = self.store
            photosSave = Task.detached {
                do { try await save(jpeg) }
                catch { await store.reportSaveFailure(error, operation: "the collage in Photos", event: event) }
            }
        }
        return Saved(composite: composite, rescued: rescued, photosSave: photosSave)
    }

    /// Queues `copies` (the Event's copies per Session by default) of a saved collage, as the
    /// Gallery's reprint does.
    @discardableResult
    func queuePrints(of composite: Composite, copies: Int? = nil) -> Print {
        printQueue.enqueue(store.reprintable(composite), copies: copies ?? store.event.copiesPerSession)
    }

    // MARK: -

    /// The Event's Overlay goes on only when it fits this Layout (`CompositeRecipe.overlayFits`).
    private func recipe(for layout: Layout, shots: [CollageShot]) throws -> (CompositeRecipe, overlayLeftOff: Bool) {
        guard shots.count == layout.shotCount else {
            throw CollageError.wrongShotCount(expected: layout.shotCount, got: shots.count)
        }
        let overlay = store.overlayImage()
        let fits = CompositeRecipe.overlayFits(layout, eventCollageLayout: store.collageLayout)
        let recipe = CompositeRecipe(layout: layout, overlay: fits ? overlay : nil, event: store.event, store: store)
        return (recipe, overlay != nil && !fits)
    }

    /// Each Shot decoded in place, so a Shot that won't decode fails rather than moving later ones up a slot.
    private nonisolated static func decode(_ shots: [CollageShot], with image: (Data) -> UIImage?) throws -> [UIImage] {
        try shots.enumerated().map { index, shot in
            guard let decoded = image(shot.jpeg) else { throw CollageError.unreadableShot(index: index) }
            return decoded
        }
    }

    private nonisolated static func sources(of shots: [CollageShot]) -> [UUID] {
        var seen = Set<UUID>()
        return shots.map(\.compositeID).filter { seen.insert($0).inserted }
    }
}
