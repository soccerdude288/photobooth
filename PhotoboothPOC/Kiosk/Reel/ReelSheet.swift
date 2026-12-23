import AVKit
import SwiftUI
import UniformTypeIdentifiers

/// "Make party reel…" for one Event, in two steps. **Review items**: leave out any Composite, GIF or
/// Guestbook Message. **Make**: the soundtrack, then render, preview, share and save.
struct ReelSheet: View {
    @Environment(\.verticalSizeClass) private var heightClass
    let event: Event
    /// The Event folder: the reel's settings and songs live here.
    let directory: URL
    /// Where the Composites, GIFs and Guestbook Messages are read from, when not `directory`: a
    /// Protected Event's unlocked cache. Its rendered reel goes there too, so locking removes it.
    var contentDirectory: URL? = nil
    let done: () -> Void

    @State private var model = ReelModel()
    @State private var pickingMusic = false
    @State private var sharing = false
    @State private var editMode: EditMode = .inactive

    var body: some View {
        NavigationStack {
            Group {
                switch model.step {
                case .review where model.phase != .loading:
                    ReelReviewView(model: model)
                case .review:
                    ProgressView("Looking through \(event.name)…").frame(maxWidth: .infinity, maxHeight: .infinity)
                case .make:
                    makeStep
                }
            }
            .navigationTitle("Party reel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Step", selection: Binding(get: { model.step }, set: { model.step = $0 })) {
                        Text("1  Review items").tag(ReelModel.Step.review)
                        Text("2  Make").tag(ReelModel.Step.make)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 340)
                    .disabled(model.phase == .loading || model.isBusy)
                    .accessibilityIdentifier("reelStep")
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { model.stopPreview(); model.cancel(); done() } }
                if model.step == .review, model.phase != .loading {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Next: Make", systemImage: "chevron.right") { model.step = .make }
                            .buttonStyle(.borderedProminent)
                            .labelStyle(.titleAndIcon)
                            .disabled(model.isEmpty)
                            .accessibilityIdentifier("reelNext")
                    }
                } else if model.step == .make, model.canMake {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Make reel", systemImage: "film.stack") {
                            model.stopPreview()
                            model.make(event: event, outputDirectory: contentDirectory)
                        }
                            .buttonStyle(.borderedProminent)
                            .labelStyle(.titleAndIcon)
                            .accessibilityIdentifier("makeReel")
                    }
                }
            }
        }
        .tint(.yellow)
        .operatorIdleHold(true)
        .operatorIdleHold(pickingMusic)
        .operatorIdleHold(sharing)
        .task {
            #if DEBUG
            await ReelSampleContent.prepare(directory: directory)
            #endif
            await model.load(event: event, directory: directory, contentDirectory: contentDirectory)
            #if DEBUG
            await ReelSampleContent.finish(model: model)
            #endif
        }
        .onDisappear { model.cleanUp() }
        .fileImporter(isPresented: $pickingMusic, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await model.addSongs(urls) } }
        }
        .sheet(isPresented: $sharing) {
            if case .finished(let url) = model.phase {
                ShareSheet(items: [url]).presentationDetents([.medium, .large])
            }
        }
    }

    // MARK: step 2

    private var makeStep: some View {
        Form {
            switch model.phase {
            case .loading, .ready, .failed:
                summarySection
                soundtrackSection
                if case .failed(let message) = model.phase {
                    Section { Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                        .accessibilityIdentifier("reelError")
                }
            case .rendering(let progress):
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Making the reel…").font(.headline)
                        ProgressView(value: progress)
                        Text("\(Int(progress * 100))%").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .accessibilityIdentifier("reelProgress")
                    Button("Cancel", role: .cancel) { model.cancel() }
                        .accessibilityIdentifier("cancelReel")
                }
            case .finished(let url):
                finished(url)
            }
        }
        .environment(\.editMode, $editMode)
    }

    @ViewBuilder private var summarySection: some View {
        Section {
            let timeline = model.timeline
            countRow("Photos", timeline.photoCount, "photo.on.rectangle")
            countRow("GIFs", timeline.gifCount, "livephoto")
            countRow("Guestbook Messages", timeline.messageCount, "video")
            LabeledContent {
                Text(Self.format(timeline.duration)).monospacedDigit()
            } label: {
                Label("Estimated length", systemImage: "clock")
            }
            .accessibilityIdentifier("reelMakeLength")
            Button("Back to review", systemImage: "chevron.left") { model.step = .review }
                .accessibilityIdentifier("reelBack")
        } header: {
            Text(event.name)
        } footer: {
            Text("\(model.includedCount) of \(model.candidates.count) items, in the order they happened, with the title card first. Test Sessions are left out.")
        }
    }

    private var soundtrackSection: some View {
        Section {
            ForEach(model.songs) { song in
                HStack(spacing: 8) {
                    Button { model.togglePreview(song) } label: {
                        Image(systemName: model.previewingSong == song.id ? "stop.circle.fill" : "play.circle.fill")
                            .font(.system(size: 28))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                    .accessibilityLabel(model.previewingSong == song.id ? "Stop \(song.title)" : "Play \(song.title)")
                    Text(song.title).lineLimit(1)
                    Spacer()
                    Text(Self.clock(song.duration)).foregroundStyle(.secondary).monospacedDigit()
                }
                .accessibilityIdentifier("reelSong")
            }
            .onMove { model.moveSongs(from: $0, to: $1) }
            .onDelete { model.deleteSongs(at: $0) }
            HStack {
                Button(model.songs.isEmpty ? "Choose songs…" : "Add more…", systemImage: "music.note.list") { pickingMusic = true }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("chooseMusic")
                Spacer()
                if model.songs.count > 1 {
                    Button(editMode == .active ? "Done" : "Reorder") {
                        withAnimation { editMode = editMode == .active ? .inactive : .active }
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("reorderSongs")
                }
            }
        } header: {
            Text("Soundtrack")
        } footer: {
            Text(soundtrackFooter)
        }
    }

    private var soundtrackFooter: String {
        guard !model.songs.isEmpty else { return "Audio files from Files; pick as many as you like. They play one after another." }
        let music = model.songs.reduce(0) { $0 + $1.duration }
        let fit = music < model.timeline.duration ? "The playlist starts over to fill the reel." : "The last song fades out at the end of the reel."
        return "\(model.songs.count) song\(model.songs.count == 1 ? "" : "s"), \(Self.format(music)), crossfading for 2 s. Music dips under each message. \(fit)"
    }

    private func countRow(_ title: String, _ count: Int, _ icon: String) -> some View {
        LabeledContent {
            Text("\(count)").monospacedDigit()
        } label: {
            Label(title, systemImage: icon)
        }
    }

    @ViewBuilder private func finished(_ url: URL) -> some View {
        Section {
            ReelPlayer(url: url)
                .frame(height: heightClass == .compact ? 190 : 360)
                .listRowInsets(EdgeInsets())
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("reelPreview")
        }
        Section {
            Button("Share", systemImage: "square.and.arrow.up") { sharing = true }
                .accessibilityIdentifier("shareReel")
            // A Protected Event never goes to Photos.
            if !event.isProtected {
                Button("Save to Photos", systemImage: "square.and.arrow.down") { model.saveToPhotos(url) }
                    .disabled(model.saveState == .saving)
                    .accessibilityIdentifier("saveReel")
            }
            switch model.saveState {
            case .saving: ProgressView()
            case .saved: Label("Saved to Photos", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed(let message): Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .idle: EmptyView()
            }
            Button("Make another…") { model.reset() }
        }
    }

    static func format(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return total >= 60 ? "\(total / 60) min \(total % 60) s" : "\(total) s"
    }

    private static func clock(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }
}

private struct ReelPlayer: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .background(Color.black)
            .onAppear {
                AudioRoute.useSpeaker()
                let player = AVPlayer(url: url)
                self.player = player
            }
            .onDisappear { player?.pause() }
    }
}

/// Plays a song from the soundtrack list so the Operator can hear it.
@MainActor
private final class SongPreviewer: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    var onFinish: (() -> Void)?

    func play(_ url: URL) -> Bool {
        stop()
        AudioRoute.useSpeaker()
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return false }
        player.delegate = self
        self.player = player
        return player.play()
    }

    func stop() {
        player?.stop()
        player = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.player = nil; self.onFinish?() }
    }
}

@Observable
@MainActor
final class ReelModel {
    enum Phase: Equatable {
        case loading
        case ready
        case rendering(progress: Double)
        case finished(URL)
        case failed(String)
    }

    enum Step: Hashable { case review, make }

    enum SaveState: Equatable { case idle, saving, saved, failed(String) }

    struct KindInfo {
        let kind: ReelSource.Kind
        let id: String
        let title: String
        let single: String
        let icon: String
    }

    static let kinds = [
        KindInfo(kind: .photo, id: "photos", title: "Photos", single: "Photo", icon: "photo.on.rectangle"),
        KindInfo(kind: .gif, id: "gifs", title: "GIFs", single: "GIF", icon: "livephoto"),
        KindInfo(kind: .message, id: "messages", title: "Guestbook Messages", single: "Message", icon: "video"),
    ]

    static func kind(of kind: ReelSource.Kind) -> KindInfo { kinds.first { $0.kind == kind }! }

    var step: Step = .review
    private(set) var phase: Phase = .loading
    private(set) var saveState: SaveState = .idle
    private(set) var songs: [ReelSong] = []
    private(set) var previewingSong: UUID?
    private(set) var eventName = ""

    @ObservationIgnored private var plan: ReelBuilder.Plan?
    @ObservationIgnored private var store: ReelSettingsStore?
    @ObservationIgnored private var settings = ReelSettings()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var outputURL: URL?
    @ObservationIgnored private let previewer = SongPreviewer()

    /// Everything the Event has, in time order, left out or not.
    var candidates: [ReelSource] { plan?.candidates ?? [] }
    var timeline: ReelTimeline { plan?.timeline ?? ReelTimeline.make(sources: []) }
    var includedCount: Int { candidates.count - candidates.filter { settings.excluded.contains($0.id) }.count }
    var isEmpty: Bool { includedCount == 0 }
    var isBusy: Bool { if case .rendering = phase { true } else { false } }
    var canMake: Bool {
        switch phase {
        case .ready, .failed: !isEmpty
        default: false
        }
    }

    func isIncluded(_ source: ReelSource) -> Bool { !settings.excluded.contains(source.id) }

    func includedCount(of kind: ReelSource.Kind) -> Int {
        candidates.filter { $0.kind == kind && isIncluded($0) }.count
    }

    func load(event: Event, directory: URL, contentDirectory: URL? = nil) async {
        guard plan == nil else { return }
        eventName = event.name
        let store = ReelSettingsStore(eventDirectory: directory)
        self.store = store
        settings = store.load()
        songs = settings.songs
        plan = await ReelBuilder.plan(event: event, directory: contentDirectory ?? directory, excluded: settings.excluded)
        previewer.onFinish = { [weak self] in self?.previewingSong = nil }
        phase = .ready
    }

    // MARK: review

    func toggle(_ source: ReelSource) {
        if !settings.excluded.insert(source.id).inserted { settings.excluded.remove(source.id) }
        excludedChanged()
    }

    func setAll(_ kind: ReelSource.Kind, included: Bool) {
        for source in candidates where source.kind == kind {
            if included { settings.excluded.remove(source.id) } else { settings.excluded.insert(source.id) }
        }
        excludedChanged()
    }

    private func excludedChanged() {
        plan = plan?.excluding(settings.excluded)
        persist()
    }

    // MARK: soundtrack

    func addSongs(_ urls: [URL]) async {
        guard let store else { return }
        var failed = 0
        for url in urls {
            if let song = try? await store.addSong(from: url) { settings.songs.append(song) } else { failed += 1 }
        }
        songs = settings.songs
        persist()
        if failed > 0 { phase = .failed(failed == 1 ? "Couldn't read that audio file." : "Couldn't read \(failed) of those audio files.") }
        else if case .failed = phase { phase = .ready }
    }

    func moveSongs(from source: IndexSet, to destination: Int) {
        settings.songs.move(fromOffsets: source, toOffset: destination)
        songs = settings.songs
        persist()
    }

    func deleteSongs(at offsets: IndexSet) {
        for index in offsets {
            if previewingSong == settings.songs[index].id { stopPreview() }
            store?.removeFile(of: settings.songs[index])
        }
        settings.songs.remove(atOffsets: offsets)
        songs = settings.songs
        persist()
    }

    func togglePreview(_ song: ReelSong) {
        if previewingSong == song.id { stopPreview(); return }
        guard let store, previewer.play(store.url(for: song)) else { return }
        previewingSong = song.id
    }

    func stopPreview() {
        previewer.stop()
        previewingSong = nil
    }

    private func persist() { store?.save(settings) }

    // MARK: render

    func make(event: Event, outputDirectory: URL? = nil) {
        guard let plan, let store else { return }
        phase = .rendering(progress: 0)
        saveState = .idle
        let safe = event.name.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
        let output = (outputDirectory ?? FileManager.default.temporaryDirectory).appendingPathComponent("\(safe) party reel.mp4")
        let music = songs.map { store.url(for: $0) }
        task = Task {
            do {
                let url = try await ReelBuilder.render(plan, music: music, to: output) { [weak self] progress in
                    if case .rendering = self?.phase { self?.phase = .rendering(progress: progress) }
                }
                outputURL = url
                phase = .finished(url)
            } catch is CancellationError {
                phase = .ready
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    func reset() {
        if let outputURL { try? FileManager.default.removeItem(at: outputURL) }
        outputURL = nil
        saveState = .idle
        phase = .ready
    }

    func saveToPhotos(_ url: URL) {
        saveState = .saving
        Task {
            do {
                try await PhotoLibrary.save(videoAt: url)
                saveState = .saved
            } catch {
                saveState = .failed(error.localizedDescription)
            }
        }
    }

    /// The songs and exclusions stay with the Event; only the working files go.
    func cleanUp() {
        cancel()
        stopPreview()
        if let outputURL { try? FileManager.default.removeItem(at: outputURL) }
    }
}
