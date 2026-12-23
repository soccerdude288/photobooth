import ImageIO
import SwiftUI

/// A queued Print's Composite for the Operator's Print Queue: decoded off the main thread at the size
/// shown. A Protected Event's sealed Composite is read through its in-memory or unlocked copy, as the
/// printer reads it (`PrintImage`); while the Event is locked it shows as locked.
enum PrintQueuePicture: Equatable {
    case loading, image(UIImage), locked, missing

    nonisolated static func load(_ url: URL, maxPixel: Int) async -> PrintQueuePicture {
        await Task.detached(priority: .utility) { () -> PrintQueuePicture in
            let file: CGImageSource?
            if url.pathExtension == SealedFile.fileExtension {
                guard let data = try? SealedMediaCache.shared.plaintext(for: url) else { return .locked }
                file = CGImageSourceCreateWithData(data as CFData, nil)
            } else {
                file = CGImageSourceCreateWithURL(url as CFURL, nil)
            }
            guard let file, let image = CGImageSourceCreateThumbnailAtIndex(file, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ] as CFDictionary) else { return .missing }
            return .image(UIImage(cgImage: image))
        }.value
    }

    /// "loading", "image", "locked" or "missing", for UI tests.
    var value: String {
        switch self {
        case .loading: "loading"
        case .image: "image"
        case .locked: "locked"
        case .missing: "missing"
        }
    }
}

/// The small picture at the start of a Print's row. Tapping the row's picture opens `PrintQueuePreviewSheet`.
struct PrintQueueThumbnail: View {
    let composite: Composite
    static let side: CGFloat = 56
    @State private var picture: PrintQueuePicture = .loading

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15))
            switch picture {
            case .loading: ProgressView()
            case .image(let image): Image(uiImage: image).resizable().scaledToFit()
            case .locked: Image(systemName: "lock.fill").foregroundStyle(.secondary)
            case .missing: Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityElement()
        .accessibilityLabel("Preview the Print")
        .accessibilityValue(picture.value)
        .accessibilityIdentifier("printQueueThumbnail")
        .task(id: composite.fileURL) { picture = await PrintQueuePicture.load(composite.fileURL, maxPixel: 168) }
    }
}

/// A large look at the Composite a queued Print will put on paper, with its Cancel and Retry.
struct PrintQueuePreviewSheet: View {
    let print: Print
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var picture: PrintQueuePicture = .loading

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Group {
                    switch picture {
                    case .loading: ProgressView()
                    case .image(let image):
                        Image(uiImage: image).resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .shadow(radius: 6)
                    case .locked:
                        ContentUnavailableView("Locked", systemImage: "lock.fill",
                                               description: Text("Unlock the Event to see the photo."))
                    case .missing:
                        ContentUnavailableView("No preview", systemImage: "photo",
                                               description: Text("The photo's file can't be read."))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityValue(picture.value)
                .accessibilityIdentifier("printQueuePreviewImage")
                VStack(spacing: 4) {
                    Text("\(print.composite.layoutName) · \(print.copies) \(print.copies == 1 ? "copy" : "copies")\(print.composite.isTest ? " · Test" : "")")
                        .font(.headline)
                    Text("\(status) · \(print.createdAt.formatted(date: .omitted, time: .shortened))")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    if case .failed = current?.status {
                        Button("Retry") { env.printQueue.retry(print.id); dismiss() }
                            .buttonStyle(.bordered)
                            .disabled(!env.printQueue.canRetry(print.id))
                    }
                    if current != nil, current?.status != .printing {
                        Button("Cancel Print", role: .destructive) { env.printQueue.cancel(print.id); dismiss() }
                            .buttonStyle(.bordered)
                            .disabled(!env.printQueue.canCancel(print.id))
                            .accessibilityIdentifier("printQueuePreviewCancel")
                    }
                }
                .controlSize(.large)
            }
            .padding(24)
            .navigationTitle("Print preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("closePrintQueuePreview")
                }
            }
        }
        .accessibilityIdentifier("screen.PrintQueuePreview")
        .task(id: print.composite.fileURL) { picture = await PrintQueuePicture.load(print.composite.fileURL, maxPixel: 1800) }
    }

    /// The Print as the queue holds it now; nil once it has printed or been cancelled.
    private var current: Print? { env.printQueue.items.first { $0.id == print.id && $0.status != .done } }

    private var status: String {
        guard let current else { return "No longer in the queue" }
        return current.status.operatorText(sentToPrinter: env.printQueue.hasAcceptedJob(current.id))
    }
}
