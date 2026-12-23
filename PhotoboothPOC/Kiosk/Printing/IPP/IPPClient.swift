import CryptoKit
import Foundation
import Security

final class IPPClient {
    let url: URL
    let printerURI: String
    private let session: URLSession
    /// The ipps certificate pin for this printer (nil for ipp, or when a test supplies the session).
    let trust: PrinterTrust?
    private var nextID: Int32 = 1
    private var useIPP11 = false

    init(address: PrinterAddress, session: URLSession? = nil, defaults: UserDefaults = KioskLaunch.storage.defaults) {
        self.url = address.httpURL
        self.printerURI = address.uri
        if let session {
            self.session = session
            trust = nil
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 5
            configuration.timeoutIntervalForResource = 30
            // Most LAN printers sign their own certificate: pin the first one this printer presents.
            let trust = address.scheme == .ipps ? PrinterTrust(host: address.host, port: address.port, defaults: defaults) : nil
            self.trust = trust
            self.session = URLSession(configuration: configuration, delegate: trust, delegateQueue: nil)
        }
    }

    convenience init(host: String, session: URLSession? = nil) {
        self.init(address: PrinterAddress(host: host.trimmingCharacters(in: .whitespacesAndNewlines)), session: session)
    }

    func send(operation: UInt16, operationAttributes: [IPPAttribute] = [],
              jobAttributes: [IPPAttribute] = [], document: Data = Data()) async throws -> IPPMessage {
        let id = nextID
        nextID += 1
        let standard = [
            IPPAttribute("attributes-charset", .string("utf-8", tag: 0x47)),
            IPPAttribute("attributes-natural-language", .string("en", tag: 0x48)),
            IPPAttribute("printer-uri", .string(printerURI, tag: 0x45)),
            IPPAttribute("requesting-user-name", .string("Photobooth", tag: 0x42)),
        ]
        var groups = [IPPGroup(tag: 0x01, attributes: standard + operationAttributes)]
        if !jobAttributes.isEmpty { groups.append(IPPGroup(tag: 0x02, attributes: jobAttributes)) }
        let message = IPPMessage(major: useIPP11 ? 1 : 2, minor: useIPP11 ? 1 : 0,
                                 code: operation, requestID: id, groups: groups, document: document)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/ipp", forHTTPHeaderField: "Content-Type")
        request.httpBody = message.encode()
        request.timeoutInterval = document.isEmpty ? 5 : 30
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw IPPError.malformedResponse
        }
        let reply = try IPPMessage.decode(data)
        guard reply.requestID == id else { throw IPPError.malformedResponse }
        if reply.code == 0x0503, !useIPP11 {
            useIPP11 = true
            return try await send(operation: operation, operationAttributes: operationAttributes,
                                  jobAttributes: jobAttributes, document: document)
        }
        guard reply.code < 0x0100 else { throw IPPError.unsuccessfulStatus(reply.code) }
        return reply
    }

    func printerAttributes() async throws -> IPPMessage {
        // UNVERIFIED (needs the DNP print server): IPP 2.0 and 1.1 negotiation on current firmware.
        // Omit requested-attributes: Canon can hang on unsupported explicit names.
        try await send(operation: 0x000b)
    }

    func printJob(jpeg: Data, name: String, ticket: IPPJobTicket = .fourBySix) async throws -> Int {
        let reply = try await send(operation: 0x0002, operationAttributes: [
            IPPAttribute("job-name", .string(name, tag: 0x42)),
            IPPAttribute("document-format", .string(ticket.documentFormat ?? "image/jpeg", tag: 0x49)),
        ], jobAttributes: ticket.jobAttributes, document: jpeg)
        guard let id = reply.values("job-id").first?.int else { throw IPPError.missingJobID }
        return id
    }

    /// Asks a CUPS queue's driver to read the printer's supply levels: a CUPS command file, which CUPS
    /// hands to the backend as a job that prints nothing. Gutenprint's dye-sub backend answers by
    /// reporting the media count, which the next Get-Printer-Attributes returns (`ReportedMediaCount`).
    /// A queue that can't take command files refuses it with client-error-document-format-not-supported.
    func reportLevels() async throws {
        _ = try await send(operation: 0x0002, operationAttributes: [
            IPPAttribute("job-name", .string("Photobooth media count", tag: 0x42)),
            IPPAttribute("document-format", .string("application/vnd.cups-command", tag: 0x49)),
        ], document: Data("#CUPS-COMMAND\nReportLevels\n".utf8))
    }

    func jobAttributes(id: Int) async throws -> IPPMessage {
        try await send(operation: 0x0009, operationAttributes: [IPPAttribute("job-id", .integer(Int32(id)))])
    }
}

/// Trust on first use for one ipps printer's self-signed certificate. A certificate the system can
/// verify passes as usual. Otherwise the first leaf certificate this printer's host presents is
/// remembered (its SHA-256, saved with the printer), and after that only the same certificate is
/// accepted: a different one means another device may be answering as the printer, so the
/// connection fails until the Operator taps Forget certificate. Only the saved printer's host is
/// ever trusted this way; every other host gets the system's handling.
final class PrinterTrust: NSObject, URLSessionDelegate, @unchecked Sendable {
    let host: String
    let port: Int
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var mismatched = false

    init(host: String, port: Int, defaults: UserDefaults) {
        self.host = host
        self.port = port
        self.defaults = defaults
    }

    static func pinKey(host: String, port: Int) -> String { "printerCertificatePin.\(host.lowercased()):\(port)" }
    var pinKey: String { Self.pinKey(host: host, port: port) }
    var pinnedDigest: String? { defaults.string(forKey: pinKey) }

    /// The last connection was refused because the printer's certificate changed.
    var certificateMismatch: Bool { lock.withLock { mismatched } }

    /// Pins `digest` when nothing is pinned yet; afterwards accepts only the pinned digest.
    func accept(leafDigest digest: String) -> Bool {
        let accepted: Bool
        if let pinned = pinnedDigest {
            accepted = pinned == digest
        } else {
            defaults.set(digest, forKey: pinKey)
            accepted = true
        }
        lock.withLock { mismatched = !accepted }
        return accepted
    }

    /// Forget certificate: the next connection pins whatever the printer presents.
    func forget() {
        defaults.removeObject(forKey: pinKey)
        lock.withLock { mismatched = false }
    }

    static func digest(of certificate: SecCertificate) -> String {
        SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02x", $0) }.joined()
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host.caseInsensitiveCompare(host) == .orderedSame, space.port == port,
              let serverTrust = space.serverTrust else {
            return completionHandler(.performDefaultHandling, nil)
        }
        // A certificate the system can verify needs no pin.
        if SecTrustEvaluateWithError(serverTrust, nil) { return completionHandler(.performDefaultHandling, nil) }
        guard let leaf = (SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate])?.first,
              accept(leafDigest: Self.digest(of: leaf)) else {
            Swift.print("IPP printer: \(host) presented a certificate other than the one remembered; refusing")
            return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        completionHandler(.useCredential, URLCredential(trust: serverTrust))
    }
}
