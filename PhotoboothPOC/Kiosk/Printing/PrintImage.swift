import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The sheet every printer gets: the Composite as a portrait JPEG (1200×1800 for standard 4×6 at
/// 300 dpi, or the chosen `PrintPaperSize`'s portrait pixels for a manual photo Print), landscape
/// images turned a quarter. Neither IPP's `orientation-requested` nor AirPrint's orientation applies
/// to print-ready images, so the booth turns them itself.
enum PrintImage {
    /// Default 4×6 portrait sheet at 300 dpi.
    nonisolated static let defaultSheetSize = CGSize(width: 1200, height: 1800)

    /// - Parameter targetSize: portrait output pixel size (defaults to 1200×1800).
    /// - Parameter adjust: changes the portrait sheet before it's encoded (the dead-zone workaround).
    nonisolated static func portraitJPEG(at url: URL,
                                         targetSize: CGSize = defaultSheetSize,
                                         adjust: (@Sendable (CGImage) -> CGImage)? = nil) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            // A Protected Event's Composite is sealed: read it through its in-memory or unlocked copy.
            let source = url.pathExtension == SealedFile.fileExtension
                ? CGImageSourceCreateWithData(try SealedMediaCache.shared.plaintext(for: url) as CFData, nil)
                : CGImageSourceCreateWithURL(url as CFURL, nil)
            guard let source,
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let portrait = portraitSheet(image, targetSize: targetSize) else {
                throw IPPError.malformedResponse
            }
            let rendered = adjust?(portrait) ?? portrait
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw IPPError.malformedResponse
            }
            CGImageDestinationAddImage(destination, rendered, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw IPPError.malformedResponse }
            return output as Data
        }.value
    }

    /// The Composite on a portrait sheet of `targetSize` (short × long pixels), a landscape one turned a quarter.
    nonisolated static func portraitSheet(_ image: CGImage, targetSize: CGSize = defaultSheetSize) -> CGImage? {
        let shortSide = max(1, Int(min(targetSize.width, targetSize.height).rounded()))
        let longSide = max(shortSide, Int(max(targetSize.width, targetSize.height).rounded()))
        guard let color = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: shortSide, height: longSide, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: color,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        if image.width > image.height {
            context.translateBy(x: CGFloat(shortSide), y: 0)
            context.rotate(by: .pi / 2)
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(longSide), height: CGFloat(shortSide)))
        } else {
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(shortSide), height: CGFloat(longSide)))
        }
        return context.makeImage()
    }
}

extension PrintImage {
    /// The sheet a printer is sent for a Composite: `portraitJPEG`, fitted around the print head's dead band
    /// when that workaround is on (`PrintDeadZone`) for 4×6 sheets. The calibration sheet always prints whole.
    @MainActor
    static func sheetJPEG(for composite: Composite, deadZone store: PrintDeadZoneStore = .shared) async throws -> Data {
        let targetSize = composite.paperSize?.portraitPixelSize ?? defaultSheetSize
        let zone = store.zone
        let isDefault4x6 = targetSize == defaultSheetSize
        guard zone.isEnabled, isDefault4x6, composite.layoutID != DeadZoneCalibration.layoutID else {
            return try await portraitJPEG(at: composite.fileURL, targetSize: targetSize)
        }
        let sheet = DeadZoneSheet(zone: zone, kind: PrintSheetKind(composite), layout: store.layoutLookup(composite.layoutID))
        return try await portraitJPEG(at: composite.fileURL, targetSize: targetSize) { sheet.apply(to: $0) }
    }
}
