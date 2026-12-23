import AVKit
import SwiftUI

/// The Event's finished prints, GIFs and Guestbook Messages. Composites can be reprinted; test prints
/// live in Test Session.
struct GalleryView: View {
    @Environment(EventStore.self) private var store
    @Environment(AppEnvironment.self) private var env

    @State private var playing: GuestbookMessage?
    @State private var reprintNotice: String?
    /// The open collage builder (Make a collage).
    @State private var collage: CollageBuilderModel?
    /// Photos, or only the Retaken Composites.
    @State private var filter: GalleryFilter = KioskLaunch.screen == .galleryRetaken ? .retaken : .photos
    /// Upload all photos without a QR code.
    @State private var uploadAll = ShareUploadBatch()

    /// Every Composite, Retaken ones included, oldest first.
    private var allComposites: [Composite] {
        _ = store.contentRevision
        return store.composites(includingRetaken: true)
    }

    private var composites: [Composite] { filter.composites(from: allComposites) }

    private var gifs: [Gif] {
        _ = store.contentRevision
        return store.gifs().reversed()
    }

    private var messages: [GuestbookMessage] {
        _ = store.contentRevision
        return store.guestbookMessages().reversed()
    }

    var body: some View {
        ProtectedContentGate { gallery }
            .navigationTitle("Gallery")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Make a collage", systemImage: "rectangle.3.group", action: openCollageBuilder)
                        .accessibilityIdentifier("makeCollage")
                }
            }
            .fullScreenCover(isPresented: Binding(get: { collage != nil }, set: { if !$0 { collage = nil } })) {
                if let collage {
                    CollageBuilderView(model: collage) { outcome in
                        if let outcome { reprintNotice = outcome.notice }
                        self.collage = nil
                    }
                }
            }
            .onAppear {
                if KioskLaunch.screen == .collageBuilder || KioskLaunch.screen == .collageBuilderEmpty, collage == nil {
                    openCollageBuilder()
                }
            }
    }

    private func openCollageBuilder() {
        collage = CollageBuilderModel(store: store, builder: CollageBuilder(store: store, printQueue: env.printQueue,
                                                                             photosIndex: env.photosIndex))
    }

    private var gallery: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if uploadAll.isRunning {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(uploadAll.progressText)
                            .accessibilityIdentifier("uploadAllProgress")
                        Spacer()
                        Button("Stop", role: .cancel) { uploadAll.stop() }
                            .accessibilityIdentifier("uploadAllStop")
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemGroupedBackground)))
                }
                if let reprintNotice {
                    Label(reprintNotice, systemImage: reprintNotice.contains("Print Queue") ? "printer.fill" : "checkmark.circle.fill")
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemGroupedBackground)))
                        .accessibilityIdentifier("reprintNotice")
                }
                if store.event.sessionKinds.offers(.photo) || !allComposites.isEmpty {
                    HStack {
                        Text("Photos").font(.title2.bold())
                        Spacer()
                        if offersUploadAll {
                            Button("Upload all for QR codes", systemImage: "qrcode", action: startUploadAll)
                                .buttonStyle(.bordered)
                                .disabled(uploadAll.isRunning)
                                .accessibilityIdentifier("uploadAllQR")
                        }
                    }
                    photosFilter
                    SavedCompositeGrid(composites: composites,
                                       emptyMessage: filter == .retaken ? "No retaken photos."
                                           : "No photos yet. Finished Photo Sessions appear here.",
                                       reprint: reprint)
                }
                if store.event.sessionKinds.offers(.gif) || !gifs.isEmpty {
                    Text("GIFs").font(.title2.bold())
                    SavedGifGrid(gifs: gifs, emptyMessage: "No GIFs yet. Finished GIF Sessions appear here.")
                }
                if store.event.sessionKinds.offers(.guestbook) || !messages.isEmpty {
                    Text("Guestbook Messages").font(.title2.bold())
                    guestbookList
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .operatorIdleHold(playing != nil || collage != nil || uploadAll.isRunning)
        .sheet(item: $playing) { message in
            MessagePlayerSheet(message: message) { playing = nil }
        }
    }

    /// Offered once the Event has a Retaken Composite (or while it's chosen, so it can be switched back).
    @ViewBuilder private var photosFilter: some View {
        let retakenCount = allComposites.filter(\.retaken).count
        if retakenCount > 0 || filter == .retaken {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Show", selection: $filter) {
                    ForEach(GalleryFilter.allCases) { Text($0.title(retakenCount: retakenCount)).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                .accessibilityIdentifier("galleryFilter")
                if filter == .retaken {
                    Text("Photos the guests retook. They're never printed, exported or shown to guests unless you reprint or share one.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var guestbookList: some View {
        Group {
            if messages.isEmpty {
                ContentUnavailableView("No messages yet. Guestbook Messages appear here.", systemImage: "video")
            } else {
                VStack(spacing: 0) {
                    ForEach(messages) { message in
                        Button { playing = message } label: {
                            HStack {
                                Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(SnapSpotBrand.flashCoral)
                                VStack(alignment: .leading) {
                                    Text(message.recordedAt.formatted(date: .abbreviated, time: .shortened))
                                    Text("\(Int(message.duration.rounded())) s").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("guestbookMessage")
                        if message.id != messages.last?.id { Divider() }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemGroupedBackground)))
            }
        }
    }

    /// Upload all: the booth can upload and the listed photos (Photos or Retaken) include one without a link.
    private var offersUploadAll: Bool {
        CompositeShareUpload(store: store).isOffered && !ShareUploadBatch.pending(composites).isEmpty
    }

    private func startUploadAll() {
        reprintNotice = nil
        let listed = composites
        Task {
            let summary = await uploadAll.run(listed, with: CompositeShareUpload(store: store))
            reprintNotice = summary.notice
        }
    }

    private func reprint(_ composite: Composite) {
        let copies = store.event.copiesPerSession
        env.printQueue.enqueue(store.reprintable(composite), copies: copies)
        reprintNotice = "Sent \(copies) \(copies == 1 ? "copy" : "copies") to the Print Queue."
    }
}

private struct MessagePlayerSheet: View {
    let message: GuestbookMessage
    let done: () -> Void
    /// One player for the sheet's lifetime (an inline AVPlayer was rebuilt on every redraw).
    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            Group {
                if FileManager.default.fileExists(atPath: message.fileURL.path) {
                    VideoPlayer(player: player)
                        .onAppear {
                            AudioRoute.useSpeaker()
                            let player = AVPlayer(url: message.fileURL)
                            self.player = player
                            player.play()
                        }
                        .onDisappear { player?.pause() }
                } else {
                    ContentUnavailableView("Message file unavailable", systemImage: "video.slash")
                }
            }
            .background(Color.black)
            .navigationTitle(message.recordedAt.formatted(date: .abbreviated, time: .shortened))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if FileManager.default.fileExists(atPath: message.fileURL.path) { ShareLink(item: message.fileURL) }
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done", action: done) }
                ToolbarItem(placement: .bottomBar) {
                    DeleteEverywhereButton(item: .message(message)) { done() }
                }
            }
        }
    }
}
