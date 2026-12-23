import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The size an Event keeps its Original Shots at. The Main Camera's memory card keeps every Shot
/// at full size whatever this is.
enum OriginalsSize: String, Codable, CaseIterable, Hashable, Sendable {
    /// The camera's file untouched (A7 III 6000×4000, about 6 MB).
    case full
    /// About 3000 px on the long edge, about 1.5–2.5 MB.
    case large
    /// About 1800 px on the long edge, about 0.5–1 MB.
    case print

    /// Long edge reduced sizes are scaled down to; nil keeps the camera's file.
    var longEdge: Int? {
        switch self {
        case .full: return nil
        case .large: return 3000
        case .print: return 1800
        }
    }

    var displayName: String {
        switch self {
        case .full: return "Full"
        case .large: return "Large"
        case .print: return "Print"
        }
    }

    /// What it means and costs, for Event setup.
    var explanation: String {
        switch self {
        case .full: return "Full: the camera's own file, about 6 MB a photo."
        case .large: return "Large: about 2 MB a photo, sharp to 8×10."
        case .print: return "Print: about 1 MB a photo, sharp to 4×6."
        }
    }

    /// JPEG quality for reduced sizes.
    static let jpegQuality = 0.9

    /// `jpeg` at this size. Full returns it as it is, and so does a reduced size when the photo is
    /// already no bigger. Reduced copies keep the camera's metadata, its EXIF orientation included.
    func encode(_ jpeg: Data) throws -> Data {
        guard let longEdge else { return jpeg }
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw OriginalShotError.unreadable }
        if max(width, height) <= longEdge { return jpeg }
        // Always from the full image: a camera JPEG's embedded preview is far smaller than Large.
        // Not transformed, so the orientation tag copied below still applies.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: false,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw OriginalShotError.unreadable }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw OriginalShotError.unreadable
        }
        var metadata = properties
        metadata[kCGImagePropertyPixelWidth] = nil
        metadata[kCGImagePropertyPixelHeight] = nil
        metadata[kCGImageDestinationLossyCompressionQuality] = Self.jpegQuality
        CGImageDestinationAddImage(destination, image, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw OriginalShotError.unreadable }
        return output as Data
    }
}

enum OriginalShotError: LocalizedError {
    case unreadable

    var errorDescription: String? { "The Shot isn't a JPEG the booth can read." }
}

/// A Shot kept with its Session after the Composite is made, at the Event's `originalsSize`.
/// Stored as `Originals/<compositeID>/<id>.jpg` + `<id>.json` in the Event's folder, or one
/// `<id>.sealed` for a Protected Event (`EventStore.saveOriginals`).
struct OriginalShot: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    /// The Composite this Shot went into.
    let compositeID: UUID
    /// 1-based place in the Session's Shots.
    let position: Int
    let takenAt: Date
    /// The Main Camera's file for this Shot on its memory card; nil for the Fallback Camera.
    let cardFilename: String?
    let size: OriginalsSize
    /// The JPEG on disk; `EventStore` rebases it onto the folder it loaded it from.
    var fileURL: URL
    /// The Shot's focus for smart crop, as its Session used it (`Shot.focus`), so a collage crops it
    /// the same way. Nil for a Shot without one and for Original Shots saved before smart crop.
    var focus: NormalisedRect?

    init(id: UUID = UUID(), compositeID: UUID, position: Int, takenAt: Date, cardFilename: String?,
         size: OriginalsSize, fileURL: URL, focus: NormalisedRect? = nil) {
        self.id = id
        self.compositeID = compositeID
        self.position = position
        self.takenAt = takenAt
        self.cardFilename = cardFilename
        self.size = size
        self.fileURL = fileURL
        self.focus = focus
    }

    /// The folder under an Event's folder that holds one Composite's Original Shots.
    static func folder(for compositeID: UUID) -> String { "Originals/\(compositeID.uuidString)" }
}
