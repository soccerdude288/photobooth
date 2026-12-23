import CoreImage
import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

// QR code on Review. No test here reaches the network: every
// ShareSiteUploader runs on a session whose only protocol is `ShareSiteStub`, and tokens live in
// `InMemorySecretStore`.

/// Answers every request with one scripted response and records the requests (bodies included).
/// Its own statics, so it never races the assistant's `StubURLProtocol` in a parallel suite.
final class ShareSiteStub: URLProtocol, @unchecked Sendable {
    struct Stub: Sendable {
        var status = 201
        var body = Data()
        var error: URLError?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stub = Stub()
    nonisolated(unsafe) private static var requests: [URLRequest] = []

    static func session(_ stub: Stub) -> URLSession {
        lock.withLock { self.stub = stub; requests = [] }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ShareSiteStub.self]
        return URLSession(configuration: config)
    }

    static var recorded: [URLRequest] { lock.withLock { requests } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var recorded = request
        if recorded.httpBody == nil, let stream = request.httpBodyStream { recorded.httpBody = Self.read(stream) }
        let stub: Stub = Self.lock.withLock {
            Self.requests.append(recorded)
            return Self.stub
        }
        if let error = stub.error { client?.urlProtocol(self, didFailWithError: error); return }
        let response = HTTPURLResponse(url: request.url!, statusCode: stub.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            guard n > 0 else { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

private let testToken = "test-upload-token-not-real"
private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
private let created = Data(#"{"id":"SampleQR7k","url":"https://photos.example.com/p/SampleQR7k","imageUrl":"https://photos.example.com/i/SampleQR7k.jpg"}"#.utf8)

private let testSite = URL(string: "https://photos.example.com")

private func uploader(_ stub: ShareSiteStub.Stub, site: URL? = testSite, token: String? = testToken) -> ShareSiteUploader {
    let saved = UploadToken(store: InMemorySecretStore())
    if let token { saved.save(token) }
    return ShareSiteUploader(site: { site }, token: { saved.value }, session: ShareSiteStub.session(stub))
}

private func failure(_ work: () async throws -> Void) async -> PhotoUploadError? {
    do { try await work(); return nil } catch let error as PhotoUploadError { return error } catch { return nil }
}

@Suite(.serialized)
struct ShareSiteUploaderTests {
    @Test func uploadsTheJPEGWithTheTokenAndReturnsTheSharePage() async throws {
        let upload = try await uploader(.init(status: 201, body: created)).upload(jpeg: jpeg)
        #expect(upload.url == URL(string: "https://photos.example.com/p/SampleQR7k"))
        #expect(upload.id == "SampleQR7k")
        let request = try #require(ShareSiteStub.recorded.first)
        #expect(ShareSiteStub.recorded.count == 1)
        #expect(request.httpMethod == "POST")
        #expect(request.url == URL(string: "https://photos.example.com/upload"))
        #expect(request.value(forHTTPHeaderField: "X-Upload-Token") == testToken)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "image/jpeg")
        #expect(request.httpBody == jpeg, "only the JPEG goes up")
    }

    @Test func aRefusedTokenIsUnauthorized() async {
        let error = await failure { _ = try await uploader(.init(status: 401, body: Data(#"{"error":"unauthorized"}"#.utf8))).upload(jpeg: jpeg) }
        #expect(error == .unauthorized)
    }

    @Test func otherAnswersAreServerErrors() async {
        let error = await failure { _ = try await uploader(.init(status: 500)).upload(jpeg: jpeg) }
        #expect(error == .server(500))
    }

    @Test func noConnectionIsUnreachable() async {
        let error = await failure { _ = try await uploader(.init(error: URLError(.notConnectedToInternet))).upload(jpeg: jpeg) }
        #expect(error == .unreachable)
    }

    @Test func withoutATokenNothingIsSent() async {
        let error = await failure { _ = try await uploader(.init(status: 201, body: created), token: nil).upload(jpeg: jpeg) }
        #expect(error == .notSetUp)
        #expect(ShareSiteStub.recorded.isEmpty)
    }

    @Test func withoutASiteNothingIsSent() async {
        let error = await failure { _ = try await uploader(.init(status: 201, body: created), site: nil).upload(jpeg: jpeg) }
        #expect(error == .notSetUp)
        #expect(ShareSiteStub.recorded.isEmpty)
    }

    @Test func anAnswerThatIsNotAnHTTPSPageIsRefused() async {
        let plain = Data(#"{"id":"x","url":"http://example.com/p/x","imageUrl":"http://example.com/i/x.jpg"}"#.utf8)
        #expect(await failure { _ = try await uploader(.init(status: 201, body: plain)).upload(jpeg: jpeg) } == .badResponse)
        #expect(await failure { _ = try await uploader(.init(status: 201, body: Data("nope".utf8))).upload(jpeg: jpeg) } == .badResponse)
    }

    /// The site checks the token before refusing an empty body, so 400 means the token works.
    @Test func testTokenSendsAnEmptyBody() async throws {
        try await uploader(.init(status: 400, body: Data(#"{"error":"empty body"}"#.utf8))).checkToken()
        let request = try #require(ShareSiteStub.recorded.first)
        #expect((request.httpBody ?? Data()).isEmpty, "a token check stores nothing")
        #expect(await failure { try await uploader(.init(status: 401)).checkToken() } == .unauthorized)
        #expect(await failure { try await uploader(.init(status: 201, body: created)).checkToken() } == .server(201))
    }
}

struct ReviewQRCodeRuleTests {
    private func event(on: Bool = true, protected: Bool = false) -> Event {
        var event = Event(name: "Party", isProtected: protected)
        event.qrCodeOnReview = on
        return event
    }

    @Test func offeredOnAPhotoSessionsReviewWithATokenSaved() {
        #expect(ReviewQRCodeRule.offers(event: event(), session: .photo, isSetUp: true))
    }

    @Test func notOfferedWhenOffOrWithoutAToken() {
        #expect(!ReviewQRCodeRule.offers(event: event(on: false), session: .photo, isSetUp: true))
        #expect(!ReviewQRCodeRule.offers(event: event(), session: .photo, isSetUp: false))
    }

    @Test func onlyPhotoSessions() {
        #expect(!ReviewQRCodeRule.offers(event: event(), session: .gif, isSetUp: true))
        #expect(!ReviewQRCodeRule.offers(event: event(), session: .guestbook, isSetUp: true))
        #expect(!ReviewQRCodeRule.offers(event: event(), session: nil, isSetUp: true))
    }

    /// A Protected Event never uploads, even with the flag forced on after creation.
    @Test func neverOnAProtectedEvent() {
        var protected = Event(name: "Secret", isProtected: true)
        #expect(!protected.qrCodeOnReview, "off on a new Protected Event")
        protected.qrCodeOnReview = true
        var enforced = protected
        enforced.enforceProtection()
        #expect(!enforced.qrCodeOnReview, "a Protected Event's rules turn it off")
        #expect(!ReviewQRCodeRule.offers(event: protected, session: .photo, isSetUp: true))
    }
}

struct QRCodeOnReviewSettingTests {
    @Test func offForNewAndOldEvents() throws {
        #expect(!Event(name: "New").qrCodeOnReview)
        let old = try JSONDecoder().decode(Event.self, from: Data(#"{"name":"Old"}"#.utf8))
        #expect(!old.qrCodeOnReview)
    }

    @Test func survivesASave() throws {
        var event = Event(name: "Party")
        event.qrCodeOnReview = true
        #expect(try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event)).qrCodeOnReview)
    }

    @Test func aProtectedEventDecodesWithItOff() throws {
        let saved = Data(#"{"name":"Secret","isProtected":true,"qrCodeOnReview":true}"#.utf8)
        #expect(!(try JSONDecoder().decode(Event.self, from: saved)).qrCodeOnReview)
    }
}

struct ShareSiteTests {
    @Test func onlyPlainHTTPSAddressesAreTaken() {
        #expect(ShareSite.url(from: " photos.example.com\n")?.absoluteString == "https://photos.example.com")
        #expect(ShareSite.url(from: "https://photos.example.com/booth")?.absoluteString == "https://photos.example.com/booth")
        for bad in ["", "   ", "http://photos.example.com", "https://", "https://me:pw@photos.example.com", "https://photos.example.com/?a=1"] {
            #expect(ShareSite.url(from: bad) == nil, "\(bad)")
        }
    }

    @Test func theAddressIsSavedAndRemovable() throws {
        let name = "ShareSiteTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(ShareSite.saved(in: defaults) == nil, "no site is built in")
        #expect(!ShareSite.save("http://photos.example.com", in: defaults))
        #expect(ShareSite.saved(in: defaults) == nil)
        #expect(ShareSite.save("photos.example.com", in: defaults))
        #expect(ShareSite.saved(in: defaults)?.host() == "photos.example.com")
        ShareSite.remove(in: defaults)
        #expect(ShareSite.saved(in: defaults) == nil)
    }
}

struct UploadTokenAndQRImageTests {
    @Test func theTokenIsTrimmedAndRemovable() {
        let token = UploadToken(store: InMemorySecretStore())
        #expect(!token.isSaved)
        #expect(!token.save("   "))
        #expect(token.save("  abc123\n"))
        #expect(token.value == "abc123")
        token.remove()
        #expect(token.value == nil)
    }

    @Test func theTokenHasItsOwnKeychainService() {
        #expect(BoothStorage.booth.keychainService("share") == "com.example.photobooth.share")
        #expect(KioskLaunch.storage.keychainServices.contains(UploadToken.service), "the test sandbox wipes it")
    }

    /// The QR code reads back as the share page, so a guest's camera opens the right photo.
    @Test func theQRCodeReadsBackAsTheURL() throws {
        let url = URL(string: "https://photos.example.com/p/SampleQR7k")!
        let image = try #require(QRCodeImage.make(for: url, pixels: 600))
        #expect(image.size.width >= 600)
        let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let features = detector.features(in: try #require(CIImage(image: image))).compactMap { $0 as? CIQRCodeFeature }
        #expect(features.first?.messageString == url.absoluteString)
    }
}

/// A Composite keeps its share page once Review uploaded it.
@Suite(.serialized)
@MainActor
struct CompositeShareURLTests {
    private let url = URL(string: "https://photos.example.com/p/SampleQR7k")!

    private func makeStore() -> EventStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShareURL-\(UUID().uuidString)")
        return EventStore(rootURL: root, defaults: UserDefaults(suiteName: "ShareURL-\(UUID().uuidString)")!, defaultEventName: "Jess")
    }

    @Test func aSavedCompositeKeepsItsShareURL() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let saved = try store.saveComposite(jpegData: PartyScene.shotJPEG(size: CGSize(width: 300, height: 200), variant: 1),
                                            layout: store.singleLayout)
        #expect(saved.shareURL == nil)
        let updated = try #require(try store.recordShareURL(url, for: saved))
        #expect(updated.shareURL == url)
        #expect(store.composites().first { $0.id == saved.id }?.shareURL == url, "it's read back from disk")
    }

    @Test func aCopyOutsideTheEventIsLeftAlone() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let stray = Composite(layoutID: "single", layoutName: "Single",
                              fileURL: store.rootURL.appendingPathComponent("elsewhere/\(UUID().uuidString).jpg"))
        #expect(try store.recordShareURL(url, for: stray) == nil)
    }

    @Test func oldCompositesDecodeWithoutOne() throws {
        let saved = Data(#"{"id":"\#(UUID().uuidString)","createdAt":0,"layoutID":"single","layoutName":"Single","fileURL":"file:///x.jpg","isTest":false}"#.utf8)
        #expect(try JSONDecoder().decode(Composite.self, from: saved).shareURL == nil)
        var composite = Composite(layoutID: "single", layoutName: "Single", fileURL: URL(fileURLWithPath: "/x.jpg"))
        composite.shareURL = url
        #expect(try JSONDecoder().decode(Composite.self, from: JSONEncoder().encode(composite)).shareURL == url)
    }

    /// An older phone's `RemoteMediaItem` has no `shareURL`, and a newer booth's still decodes there.
    @Test func theRemoteItemsLinkIsOptional() throws {
        let old = Data(#"{"id":"\#(UUID().uuidString)","kind":"composite","createdAt":0,"canFetchFullSize":true,"canReprint":true}"#.utf8)
        #expect(try JSONDecoder().decode(RemoteMediaItem.self, from: old).shareURL == nil)
    }
}
