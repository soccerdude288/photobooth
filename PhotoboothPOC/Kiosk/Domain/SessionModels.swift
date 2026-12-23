import Foundation
import UIKit

enum PhotoStyle: String, Codable, Sendable { case single, collage, strip }
enum GifStyle: String, Codable, Sendable { case stopMotion, boomerang }

struct Gif: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let createdAt: Date
    let style: GifStyle
    var fileURL: URL
    let isTest: Bool

    init(id: UUID = UUID(), createdAt: Date = Date(), style: GifStyle, fileURL: URL, isTest: Bool = false) {
        self.id = id
        self.createdAt = createdAt
        self.style = style
        self.fileURL = fileURL
        self.isTest = isTest
    }
}

/// A single photo the Main Camera took during a Photo Session. Never mirrored.
struct Shot: Identifiable, Sendable {
    let id: UUID
    /// JPEG as delivered by the camera (6000×4000, 3:2 landscape on the A7 III).
    let imageData: Data
    let takenAt: Date
    /// The file the Main Camera saved on its memory card ("DSC02860.JPG"), from the Shot's
    /// ObjectInfo. Nil for the Fallback Camera and fakes.
    let cardFilename: String?
    /// What matters in the Shot when it is cropped to fit a slot (`ShotFocus`), worked out after it
    /// arrives; nil until then, or when saliency found nothing, and the Shot is centre-cropped.
    var focus: NormalisedRect?

    init(id: UUID = UUID(), imageData: Data, takenAt: Date = Date(), cardFilename: String? = nil, focus: NormalisedRect? = nil) {
        self.id = id
        self.imageData = imageData
        self.takenAt = takenAt
        self.cardFilename = cardFilename
        self.focus = focus
    }

    /// Decodes the JPEG (full size; decode once and keep it if you need it repeatedly).
    var image: UIImage? { UIImage(data: imageData) }
}

/// The finished image for one Photo Session: Shots in the Layout with the Overlay on top.
/// Stored as a JPEG at the Layout's canvas size in the Event's Composites folder.
struct Composite: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let createdAt: Date
    /// The Layout it was made with. The Layout may since have been deleted, so its name is kept too.
    let layoutID: String
    let layoutName: String
    /// The JPEG on disk. Absolute paths go stale when the app container moves, so `EventStore`
    /// rebases this onto the folder it loaded the Composite from.
    var fileURL: URL
    /// Made by a Test Session: kept out of the gallery and export.
    let isTest: Bool
    /// A collage's sources: the Composites whose Original Shots it was made from, each once, in
    /// slot order (`CollageBuilder`). Empty for a Session's own Composite.
    let sourceCompositeIDs: [UUID]
    /// A Retaken Composite: the guests chose Retake on Review, so it is kept for the Operator only. It is
    /// never printed by the Session, and stays out of the export, the Party Reel, guest screens and the
    /// Remote; the Gallery shows it under its Retaken filter (`EventStore.composites(includingRetaken:)`).
    var retaken: Bool
    /// Its share page on the share site, once Review uploaded it for a QR code (`ReviewQRCodeView`);
    /// nil otherwise. The Remote's Gallery shows it as a QR code and a link to share.
    var shareURL: URL?
    /// Explicit physical paper size for a manual photo Print (`ManualPhotoPrint`). Nil for regular
    /// booth Composites, which always print on the booth's default 4×6 sheet.
    var paperSize: PrintPaperSize?

    init(id: UUID = UUID(), createdAt: Date = Date(), layoutID: String, layoutName: String, fileURL: URL, isTest: Bool = false,
         sourceCompositeIDs: [UUID] = [], retaken: Bool = false, shareURL: URL? = nil, paperSize: PrintPaperSize? = nil) {
        self.id = id
        self.createdAt = createdAt
        self.layoutID = layoutID
        self.layoutName = layoutName
        self.fileURL = fileURL
        self.isTest = isTest
        self.sourceCompositeIDs = sourceCompositeIDs
        self.retaken = retaken
        self.shareURL = shareURL
        self.paperSize = paperSize
    }

    init(id: UUID = UUID(), createdAt: Date = Date(), layoutPreset: LayoutPreset, fileURL: URL, isTest: Bool = false) {
        self.init(id: id, createdAt: createdAt, layoutID: layoutPreset.rawValue, layoutName: layoutPreset.displayName,
                  fileURL: fileURL, isTest: isTest)
    }

    // Composites saved before the Layout library kept only `layoutPreset`.
    // Composites saved before collages have no `sourceCompositeIDs`, and before retake-keeps-composite no `retaken`.
    // And before review-qr-code no `shareURL`; before manual photo printing no `paperSize`.
    private enum CodingKeys: String, CodingKey { case id, createdAt, layoutID, layoutName, layoutPreset, fileURL, isTest, sourceCompositeIDs, retaken, shareURL, paperSize }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        let legacy = try c.decodeIfPresent(String.self, forKey: .layoutPreset)
        layoutID = try c.decodeIfPresent(String.self, forKey: .layoutID) ?? legacy ?? BuiltInLayouts.defaultCollageID
        layoutName = try c.decodeIfPresent(String.self, forKey: .layoutName)
            ?? BuiltInLayouts.layout(id: layoutID)?.name ?? "Layout"
        fileURL = try c.decode(URL.self, forKey: .fileURL)
        isTest = try c.decode(Bool.self, forKey: .isTest)
        sourceCompositeIDs = try c.decodeIfPresent([UUID].self, forKey: .sourceCompositeIDs) ?? []
        retaken = try c.decodeIfPresent(Bool.self, forKey: .retaken) ?? false
        shareURL = try? c.decodeIfPresent(URL.self, forKey: .shareURL)
        paperSize = try? c.decodeIfPresent(PrintPaperSize.self, forKey: .paperSize)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(layoutID, forKey: .layoutID)
        try c.encode(layoutName, forKey: .layoutName)
        try c.encode(fileURL, forKey: .fileURL)
        try c.encode(isTest, forKey: .isTest)
        try c.encode(sourceCompositeIDs, forKey: .sourceCompositeIDs)
        try c.encode(retaken, forKey: .retaken)
        try c.encodeIfPresent(shareURL, forKey: .shareURL)
        try c.encodeIfPresent(paperSize, forKey: .paperSize)
    }

    /// Loads the JPEG from disk.
    func loadImage() -> UIImage? { UIImage(contentsOfFile: fileURL.path) }
}

/// One job in the Print Queue: `copies` paper copies of a Composite.
struct Print: Identifiable, Codable, Hashable, Sendable {
    enum Status: Codable, Hashable, Sendable {
        case waiting
        case printing
        /// Operator-facing reason (never shown to guests).
        case failed(reason: String)
        case done
    }

    let id: UUID
    let composite: Composite
    var copies: Int
    var status: Status
    let createdAt: Date

    init(id: UUID = UUID(), composite: Composite, copies: Int, status: Status = .waiting, createdAt: Date = Date()) {
        self.id = id
        self.composite = composite
        self.copies = copies
        self.status = status
        self.createdAt = createdAt
    }
}

/// The video clip (up to about 30 s, 1080p landscape) recorded in a Guestbook Session. Never printed.
struct GuestbookMessage: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    /// The movie file. `EventStore.importGuestbookMessage` moves it into the Event's folder.
    var fileURL: URL
    /// Length in seconds.
    let duration: TimeInterval
    let recordedAt: Date
    var isTest: Bool

    init(id: UUID = UUID(), fileURL: URL, duration: TimeInterval, recordedAt: Date = Date(), isTest: Bool = false) {
        self.id = id
        self.fileURL = fileURL
        self.duration = duration
        self.recordedAt = recordedAt
        self.isTest = isTest
    }
}

/// Errors the kiosk's devices and flow throw. Never shown to guests.
enum KioskError: Error, Equatable, LocalizedError {
    case cameraUnavailable
    case shotFailed(String)
    case printerUnavailable(PrinterStatus)
    case recorderUnavailable
    case notRecording
    case notImplemented(String)

    var errorDescription: String? {
        switch self {
        case .cameraUnavailable: return "The Main Camera isn't connected."
        case .shotFailed(let why): return "The Shot failed: \(why)"
        case .printerUnavailable(let status): return "The printer can't print (\(status.displayName))."
        case .recorderUnavailable: return "The Capture Card isn't available for recording."
        case .notRecording: return "Nothing is being recorded."
        case .notImplemented(let what): return "\(what) isn't implemented yet."
        }
    }
}
