import Observation
import UIKit

/// The Logo lab's state (`LogoLabView`): the original and what the lab sees in it, the backdrops, the
/// advisor's suggestion (computed off the main actor), and the previews of each place. Every change of
/// version saves straight to the Event (`Event.logoVariants`), so the Event's pages and guest preview
/// follow at once.
@Observable
@MainActor
final class LogoLabModel {
    /// One preview tile: a variant drawn at a place, over one backdrop (nil: the place has no backdrops).
    struct PreviewKey: Hashable {
        let place: LogoPlace
        let treatment: LogoTreatment
        let backdrop: String?
    }

    /// What the suggestion depends on; a change scores again.
    struct Inputs: Equatable {
        var logoRevision: Int
        var look: BoothLookID
        var accent: String?
        var layoutID: String
        var layoutRevision: Int
        var backdrops: [String]
        var eventName: String
    }

    /// How many backdrops a place's row shows the chosen version over.
    static let rowBackdrops = 6

    let store: EventStore
    private let camera: (any MainCamera)?
    /// The assistant Ask the assistant talks to; nil where there is none.
    private let assistant: (any AssistantProvider)?

    private(set) var original: UIImage?
    private(set) var shape: LogoShape?
    private(set) var backdrops: [LogoBackdrop] = []
    /// Small copies of the backdrops for the strip and the thank-you previews, by backdrop id.
    private(set) var thumbnails: [String: UIImage] = [:]
    private(set) var isLoadingBackdrops = false
    private(set) var suggestion: LogoSuggestion?
    /// The backdrop ids the suggestion was scored against, in its order (`Score.worstBackdrop` indexes these).
    private(set) var scoredBackdrops: [String] = []

    /// The backdrops the advisor scores: the real photos (Event Shots, picks, venue test shots) when
    /// there are any, else the built-in samples. The samples are stand-ins for a room not seen yet;
    /// once a real one is there, an extreme sample (the busy pattern) would sink every version.
    nonisolated static func scoringBackdrops(_ all: [LogoBackdrop]) -> [LogoBackdrop] {
        let real = all.filter { if case .sample = $0.source { false } else { true } }
        return real.isEmpty ? all : real
    }
    private(set) var isComputing = false
    /// Each variant drawn from the preview copy of the original, in the Event's Look.
    private(set) var variantImages: [LogoTreatment: UIImage] = [:]
    private(set) var previews: [PreviewKey: UIImage] = [:]
    /// The venue test shot under way, for its countdown.
    private(set) var venueShot: VenueTestShot?
    /// A problem to show (a photo that couldn't be read, a failed test shot).
    var message: String?

    private var previewOriginal: UIImage?
    private var scoredInputs: Inputs?
    private var scoreTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?

    // MARK: Ask the assistant

    /// What would be sent, while the Operator looks it over (the confirmation sheet). Nil otherwise.
    var askPayload: LogoCritiquePayload?
    private(set) var isPreparingAsk = false
    private(set) var isAsking = false
    /// The assistant's latest valid answer: one more candidate per place, never applied by itself.
    private(set) var assistantPick: LogoAssistantPick?
    /// The pick's treatments scored like the suggestion's candidates, per place.
    private(set) var assistantScores: [LogoPlace: [LogoSuggestion.Score]] = [:]
    /// A failure or a rejected answer, in plain words.
    var assistantMessage: String?
    private var askTask: Task<Void, Never>?

    init(store: EventStore, camera: (any MainCamera)? = nil, assistant: (any AssistantProvider)? = nil) {
        self.store = store
        self.camera = camera
        self.assistant = assistant
    }

    // MARK: What the screen reads

    var variants: LogoVariants { store.event.logoVariants }
    var look: BoothLook { store.event.look }

    /// The Layout the print places are previewed on: the first of the Event's photo Layouts (the one
    /// guests get first, then Collage, Single, Strip) that draws a logo; else the one guests get first.
    var layout: Layout {
        let first = GuestPreview(store: store).layout ?? store.collageLayout
        let all = [first, store.collageLayout, store.singleLayout, store.stripLayout]
        return all.first { LogoLabPreviews.uses(.corner, layout: $0) || LogoLabPreviews.uses(.paper, layout: $0) } ?? first
    }

    var inputs: Inputs {
        let layout = layout
        return Inputs(logoRevision: store.logoRevision, look: store.event.themeID, accent: store.event.customAccent,
                      layoutID: layout.id, layoutRevision: store.layouts.revision, backdrops: backdrops.map(\.id),
                      eventName: store.event.name)
    }

    /// Whether the Layout draws the logo at `place`.
    func uses(_ place: LogoPlace) -> Bool { LogoLabPreviews.uses(place, layout: layout) }

    var suggestionsInUse: Bool { suggestion.map(variants.matches) ?? false }
    var isOriginal: Bool { variants == .original }

    /// The variants to offer: the suggestion's candidates, and any version the Event already uses that
    /// isn't one of them (picked before, or by the assistant).
    var candidates: [LogoTreatment] {
        var list = suggestion?.candidates ?? [.original]
        for place in LogoPlace.allCases {
            let treatment = variants.treatment(for: place)
            if !list.contains(treatment) { list.append(treatment) }
        }
        if let pick = assistantPick?.defaultChoice.treatment, !list.contains(pick) { list.append(pick) }
        return list
    }

    /// The variants offered at `place`: `candidates`, and the assistant's pick for it.
    func candidates(for place: LogoPlace) -> [LogoTreatment] {
        // The assistant's pick goes first, so it's on screen when it comes back.
        guard let pick = assistantPick?.places[place]?.treatment else { return candidates }
        return [pick] + candidates.filter { $0 != pick }
    }

    /// Every variant some place offers: what the previews are drawn for.
    private var allCandidates: [LogoTreatment] {
        var list = candidates
        for treatment in assistantPick?.treatments ?? [] where !list.contains(treatment) { list.append(treatment) }
        return list
    }

    /// The assistant's pick at `place`, with its reason.
    func assistantChoice(_ place: LogoPlace) -> LogoAssistantPick.Choice? { assistantPick?.places[place] }

    /// How `treatment` scored at `place`: the suggestion's score, else the assistant pick's.
    func score(_ place: LogoPlace, _ treatment: LogoTreatment) -> LogoSuggestion.Score? {
        suggestion?.places[place]?.score(for: treatment) ?? assistantScores[place]?.first { $0.treatment == treatment }
    }

    /// The backdrop the lab found hardest for `treatment` at `place`, by id.
    func worstBackdrop(_ place: LogoPlace, _ treatment: LogoTreatment) -> String? {
        guard let index = score(place, treatment)?.worstBackdrop, scoredBackdrops.indices.contains(index)
        else { return nil }
        return scoredBackdrops[index]
    }

    func backdropName(_ id: String?) -> String? { id.flatMap { id in backdrops.first { $0.id == id }?.name } }

    /// The backdrops a place's row shows the chosen version over, hardest first.
    func rowBackdrops(_ place: LogoPlace) -> [String] {
        guard place == .corner || place == .thankYou else { return [] }
        var ids = backdrops.map(\.id)
        if let worst = worstBackdrop(place, variants.treatment(for: place)), let index = ids.firstIndex(of: worst) {
            ids.insert(ids.remove(at: index), at: 0)
        }
        return Array(ids.prefix(place == .thankYou ? 4 : Self.rowBackdrops))
    }

    /// The one backdrop a candidate's tile shows: its hardest at that place.
    func candidateBackdrop(_ place: LogoPlace, _ treatment: LogoTreatment) -> String? {
        guard place == .corner || place == .thankYou else { return nil }
        return worstBackdrop(place, treatment) ?? backdrops.first?.id
    }

    // MARK: Changing versions (saved to the Event)

    func useSuggestions() {
        guard let suggestion else { return }
        store.event.logoVariants.apply(suggestion)
    }

    /// `place` shows `treatment`: its own version, or back to the default when `treatment` is the default.
    func choose(_ treatment: LogoTreatment, for place: LogoPlace) {
        store.event.logoVariants = variants.choosing(treatment, for: place)
    }

    func useDefault(for place: LogoPlace) {
        store.event.logoVariants.set(nil, for: place)
    }

    func makeDefault(_ treatment: LogoTreatment) {
        store.event.logoVariants = variants.makingDefault(treatment)
    }

    func backToOriginal() {
        store.event.logoVariants = .original
    }

    // MARK: Loading and scoring

    /// Loads the logo and the backdrops, then scores. Call from the screen's `task`.
    func start() async {
        await loadOriginal()
        await reloadBackdrops()
    }

    /// The original and what the lab sees in it, read again (a new logo).
    func loadOriginal() async {
        let image = store.originalLogoImage()
        original = image
        guard let image else {
            shape = nil
            previewOriginal = nil
            return
        }
        let box = UncheckedBox(image)
        let result = await Task.detached(priority: .userInitiated) {
            let small = LogoBitmap(box.value, maxLongEdge: LogoLabPreviews.originalLongEdge)?.image() ?? box.value
            return UncheckedBox((LogoShape.analyse(box.value), small))
        }.value
        guard original === image else { return }
        shape = result.value.0
        previewOriginal = result.value.1
    }

    /// Every backdrop source again (after adding or removing one, or when a Protected Event locks).
    func reloadBackdrops() async {
        isLoadingBackdrops = true
        await LogoBackdropSample.prepare()
        let loaded = await LogoBackdrops(store: store).all()
        let missing = loaded.filter { thumbnails[$0.id] == nil }.map { UncheckedBox(($0.id, $0.image)) }
        let made = await Task.detached(priority: .userInitiated) {
            missing.map { item in
                UncheckedBox((item.value.0, Self.thumbnail(item.value.1, longEdge: 360)))
            }
        }.value
        for item in made { thumbnails[item.value.0] = item.value.1 }
        backdrops = loaded
        isLoadingBackdrops = false
        await rescoreIfNeeded()
    }

    /// Scores again when anything the suggestion depends on changed.
    func rescoreIfNeeded() async {
        let inputs = inputs
        guard inputs != scoredInputs else { return }
        if scoredInputs?.logoRevision != inputs.logoRevision { await loadOriginal() }
        scoredInputs = inputs
        variantImages = [:]
        previews = [:]
        suggestion = nil
        scoreTask?.cancel()
        guard let original else {
            isComputing = false
            return
        }
        isComputing = true
        refreshPreviews()
        let scored = Self.scoringBackdrops(backdrops)
        let box = UncheckedBox((original, scored.map { LogoScoringBackdrop($0) }, look, store.event.customAccent, layout))
        let ids = scored.map(\.id)
        let task = Task {
            let result = await Task.detached(priority: .userInitiated) {
                let (original, backdrops, look, accent, layout) = box.value
                return LogoAdvisor.suggest(original: original, backdrops: backdrops, look: look, accent: accent, layout: layout)
            }.value
            guard !Task.isCancelled, self.scoredInputs == inputs else { return }
            self.suggestion = result
            self.scoredBackdrops = ids
            self.isComputing = false
            self.refreshPreviews()
            await self.scoreAssistantPick()
        }
        scoreTask = task
        await task.value
    }

    /// Scores the assistant's pick against what the suggestion was scored on, then draws its previews.
    private func scoreAssistantPick() async {
        assistantScores = [:]
        guard let pick = assistantPick, let original, let inputs = scoredInputs else { return }
        let suggested = suggestion?.candidates ?? []
        let extra = pick.treatments.filter { !suggested.contains($0) }
        guard !extra.isEmpty else { return }
        let scored = Self.scoringBackdrops(backdrops)
        let box = UncheckedBox((original, scored.map { LogoScoringBackdrop($0) }, look, store.event.customAccent, layout))
        let result = await Task.detached(priority: .userInitiated) {
            let (original, backdrops, look, accent, layout) = box.value
            return LogoAdvisor.scores(of: extra, original: original, backdrops: backdrops, look: look, accent: accent, layout: layout)
        }.value
        guard scoredInputs == inputs, assistantPick == pick else { return }
        assistantScores = result
        refreshPreviews()
    }

    // MARK: Previews

    /// Draws the previews the screen needs and doesn't have: each place's chosen version first, then
    /// every candidate's tile. Runs in the background, one tile at a time, so tiles appear as they're ready.
    func refreshPreviews() {
        renderTask?.cancel()
        guard let small = previewOriginal else { return }
        let palette = LogoPalette(look: look)
        let candidates = allCandidates
        var treatments = LogoPlace.allCases.map { variants.treatment(for: $0) }
        for candidate in candidates where !treatments.contains(candidate) { treatments.append(candidate) }
        let missingVariants = treatments.filter { variantImages[$0] == nil }

        var keys: [PreviewKey] = []
        if uses(.corner) {
            let current = variants.treatment(for: .corner)
            keys += rowBackdrops(.corner).map { PreviewKey(place: .corner, treatment: current, backdrop: $0) }
        }
        if uses(.paper) { keys.append(PreviewKey(place: .paper, treatment: variants.treatment(for: .paper), backdrop: nil)) }
        if suggestion != nil {
            for candidate in candidates {
                if uses(.corner), let backdrop = candidateBackdrop(.corner, candidate) {
                    keys.append(PreviewKey(place: .corner, treatment: candidate, backdrop: backdrop))
                }
                if uses(.paper) { keys.append(PreviewKey(place: .paper, treatment: candidate, backdrop: nil)) }
            }
        }
        var seen = Set<PreviewKey>()
        keys = keys.filter { previews[$0] == nil && seen.insert($0).inserted }
        guard !missingVariants.isEmpty || !keys.isEmpty else { return }

        let layout = UncheckedBox(layout)
        let images = UncheckedBox(store.layouts.images)
        let caption = FooterCaption(eventName: store.event.name)
        let photos = Dictionary(backdrops.map { ($0.id, UncheckedBox(UIImage(cgImage: $0.image))) }, uniquingKeysWith: { a, _ in a })
        let source = UncheckedBox(small)
        renderTask = Task {
            for treatment in missingVariants {
                let image = await Task.detached(priority: .userInitiated) {
                    UncheckedBox(LogoVariantRenderer.render(source.value, treatment, palette: palette))
                }.value
                if Task.isCancelled { return }
                variantImages[treatment] = image.value
            }
            let sampleShots = keys.contains { $0.place == .paper }
                ? await Task.detached { UncheckedBox(LayoutThumbnails.sampleShots(width: 700)) }.value.value : []
            for key in keys {
                guard let logo = variantImages[key.treatment] else { continue }
                let otherPlace: LogoPlace = key.place == .corner ? .paper : .corner
                let otherTreatment = variants.treatment(for: otherPlace)
                let other = UncheckedBox(variantImages[otherTreatment])
                let logoBox = UncheckedBox(logo)
                let photo = key.backdrop.flatMap { photos[$0] }
                let shots = UncheckedBox(sampleShots)
                let image = await Task.detached(priority: .userInitiated) { () -> UncheckedBox<UIImage?> in
                    switch key.place {
                    case .corner:
                        guard let photo else { return UncheckedBox(nil) }
                        return UncheckedBox(LogoLabPreviews.corner(layout: layout.value, photo: photo.value, logo: logoBox.value,
                                                                   backing: key.treatment.backing, paperLogo: other.value,
                                                                   caption: caption, images: images.value))
                    case .paper:
                        return UncheckedBox(LogoLabPreviews.paper(layout: layout.value, shots: shots.value, paperLogo: logoBox.value,
                                                                  cornerLogo: other.value, cornerBacking: otherTreatment.backing,
                                                                  caption: caption, images: images.value))
                    case .start, .thankYou:
                        return UncheckedBox(nil)
                    }
                }.value
                if Task.isCancelled { return }
                if let drawn = image.value { previews[key] = drawn }
            }
        }
    }

    // MARK: Backdrops

    func addFromPhotos(_ items: [Data]) async {
        let backdrops = LogoBackdrops(store: store)
        var failed = false
        for data in items {
            do { try await backdrops.addFromPhotos(data) } catch { failed = true }
        }
        if failed { message = LogoBackdropError.unreadableImage.localizedDescription }
        await reloadBackdrops()
    }

    var canTakeVenueShot: Bool { camera != nil && venueShot == nil }

    func takeVenueShot() async {
        guard let camera, venueShot == nil else { return }
        let shot = VenueTestShot(camera: camera)
        venueShot = shot
        defer { venueShot = nil }
        do {
            if try await shot.take(into: LogoBackdrops(store: store)) != nil { await reloadBackdrops() }
        } catch {
            message = error.localizedDescription
        }
    }

    func cancelVenueShot() { venueShot?.cancel() }

    func remove(_ backdrop: LogoBackdrop) async {
        do {
            try LogoBackdrops(store: store).remove(backdrop)
            thumbnails[backdrop.id] = nil
        } catch {
            message = error.localizedDescription
        }
        await reloadBackdrops()
    }

    func stop() {
        scoreTask?.cancel()
        renderTask?.cancel()
        venueShot?.cancel()
        cancelAsk()
    }

    // MARK: Ask the assistant

    /// Whether Ask the assistant shows, and if it can be tapped.
    enum AskAvailability: Equatable {
        /// No key saved, or no assistant: the button isn't shown.
        case hidden
        case disabled(reason: String)
        case ready
    }

    nonisolated static func askAvailability(keySaved: Bool, online: Bool, hasSuggestion: Bool, busy: Bool) -> AskAvailability {
        guard keySaved else { return .hidden }
        if !online { return .disabled(reason: "No internet connection") }
        if !hasSuggestion { return .disabled(reason: "Wait for the lab's own suggestions") }
        if busy { return .disabled(reason: "Asking the assistant…") }
        return .ready
    }

    func askAvailability(keySaved: Bool, online: Bool) -> AskAvailability {
        guard assistant != nil else { return .hidden }
        return Self.askAvailability(keySaved: keySaved, online: online, hasSuggestion: suggestion != nil && original != nil,
                                    busy: isAsking || isPreparingAsk)
    }

    /// The versions sent: the best few across the places the Layout uses, best first.
    var versionsToSend: [LogoTreatment] {
        guard let suggestion else { return [] }
        var ranked: [(LogoTreatment, Double)] = []
        for place in LogoPlace.allCases where uses(place) {
            for score in suggestion.places[place]?.scores ?? [] {
                if let i = ranked.firstIndex(where: { $0.0 == score.treatment }) {
                    ranked[i].1 = max(ranked[i].1, score.score)
                } else {
                    ranked.append((score.treatment, score.score))
                }
            }
        }
        let best = ranked.sorted { $0.1 > $1.1 }.map(\.0)
        return Array(best.prefix(LogoCritiquePayload.maxVersions))
    }

    /// Builds what would be sent and shows it for confirmation (`askPayload`). Nothing is sent here.
    func prepareAsk() async {
        guard let original, let small = previewOriginal, let suggestion, !isPreparingAsk, !isAsking else { return }
        isPreparingAsk = true
        defer { isPreparingAsk = false }
        let treatments = versionsToSend
        let palette = LogoPalette(look: look)
        let ready = variantImages
        let places = LogoPlace.allCases.filter { uses($0) }
        let scores = suggestion.places.mapValues(\.scores)
        let context = LogoCritiquePayload.context(eventName: store.event.name, lookName: look.name, places: places,
                                                  scores: scores, versions: treatments)
        let box = UncheckedBox((original, small, ready, backdrops))
        let payload = await Task.detached(priority: .userInitiated) {
            let (original, small, ready, backdrops) = box.value
            let versions = treatments.map { ($0, ready[$0] ?? LogoVariantRenderer.render(small, $0, palette: palette)) }
            return UncheckedBox(LogoCritiquePayload.make(original: original, versions: versions, backdrops: backdrops, context: context))
        }.value
        askPayload = payload.value
    }

    /// Sends what the Operator confirmed. The answer becomes one more candidate per place; nothing is applied.
    func sendAsk() {
        guard let payload = askPayload, let assistant, !isAsking else { return }
        askPayload = nil
        assistantMessage = nil
        isAsking = true
        let offersDisc = shape?.offersDiscAndPlate ?? false
        askTask = Task {
            defer { isAsking = false }
            do {
                let critic = LogoCritic(provider: assistant)
                switch try await critic.ask(payload.parts, offersDiscAndPlate: offersDisc) {
                case let .pick(pick):
                    assistantPick = pick
                    await scoreAssistantPick()
                    refreshPreviews()
                case let .rejected(problems):
                    assistantMessage = "The assistant's answer couldn't be used: \(problems.first ?? "it sent no suggestion.")"
                        + (problems.count > 1 ? " (and \(problems.count - 1) more)" : "")
                }
            } catch is CancellationError {
            } catch let error as AssistantError {
                assistantMessage = error.message
            } catch {
                assistantMessage = AssistantError.badResponse.message
            }
        }
    }

    /// Waits for the request in flight, if any (tests).
    func finishAsk() async { await askTask?.value }

    /// Closes the confirmation, or stops the request in flight: it costs money.
    func cancelAsk() {
        askPayload = nil
        askTask?.cancel()
        askTask = nil
        isAsking = false
    }

    nonisolated static func thumbnail(_ image: CGImage, longEdge: CGFloat) -> UIImage {
        let longest = CGFloat(max(image.width, image.height))
        let scale = min(1, longEdge / max(longest, 1))
        let size = CGSize(width: (CGFloat(image.width) * scale).rounded(), height: (CGFloat(image.height) * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
