import Foundation

// QR codes from the Gallery, after the fact: the Operator uploads a saved
// Composite Review didn't, from the iPad Gallery or the Remote's, and it keeps its share page like
// Review's upload does (`EventStore.recordShareURL`).

/// Uploads one saved Composite to the share site and keeps its link. The booth's own token and
/// uploader (`QRShareServices`); the Remote only asks the booth to run it.
@MainActor
struct CompositeShareUpload {
    enum Failure: Error, Equatable, Sendable {
        /// A Protected Event: nothing it makes leaves the device.
        case protectedEvent
        /// No share site or upload token on this device (Device & tools → QR code sharing).
        case notSetUp
        /// The Composite's file isn't there (deleted meanwhile, or not one of this Event's).
        case notFound
        case upload(PhotoUploadError)
        /// Uploaded, but the link couldn't be written into the Composite's metadata.
        case notKept

        /// For the Operator (iPad Gallery, the Remote's refusal); never shown to guests.
        var operatorMessage: String {
            switch self {
            case .protectedEvent: return "A Protected Event's photos never leave the booth."
            case .notSetUp: return "Set up QR code sharing in Device & tools first."
            case .notFound: return "This photo isn't on the booth any more."
            case .upload(.unreachable): return "Couldn't reach the share site. Check the booth is online."
            case .upload(let error): return error.operatorMessage
            case .notKept: return "Uploaded, but the link couldn't be saved with the photo. Try again."
            }
        }
    }

    /// Whether the Gallery offers Get QR code: the share site set up and an Event that isn't Protected,
    /// whether or not the Event shows a QR code on Review.
    static func offers(event: Event, isSetUp: Bool) -> Bool { isSetUp && !event.isProtected }

    let store: EventStore
    var uploader: any PhotoUploading = QRShareServices.uploader
    var isSetUp: () -> Bool = { QRShareServices.isSetUp }

    var isOffered: Bool { Self.offers(event: store.event, isSetUp: isSetUp()) }

    /// Uploads `composite`'s JPEG (as saved, not re-encoded) and returns it with its `shareURL`. A
    /// Composite that already has one is returned as is: nothing is uploaded twice.
    func upload(_ composite: Composite) async throws(Failure) -> Composite {
        if composite.shareURL != nil { return composite }
        guard !store.event.isProtected else { throw .protectedEvent }
        guard isSetUp() else { throw .notSetUp }
        let file = composite.fileURL
        let jpeg = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: file) }.value
        guard let jpeg, !jpeg.isEmpty else { throw .notFound }
        let link: PhotoUpload
        do { link = try await uploader.upload(jpeg: jpeg) } catch { throw .upload(error) }
        // The Event may have changed while it uploaded: the link then stays only on the site.
        let kept: Composite?
        do { kept = try store.recordShareURL(link.url, for: composite) } catch { throw .notKept }
        guard let kept else { throw .notFound }
        return kept
    }
}

/// The iPad Gallery's Upload all: every listed Composite without a link, one at a time, past failures,
/// until done or stopped.
@MainActor
@Observable
final class ShareUploadBatch {
    struct Summary: Equatable {
        var uploaded = 0
        var failed = 0
        /// Why the last failure happened, for the Gallery's notice.
        var lastFailure: CompositeShareUpload.Failure?
        var stopped = false

        var notice: String {
            var parts: [String] = []
            if uploaded > 0 { parts.append("Uploaded \(uploaded) \(uploaded == 1 ? "photo" : "photos")") }
            if failed > 0 { parts.append("\(failed) couldn't upload") }
            if parts.isEmpty { parts.append(stopped ? "Stopped before any photo uploaded" : "Nothing to upload") }
            var text = parts.joined(separator: ", ") + (stopped && uploaded + failed > 0 ? " before you stopped." : ".")
            if failed > 0, let lastFailure { text += " " + lastFailure.operatorMessage }
            return text
        }
    }

    /// The Composites `run` will upload: listed, without a link.
    static func pending(_ composites: [Composite]) -> [Composite] { composites.filter { $0.shareURL == nil } }

    private(set) var isRunning = false
    private(set) var done = 0
    private(set) var total = 0
    private(set) var summary: Summary?
    private var stopRequested = false

    var progressText: String { "Uploading \(min(done + 1, total)) of \(total)…" }

    func stop() { if isRunning { stopRequested = true } }

    func clearSummary() { summary = nil }

    /// Uploads each of `composites` that has no link yet. Returns the summary, also kept in `summary`.
    @discardableResult
    func run(_ composites: [Composite], with upload: CompositeShareUpload) async -> Summary {
        guard !isRunning else { return summary ?? Summary() }
        let pending = Self.pending(composites)
        isRunning = true
        stopRequested = false
        summary = nil
        done = 0
        total = pending.count
        var result = Summary()
        for composite in pending {
            if stopRequested || Task.isCancelled { result.stopped = true; break }
            do {
                _ = try await upload.upload(composite)
                result.uploaded += 1
            } catch {
                result.failed += 1
                result.lastFailure = error
                // No share site or a Protected Event fails every photo the same way: stop at the first.
                if error == .notSetUp || error == .protectedEvent { break }
            }
            done += 1
        }
        isRunning = false
        summary = result
        return result
    }
}
