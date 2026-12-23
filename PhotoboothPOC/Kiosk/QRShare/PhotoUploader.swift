import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import UIKit

// QR code on Review. The booth uploads to a share site the Operator sets up (`ShareSite`); none is
// built in, and the server isn't part of this project. The site needs one endpoint: `POST /upload` with
// a JPEG body and the token in `X-Upload-Token`. It answers 201 with `{"id", "url", "imageUrl"}`, where
// `url` is the page a guest's phone opens from the QR code; 401 for a wrong token; 400 for an empty body.

/// The share site's address, set in Operator Mode → Device & tools → QR code sharing.
enum ShareSite {
    static let key = "shareSiteURL"

    static func saved(in defaults: UserDefaults = KioskLaunch.storage.defaults) -> URL? {
        defaults.string(forKey: key).flatMap(url(from:))
    }

    /// Saves (or replaces) the address. False when it isn't one the token may be sent to.
    @discardableResult
    static func save(_ text: String, in defaults: UserDefaults = KioskLaunch.storage.defaults) -> Bool {
        guard let url = url(from: text) else { return false }
        defaults.set(url.absoluteString, forKey: key)
        return true
    }

    static func remove(in defaults: UserDefaults = KioskLaunch.storage.defaults) { defaults.removeObject(forKey: key) }

    /// `photos.example.com` or `https://photos.example.com/booth`. HTTPS only, since the token goes with
    /// every upload; no user, query or fragment.
    static func url(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let full = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let parts = URLComponents(string: full), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil else { return nil }
        return parts.url
    }
}

/// The share site's upload token, in the Keychain only: never UserDefaults, an Event, an export or a
/// log. Entered in Operator Mode → Device & tools → QR code sharing.
struct UploadToken: Sendable {
    /// `com.example.photobooth.share`, or the test sandbox's (`KioskLaunch.storage`).
    static let service = KioskLaunch.storage.keychainService("share")
    static let account = "share-site"

    var store: SecretStore = KeychainSecretStore(service: UploadToken.service)

    var value: String? {
        store.read(Self.account).flatMap { String(data: $0, encoding: .utf8) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    var isSaved: Bool { value != nil }

    /// Saves (or replaces) the token, trimmed. False when it's blank or the Keychain refused it.
    @discardableResult
    func save(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return store.write(Data(trimmed.utf8), for: Self.account)
    }

    func remove() { store.delete(Self.account) }
}

/// One uploaded photo: its share page (what the QR code holds) and the raw image.
struct PhotoUpload: Decodable, Equatable, Sendable {
    let id: String
    let url: URL
    let imageUrl: URL
}

enum PhotoUploadError: Error, Equatable, Sendable {
    /// No share site address or no upload token yet.
    case notSetUp
    /// The site refused the token (401).
    case unauthorized
    /// Any other answer, or one that wasn't the expected JSON.
    case server(Int)
    case badResponse
    /// No answer at all: offline, the travel router, a timeout.
    case unreachable

    /// For Operator Mode; never shown to guests.
    var operatorMessage: String {
        switch self {
        case .notSetUp: return "Add the site and its upload token first."
        case .unauthorized: return "The site refused this token."
        case let .server(status): return "The site answered \(status)."
        case .badResponse: return "The site's answer wasn't understood."
        case .unreachable: return "Couldn't reach the site. Check this iPad is online."
        }
    }
}

protocol PhotoUploading: Sendable {
    /// Uploads a JPEG and returns its share page.
    func upload(jpeg: Data) async throws(PhotoUploadError) -> PhotoUpload
    /// Checks the token without storing anything (Operator Mode's Test token).
    func checkToken() async throws(PhotoUploadError)
}

/// Talks to the share site. Only the JPEG and the token leave the iPad, the token only in
/// the `X-Upload-Token` header.
struct ShareSiteUploader: PhotoUploading {
    var site: @Sendable () -> URL?
    var token: @Sendable () -> String?
    var session: URLSession = ShareSiteUploader.session

    /// No cookies, cache or waiting for a connection: Review is short, so an upload that can't start
    /// at once simply doesn't show a QR code.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()

    func upload(jpeg: Data) async throws(PhotoUploadError) -> PhotoUpload {
        let (status, data) = try await post(jpeg)
        switch status {
        case 201:
            guard let upload = try? JSONDecoder().decode(PhotoUpload.self, from: data),
                  upload.url.scheme == "https", upload.url.host() != nil else { throw .badResponse }
            return upload
        case 401: throw .unauthorized
        default: throw .server(status)
        }
    }

    /// An empty body: the site checks the token first (401), then refuses the empty body (400)
    /// without storing anything.
    func checkToken() async throws(PhotoUploadError) {
        let (status, _) = try await post(Data())
        switch status {
        case 400: return
        case 401: throw .unauthorized
        default: throw .server(status)
        }
    }

    private func post(_ body: Data) async throws(PhotoUploadError) -> (Int, Data) {
        guard let site = site(), let token = token(), !token.isEmpty else { throw .notSetUp }
        var request = URLRequest(url: site.appendingPathComponent("upload"))
        request.httpMethod = "POST"
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "X-Upload-Token")
        let result: (Data, URLResponse)
        do { result = try await session.upload(for: request, from: body) }
        catch { throw .unreachable }
        guard let http = result.1 as? HTTPURLResponse else { throw .badResponse }
        return (http.statusCode, result.0)
    }
}

/// For `-screen` previews and `-qrCode`: answers after `delay` without the network.
struct FakePhotoUploader: PhotoUploading {
    var fails = false
    var delay: Duration = .milliseconds(400)

    static let sampleURL = URL(string: "https://photos.example.com/p/PreviewQR7k")!

    func upload(jpeg: Data) async throws(PhotoUploadError) -> PhotoUpload {
        try? await Task.sleep(for: delay)
        if fails { throw .unreachable }
        return PhotoUpload(id: "PreviewQR7k", url: Self.sampleURL,
                           imageUrl: URL(string: "https://photos.example.com/i/PreviewQR7k.jpg")!)
    }

    func checkToken() async throws(PhotoUploadError) {
        try? await Task.sleep(for: delay)
        if fails { throw .unreachable }
    }
}

/// QR code images for share links.
enum QRCodeImage {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// A sharp QR code for `url`, black on white with the standard quiet zone, at least `pixels` wide.
    /// Shown with `.interpolation(.none)` so scaling keeps the modules crisp.
    static func make(for url: URL, pixels: CGFloat = 600) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage, output.extent.width > 0 else { return nil }
        let scale = max(1, (pixels / output.extent.width).rounded(.up))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
