import SwiftUI
import UIKit

/// The Event's saved GIFs as a grid of looping thumbnails; tap one for a larger view to share.
struct SavedGifGrid: View {
    let gifs: [Gif]
    let emptyMessage: String

    @State private var selected: Gif?

    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 16)]

    var body: some View {
        Group {
            if gifs.isEmpty {
                ContentUnavailableView(emptyMessage, systemImage: "livephoto")
            } else {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(gifs) { gif in
                        Button { selected = gif } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                AnimatedGif(url: gif.fileURL, maxPixel: 480)
                                    .frame(height: 180)
                                    .frame(maxWidth: .infinity)
                                    .background(Color.black)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                Text(gif.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                Text(gif.style == .boomerang ? "Boomerang" : "Stop-motion")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("savedGif")
                    }
                }
            }
        }
        .sheet(item: $selected) { gif in
            NavigationStack {
                AnimatedGif(url: gif.fileURL, maxPixel: 1600)
                    .padding(24)
                    .background(Color.black)
                    .navigationTitle(gif.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { ShareLink(item: gif.fileURL) }
                        ToolbarItem(placement: .bottomBar) {
                            DeleteEverywhereButton(item: .gif(gif)) { selected = nil }
                        }
                        ToolbarItem(placement: .topBarTrailing) { Button("Done") { selected = nil } }
                    }
            }
        }
        .operatorIdleHold(selected != nil)
    }
}

/// A GIF that loops, decoded off the main thread at no more than `maxPixel`.
struct AnimatedGif: UIViewRepresentable {
    let url: URL
    let maxPixel: Int

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.accessibilityLabel = "Saved GIF"
        load(into: view)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {}

    private func load(into view: UIImageView) {
        let url = url, maxPixel = maxPixel
        Task.detached(priority: .utility) {
            let frames = GifReader.frames(of: url, maxPixel: maxPixel)
            guard !frames.isEmpty else { return }
            let images = frames.map { UIImage(cgImage: $0.image) }
            let duration = max(frames.reduce(0) { $0 + $1.delay }, 0.1)
            let animated = UIImage.animatedImage(with: images, duration: duration)
            await MainActor.run { view.image = animated }
        }
    }
}
