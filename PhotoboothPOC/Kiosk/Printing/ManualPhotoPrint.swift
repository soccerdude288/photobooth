import CoreGraphics
import Foundation
import ImageIO
import UIKit

/// Orientation of the crop frame in the manual photo print editor.
enum ManualPhotoOrientation: String, CaseIterable, Identifiable, Sendable {
    case portrait, landscape

    var id: Self { self }

    var toggled: Self { self == .portrait ? .landscape : .portrait }

    var displayName: String {
        switch self {
        case .portrait: return "Portrait"
        case .landscape: return "Landscape"
        }
    }

    /// Picks landscape for wider-than-tall photos and portrait otherwise.
    static func matching(_ imageSize: CGSize) -> Self {
        imageSize.width > imageSize.height ? .landscape : .portrait
    }

    /// The crop frame's aspect ratio (width / height) for `paperSize` in this orientation.
    func aspectRatio(for paperSize: PrintPaperSize) -> CGFloat {
        let portrait = paperSize.portraitAspect
        guard portrait > 0 else { return 2.0 / 3.0 }
        return self == .portrait ? portrait : 1.0 / portrait
    }

    /// Output pixel dimensions for `paperSize` in this orientation.
    func pixelSize(for paperSize: PrintPaperSize) -> CGSize {
        let portrait = paperSize.portraitPixelSize
        return self == .portrait ? portrait : CGSize(width: portrait.height, height: portrait.width)
    }
}

/// Pure, scale-invariant geometry shared by the interactive crop canvas and the CoreGraphics print
/// renderer, guaranteeing pixel-accurate WYSIWYG output across all screen and paper sizes.
enum ManualPhotoCropMath {
    static let maxScale: CGFloat = 6.0

    /// The size the crop frame occupies inside `container`, leaving `inset` around all edges so
    /// the dimmed overflow of the photo remains visible outside the frame.
    static func frameSize(in container: CGSize, paperSize: PrintPaperSize,
                          orientation: ManualPhotoOrientation, inset: CGFloat = 32) -> CGSize {
        let availW = max(1, container.width - inset * 2)
        let availH = max(1, container.height - inset * 2)
        let aspect = orientation.aspectRatio(for: paperSize)
        if availW / availH > aspect {
            return CGSize(width: availH * aspect, height: availH)
        } else {
            return CGSize(width: availW, height: availW / aspect)
        }
    }

    /// Scale relative to aspect-fill (`1.0`) at which the entire image fits inside `frameSize`
    /// without cropping. Always in `(0, 1]`; equals `1.0` when image and frame share aspect ratio.
    static func fitScale(imageSize: CGSize, frameSize: CGSize) -> CGFloat {
        guard imageSize.width > 0, imageSize.height > 0, frameSize.width > 0, frameSize.height > 0 else {
            return 1.0
        }
        let fillFactor = max(frameSize.width / imageSize.width, frameSize.height / imageSize.height)
        let fitFactor = min(frameSize.width / imageSize.width, frameSize.height / imageSize.height)
        guard fillFactor > 0 else { return 1.0 }
        return min(1.0, fitFactor / fillFactor)
    }

    /// Clamps `scale` between `fitScale` (whole photo visible inside frame) and `maxScale`.
    static func clampedScale(_ scale: CGFloat, imageSize: CGSize, frameSize: CGSize) -> CGFloat {
        let minScale = fitScale(imageSize: imageSize, frameSize: frameSize)
        return min(max(scale, minScale), maxScale)
    }

    /// Drawn size of the image for `scale` (where `1.0` fills `frameSize` edge-to-edge).
    static func drawnSize(imageSize: CGSize, frameSize: CGSize, scale: CGFloat) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0, frameSize.width > 0, frameSize.height > 0 else {
            return frameSize
        }
        let fillFactor = max(frameSize.width / imageSize.width, frameSize.height / imageSize.height)
        return CGSize(width: imageSize.width * fillFactor * scale,
                      height: imageSize.height * fillFactor * scale)
    }

    /// Clamps a frame-normalized offset (`translation / frameSize`) so that:
    /// - Along any axis where the image is larger than the frame, its edge never pulls inside the frame.
    /// - Along any axis where the image is smaller than the frame (Fit mode), it stays centered.
    static func clampedOffset(_ normalizedOffset: CGSize, imageSize: CGSize,
                              frameSize: CGSize, scale: CGFloat) -> CGSize {
        guard frameSize.width > 0, frameSize.height > 0 else { return .zero }
        let clampedS = clampedScale(scale, imageSize: imageSize, frameSize: frameSize)
        let size = drawnSize(imageSize: imageSize, frameSize: frameSize, scale: clampedS)
        let maxX = max(0, (size.width - frameSize.width) / 2) / frameSize.width
        let maxY = max(0, (size.height - frameSize.height) / 2) / frameSize.height
        return CGSize(
            width: min(max(normalizedOffset.width, -maxX), maxX),
            height: min(max(normalizedOffset.height, -maxY), maxY)
        )
    }

    /// The exact destination `CGRect` for drawing the image in top-left frame coordinates
    /// (`CGRect(origin: .zero, size: frameSize)`).
    static func imageRect(imageSize: CGSize, frameSize: CGSize,
                          scale: CGFloat, normalizedOffset: CGSize) -> CGRect {
        let clampedS = clampedScale(scale, imageSize: imageSize, frameSize: frameSize)
        let clampedOff = clampedOffset(normalizedOffset, imageSize: imageSize, frameSize: frameSize, scale: clampedS)
        let size = drawnSize(imageSize: imageSize, frameSize: frameSize, scale: clampedS)
        let centerX = frameSize.width / 2 + clampedOff.width * frameSize.width
        let centerY = frameSize.height / 2 + clampedOff.height * frameSize.height
        return CGRect(x: centerX - size.width / 2,
                      y: centerY - size.height / 2,
                      width: size.width,
                      height: size.height)
    }
}

/// Decodes, crops, saves and enqueues an Operator's manual photo print.
enum ManualPhotoPrint {
    static let layoutID = "manualPhotoPrint"
    static let folderName = "ManualPrints"
    /// Maximum pixel dimension when decoding imported photos (plenty for 300+ DPI up to 8×12, safe memory).
    static let maxDecodePixels = 4096

    enum Error: LocalizedError {
        case unreadableImage
        case renderFailed

        var errorDescription: String? {
            switch self {
            case .unreadableImage: return "Couldn't open that image. Choose a JPEG, PNG or HEIC photo."
            case .renderFailed: return "Couldn't prepare the photo for printing."
            }
        }
    }

    /// Decodes image bytes from Photos or Files into an upright (`imageOrientation == .up`),
    /// memory-bounded `UIImage`. Safe to call off the main actor.
    nonisolated static func normalizedImage(from data: Data, maxPixels: Int = maxDecodePixels) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
        }
        guard let fallback = UIImage(data: data) else { return nil }
        return flattenUpright(fallback)
    }

    /// Flattens any `UIImage` with non-`.up` orientation into an upright pixel bitmap.
    nonisolated static func flattenUpright(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up, image.scale == 1 { return image }
        let pixelSize = CGSize(width: max(1, (image.size.width * image.scale).rounded()),
                               height: max(1, (image.size.height * image.scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: pixelSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: pixelSize))
        }
    }

    /// Renders the exact cropped print JPEG matching `ManualPhotoCropMath.imageRect`.
    /// White background fills any exposed paper area when zoomed out to Fit.
    nonisolated static func renderJPEG(image: UIImage,
                                       paperSize: PrintPaperSize,
                                       orientation: ManualPhotoOrientation,
                                       scale: CGFloat,
                                       normalizedOffset: CGSize,
                                       quality: CGFloat = 0.92) -> Data? {
        let upright = flattenUpright(image)
        let targetSize = orientation.pixelSize(for: paperSize)
        guard targetSize.width > 0, targetSize.height > 0 else { return nil }
        let destRect = ManualPhotoCropMath.imageRect(
            imageSize: upright.size,
            frameSize: targetSize,
            scale: scale,
            normalizedOffset: normalizedOffset
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let rendered = UIGraphicsImageRenderer(size: targetSize, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: targetSize))
            ctx.cgContext.interpolationQuality = .high
            upright.draw(in: destRect)
        }
        return rendered.jpegData(compressionQuality: quality)
    }

    /// Saves the cropped JPEG under `<rootURL>/ManualPrints/` (so `PrintQueue` persists it inside
    /// the booth/sandbox root without touching the Event's Gallery), prunes old finished manual
    /// print files, and enqueues the Print.
    @MainActor
    @discardableResult
    static func saveAndEnqueue(jpeg: Data,
                               paperSize: PrintPaperSize,
                               copies: Int,
                               rootURL: URL,
                               printQueue: PrintQueue) throws -> Print {
        let folder = rootURL.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        pruneFinishedFiles(in: folder, printQueue: printQueue)

        let url = folder.appendingPathComponent("manual-\(UUID().uuidString.prefix(8)).jpg")
        try jpeg.write(to: url, options: .atomic)

        let label = "Manual print · \(paperSize.displayName)"
        let composite = Composite(layoutID: layoutID, layoutName: label, fileURL: url,
                                  isTest: false, paperSize: paperSize)
        return printQueue.enqueue(composite, copies: max(1, copies))
    }

    /// Removes older manual print JPEGs that are no longer referenced by any active item in the queue.
    @MainActor
    private static func pruneFinishedFiles(in folder: URL, printQueue: PrintQueue) {
        let activePaths = Set(printQueue.items.filter { $0.status != .done }.map { $0.composite.fileURL.standardizedFileURL.path })
        guard let contents = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for file in contents where !activePaths.contains(file.standardizedFileURL.path) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
