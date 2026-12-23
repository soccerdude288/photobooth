import SwiftUI

/// The booth's Gallery on the Remote: thumbnails newest first, paged as the Operator scrolls, with
/// a filter for Photos, GIFs and Guestbook Messages. A Composite or GIF opens full size with the
/// share sheet; a Guestbook Message stays at the iPad. Nothing is kept on the phone: the
/// thumbnails and any download go with this screen (`RemoteGallery.close()`).
struct RemoteGalleryView: View {
    let link: BoothLink
    /// `-screen remoteGalleryViewer`: open the first item straight away.
    var opensFirstItem = false

    @State private var gallery: RemoteGallery
    @State private var message: RemoteMediaItem?
    /// The item at the top of the grid, so a refresh keeps the Operator's place.
    @State private var place: UUID?
    @State private var askingPassword = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    init(link: BoothLink, source: any RemoteGallerySource, pageSize: Int, opensFirstItem: Bool = false) {
        self.link = link
        self.opensFirstItem = opensFirstItem
        _gallery = State(initialValue: RemoteGallery(source: source, pageSize: pageSize))
    }

    /// Changes when the booth counts a new Session, and when a Session ends (its Composite, GIF or
    /// Message is saved by then, while the count went up when it started).
    private var refreshKey: String? {
        link.snapshot.map { "\($0.sessionCount)-\($0.now.session != nil)" }
    }

    var body: some View {
        content
            .navigationTitle("Gallery")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                await gallery.start()
                if opensFirstItem, let first = gallery.visibleItems.first {
                    // After the push has finished: a sheet can't present during it.
                    try? await Task.sleep(for: .seconds(1))
                    gallery.open(first)
                }
            }
            .onDisappear { gallery.close() }
            .onChange(of: refreshKey) { _, _ in
                Task { await gallery.refresh() }
            }
            .sheet(item: viewerBinding) { _ in
                RemoteMediaViewer(gallery: gallery)
            }
            .sheet(item: $message) { item in
                RemoteMessageDetail(gallery: gallery, item: item, thumbnail: gallery.thumbnails[item.id]) { message = nil }
            }
            .safeAreaInset(edge: .bottom) {
                if gallery.viewer == nil, message == nil { RemoteGalleryOutcomeBanner(gallery: gallery) }
            }
            .sheet(isPresented: $askingPassword) {
                RemoteUnlockSheet(gallery: gallery, eventName: link.snapshot?.eventName) { askingPassword = false }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch gallery.phase {
        case .loading:
            ProgressView("Loading the Gallery…")
                .accessibilityIdentifier("remoteGalleryLoading")
        case .noAnswer:
            ContentUnavailableView {
                Label(BoothLink.Problem.noAnswer.title, systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check the booth's app is open and this phone is on its Wi-Fi.")
            } actions: {
                Button("Try again") { Task { await gallery.start() } }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("remoteGalleryRetry")
            }
        case .locked:
            ContentUnavailableView {
                Label("This Event is locked", systemImage: "lock.fill")
            } description: {
                Text("Its photos stay encrypted on the booth until the Event is unlocked. Unlocking here lasts until the Gallery goes unused for 15 minutes or this phone disconnects.")
            } actions: {
                Button("Unlock…") { askingPassword = true }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("remoteGalleryUnlock")
                Button("Refresh") { Task { await gallery.start() } }
                    .accessibilityIdentifier("remoteGalleryRetry")
            }
            // Contain, so the buttons keep their own identifiers.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("remoteGalleryLocked")
        case .loaded:
            grid
        }
    }

    private var grid: some View {
        let visible = gallery.visibleItems
        return ScrollViewReader { proxy in
            ScrollView {
                // About three across on a phone; bigger squares on an iPad running the Remote.
                let minimum: CGFloat = sizeClass == .regular ? 150 : 104
                // Lazy, so the footer appears (and asks for the next page) only when scrolled to.
                LazyVStack(spacing: 0) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum, maximum: 240), spacing: 3)], spacing: 3) {
                    ForEach(visible) { item in
                        Button { open(item) } label: {
                            RemoteGalleryCell(item: item, thumbnail: gallery.thumbnails[item.id],
                                              missing: gallery.missingThumbnails.contains(item.id))
                        }
                        .buttonStyle(.plain)
                        .task(id: item.id) { await gallery.loadThumbnail(item.id) }
                        .accessibilityIdentifier("remoteGalleryItem")
                        .accessibilityLabel(Self.label(item))
                        .accessibilityValue(item.kind.rawValue)
                    }
                }
                .scrollTargetLayout()
                footer(visibleCount: visible.count)
                }
            }
            .scrollPosition(id: $place, anchor: .top)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("remoteGalleryGrid")
            .accessibilityValue("loaded \(gallery.items.count) of \(gallery.total)")
            .safeAreaInset(edge: .top, spacing: 0) {
                Picker("Show", selection: $gallery.filter) {
                    ForEach(RemoteGallery.Filter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
                .accessibilityIdentifier("remoteGalleryFilter")
            }
            .onChange(of: gallery.items.map(\.id)) { old, new in
                // New Sessions land above: keep the item the Operator was looking at in place.
                guard let place, old.first != new.first, new.contains(place) else { return }
                proxy.scrollTo(place, anchor: .top)
            }
        }
    }

    @ViewBuilder
    private func footer(visibleCount: Int) -> some View {
        if gallery.hasMore {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 64)
                // Runs again after each page while it stays in view (a filter can leave few items).
                .task(id: gallery.pagesLoaded) { await gallery.loadNextPageWhileShown() }
                .accessibilityIdentifier("remoteGalleryMore")
        } else if visibleCount == 0 {
            ContentUnavailableView(gallery.filter == .all ? "Nothing in the Gallery yet" : "No \(gallery.filter.title) yet",
                                   systemImage: "photo.on.rectangle.angled")
                .padding(.top, 60)
        } else {
            Text(gallery.total == 1 ? "1 item" : "\(gallery.total) items")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 64)
        }
    }

    private func open(_ item: RemoteMediaItem) {
        // The last Reprint's or Delete's answer belongs to the item it was for.
        gallery.clearOutcome()
        if item.canFetchFullSize { gallery.open(item) } else { message = item }
    }

    private var viewerBinding: Binding<RemoteMediaItem?> {
        Binding(get: { gallery.viewer?.item }, set: { if $0 == nil { gallery.closeViewer() } })
    }

    static func title(_ item: RemoteMediaItem) -> String {
        switch item.kind {
        case .composite: return item.layoutName ?? "Photo"
        case .gif: return "GIF"
        case .message: return "Guestbook Message"
        }
    }

    static func label(_ item: RemoteMediaItem) -> String {
        "\(title(item)), \(item.createdAt.formatted(date: .abbreviated, time: .shortened))"
    }
}

/// One square in the grid: the thumbnail cropped to fill, with a GIF, Message or QR code badge.
private struct RemoteGalleryCell: View {
    let item: RemoteMediaItem
    let thumbnail: UIImage?
    let missing: Bool

    var body: some View {
        Color(white: 0.14)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                } else if missing {
                    Image(systemName: item.kind == .message ? "video" : "photo")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) { badge }
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var badge: some View {
        switch item.kind {
        case .composite:
            // Review uploaded it for a QR code: the viewer's QR code page has its link.
            if item.shareURL != nil {
                Image(systemName: "qrcode")
                    .font(.caption2.weight(.semibold))
                    .padding(5)
                    .background(.black.opacity(0.6), in: Circle())
                    .foregroundStyle(.white)
                    .padding(6)
                    .accessibilityLabel("Has a QR code")
            }
        case .gif:
            Text("GIF")
                .font(.caption2.weight(.heavy))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.black.opacity(0.6), in: Capsule())
                .foregroundStyle(.white)
                .padding(6)
        case .message:
            Image(systemName: "video.fill")
                .font(.caption2)
                .padding(5)
                .background(.black.opacity(0.6), in: Circle())
                .foregroundStyle(.white)
                .padding(6)
        }
    }
}

/// A Composite or GIF full size: a progress ring while it downloads, then the image and Share.
/// Closing it deletes the downloaded file.
private struct RemoteMediaViewer: View {
    let gallery: RemoteGallery

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let viewer = gallery.viewer {
                    content(viewer)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("remoteMediaViewer")
            .navigationTitle(gallery.viewer.map { RemoteGalleryView.title($0.item) } ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { gallery.closeViewer() }
                        .accessibilityIdentifier("remoteViewerDone")
                }
                ToolbarItem(placement: .primaryAction) {
                    if let download = gallery.viewer?.download {
                        // The file itself: AirDrop, Save Image and Save to Files; a GIF stays animated.
                        ShareLink(item: download.url) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                        .accessibilityIdentifier("remoteShare")
                    }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    if let item = gallery.viewer?.item {
                        RemoteGalleryActions(gallery: gallery, item: item)
                    }
                }
            }
            .toolbarBackground(.visible, for: .bottomBar)
            .safeAreaInset(edge: .bottom) { RemoteGalleryOutcomeBanner(gallery: gallery) }
            // Get QR code's page, once the booth uploaded it (a toolbar item's own destination is unreliable).
            .navigationDestination(isPresented: Binding(get: { gallery.showsQRCode }, set: { gallery.showsQRCode = $0 })) {
                if let item = gallery.viewer?.item, let url = item.shareURL {
                    RemoteShareLinkView(url: url, title: RemoteGalleryView.title(item))
                }
            }
        }
        .preferredColorScheme(.dark)
        .onDisappear { gallery.closeViewer() }
    }

    @ViewBuilder
    private func content(_ viewer: RemoteGallery.Viewer) -> some View {
        if let error = viewer.error {
            ContentUnavailableView(error, systemImage: "exclamationmark.triangle")
                .accessibilityIdentifier("remoteViewerError")
        } else if let download = viewer.download {
            Group {
                if viewer.item.kind == .gif {
                    AnimatedGif(url: download.url, maxPixel: 1600)
                } else if let image = viewer.image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    ContentUnavailableView("This photo can't be shown", systemImage: "photo")
                }
            }
            .padding(8)
            .accessibilityElement()
            .accessibilityLabel(RemoteGalleryView.label(viewer.item))
            .accessibilityIdentifier("remoteViewerImage")
        } else {
            RemoteProgressRing(fraction: viewer.fraction)
        }
    }
}

/// How much of the full-size file has arrived.
private struct RemoteProgressRing: View {
    let fraction: Double

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().stroke(.white.opacity(0.18), lineWidth: 6)
                Circle()
                    .trim(from: 0, to: max(fraction, 0.02))
                    .stroke(.white, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.2), value: fraction)
            }
            .frame(width: 64, height: 64)
            Text("Getting it from the booth…")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.8))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Downloading")
        .accessibilityValue("\(Int(fraction * 100)) percent")
        .accessibilityIdentifier("remoteViewerProgress")
    }
}

/// A Guestbook Message: its poster frame and where to get it. No full size, save or share (v1).
private struct RemoteMessageDetail: View {
    let gallery: RemoteGallery
    let item: RemoteMediaItem
    let thumbnail: UIImage?
    let done: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Color(white: 0.14)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        if let thumbnail {
                            Image(uiImage: thumbnail).resizable().scaledToFill()
                        } else {
                            Image(systemName: "video").font(.largeTitle).foregroundStyle(.secondary)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(spacing: 6) {
                    Text(RemoteRefusal.noFullSize.message)
                        .font(.title3.weight(.semibold))
                        .accessibilityIdentifier("remoteMessageAtTheIPad")
                    Text("Guestbook Messages are too big to send over the booth's Wi-Fi. Save or share this one from the Gallery on the iPad.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("remoteMessageDetail")
            .navigationTitle(item.createdAt.formatted(date: .abbreviated, time: .shortened))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: done).accessibilityIdentifier("remoteMessageDone")
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    RemoteGalleryActions(gallery: gallery, item: item, onDeleted: done)
                }
            }
            .safeAreaInset(edge: .bottom) { RemoteGalleryOutcomeBanner(gallery: gallery) }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }
}
