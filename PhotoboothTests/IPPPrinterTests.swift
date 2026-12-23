import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

private final class PrinterProtocol: URLProtocol {
    static var handler: ((IPPMessage) throws -> IPPMessage)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            var body = request.httpBody ?? Data()
            if body.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 8192)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    body.append(contentsOf: buffer.prefix(count))
                }
            }
            let message = try IPPMessage.decode(body)
            let reply = try Self.handler!(message)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200,
                httpVersion: nil, headerFields: ["Content-Type": "application/ipp"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.encode())
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@Suite(.serialized)
@MainActor
struct IPPPrinterTests {
    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PrinterProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func reply(_ request: IPPMessage, _ attributes: [IPPAttribute]) -> IPPMessage {
        IPPMessage(code: 0, requestID: request.requestID, groups: [IPPGroup(tag: 4, attributes: attributes)])
    }

    private func printerReply(_ request: IPPMessage, reason: String = "none") -> IPPMessage {
        reply(request, [IPPAttribute("printer-state", .integer(3, tag: 0x23)),
                        IPPAttribute("printer-state-reasons", .string(reason, tag: 0x44))])
    }

    private func composite() throws -> Composite {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1800, height: 1200)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1800, height: 1200))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("IPP-\(UUID().uuidString).jpg")
        try image.jpegData(compressionQuality: 0.9)!.write(to: url)
        return Composite(layoutPreset: .heroAndTwo, fileURL: url)
    }

    @Test func statusMapping() {
        #expect(IPPPhotoPrinter.mapStatus(state: 3, reasons: ["none"]) == .ready)
        #expect(IPPPhotoPrinter.mapStatus(state: 4, reasons: ["media-empty"]) == .outOfPaper)
        #expect(IPPPhotoPrinter.mapStatus(state: 5, reasons: ["marker-supply-empty"]) == .outOfInk)
        #expect(IPPPhotoPrinter.mapStatus(state: 5, reasons: ["none"]) == .offline)
        #expect(IPPPhotoPrinter.mapStatus(state: 3, reasons: ["marker-supply-low-warning"]) == .ready)
    }

    @Test func completeJobAndPersistPaper() async throws {
        let defaults = UserDefaults(suiteName: "IPP-\(UUID().uuidString)")!
        var polls = 0
        PrinterProtocol.handler = { request in
            switch request.code {
            case 0x000b: return printerReply(request)
            case 0x0002:
                #expect(request.values("document-format").first?.text == "image/jpeg")
                #expect(request.document.starts(with: [0xff, 0xd8]))
                return reply(request, [IPPAttribute("job-id", .integer(12))])
            case 0x0009:
                polls += 1
                return reply(request, [IPPAttribute("job-state", .integer(polls == 1 ? 5 : 9, tag: 0x23))])
            default: throw IPPError.malformedResponse
            }
        }
        let printer = IPPPhotoPrinter(host: "192.0.2.1", session: session(), defaults: defaults,
                                      jobInterval: .milliseconds(10))
        await printer.refreshStatus()
        let item = try composite()
        try await printer.print(item, copies: 1)
        #expect(polls == 2)
        #expect(printer.paperRemaining == 399)
        let reopened = IPPPhotoPrinter(host: "192.0.2.1", session: session(), defaults: defaults)
        #expect(reopened.paperRemaining == 399)
        reopened.paperReloaded()
        #expect(reopened.paperRemaining == 400)
    }

    /// A Protected Event's Composite is a `.sealed` file: the printer sends the JPEG held in memory,
    /// and refuses while there is neither that copy nor an unlocked key.
    @Test func sealedCompositePrintsFromItsInMemoryCopy() async throws {
        var sent = Data()
        PrinterProtocol.handler = { request in
            switch request.code {
            case 0x000b: return printerReply(request)
            case 0x0002:
                sent = request.document
                return reply(request, [IPPAttribute("job-id", .integer(7))])
            case 0x0009: return reply(request, [IPPAttribute("job-state", .integer(9, tag: 0x23))])
            default: throw IPPError.malformedResponse
            }
        }
        let printer = IPPPhotoPrinter(host: "192.0.2.1", session: session(),
                                      defaults: UserDefaults(suiteName: "IPP-\(UUID().uuidString)")!, jobInterval: .milliseconds(10))
        await printer.refreshStatus()
        let plain = try composite()
        var sealed = plain
        sealed.fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(plain.id).sealed")
        try Data("ciphertext".utf8).write(to: sealed.fileURL)
        defer { SealedMediaCache.shared.remove(sealed.fileURL); try? FileManager.default.removeItem(at: sealed.fileURL) }

        SealedMediaCache.shared.unlockedVault = nil
        await #expect(throws: (any Error).self) { try await printer.print(sealed, copies: 1) }
        #expect(sent.isEmpty)

        SealedMediaCache.shared.insert(try Data(contentsOf: plain.fileURL), for: sealed.fileURL)
        try await printer.print(sealed, copies: 1)
        #expect(sent.starts(with: [0xff, 0xd8]))
    }

    @Test func offlineAndMediaEmpty() async throws {
        PrinterProtocol.handler = { request in self.printerReply(request, reason: "media-empty") }
        let printer = IPPPhotoPrinter(host: "192.0.2.2", session: session())
        await printer.refreshStatus()
        #expect(printer.status == .outOfPaper)
        PrinterProtocol.handler = { _ in throw URLError(.cannotConnectToHost) }
        await printer.refreshStatus()
        #expect(printer.status == .offline)
    }

    @Test func stuckJobTimesOut() async throws {
        PrinterProtocol.handler = { request in
            switch request.code {
            case 0x000b: return printerReply(request)
            case 0x0002: return reply(request, [IPPAttribute("job-id", .integer(13))])
            default: return reply(request, [IPPAttribute("job-state", .integer(5, tag: 0x23))])
            }
        }
        let printer = IPPPhotoPrinter(host: "192.0.2.3", session: session(),
                                      jobInterval: .milliseconds(10), jobTimeout: .milliseconds(80))
        await printer.refreshStatus()
        let item = try composite()
        do { try await printer.print(item, copies: 1); Issue.record("Expected timeout") }
        catch { #expect(printer.status == .offline) }
    }

    @Test func mediaEmptyMidJobFailsPromptly() async throws {
        PrinterProtocol.handler = { request in
            switch request.code {
            case 0x000b: return printerReply(request)
            case 0x0002: return reply(request, [IPPAttribute("job-id", .integer(14))])
            default:
                return reply(request, [IPPAttribute("job-state", .integer(5, tag: 0x23)),
                                       IPPAttribute("job-state-reasons", .string("media-empty", tag: 0x44))])
            }
        }
        let printer = IPPPhotoPrinter(host: "192.0.2.4", session: session(),
                                      jobInterval: .milliseconds(10))
        await printer.refreshStatus()
        do { try await printer.print(composite(), copies: 1); Issue.record("Expected paper failure") }
        catch {
            #expect(error as? KioskError == .printerUnavailable(.outOfPaper))
            #expect(printer.status == .outOfPaper)
        }
    }

    @Test func changingHostKeepsPrinterAndRestoresEachCassette() async {
        let defaults = UserDefaults(suiteName: "IPP-hosts-\(UUID().uuidString)")!
        PrinterProtocol.handler = { request in self.printerReply(request) }
        let printer = IPPPhotoPrinter(host: "printer-a.local", session: session(), defaults: defaults)
        printer.paperReloaded()
        defaults.set(7, forKey: "ipp.paperRemaining.printer-a.local")
        #expect(printer.setAddress("printer-b.local"))
        #expect(printer.host == "printer-b.local")
        #expect(printer.paperRemaining == 400)
        #expect(defaults.string(forKey: "printerURI") == "ipp://printer-b.local:631/ipp/print")
        await printer.refreshStatus()
        #expect(printer.status == .ready)
        #expect(printer.setAddress("printer-a.local"))
        #expect(printer.paperRemaining == 7)
        #expect(printer.setAddress(nil))
        #expect(printer.status == .offline)
        #expect(printer.paperRemaining == nil)
        #expect(defaults.string(forKey: "printerURI") == nil)
        #expect(!printer.setAddress("bad/host"))
        // A Mac's queue keeps its own cassette count and sends to its own path.
        #expect(printer.setAddress("ipp://mac.local:631/printers/Office"))
        #expect(printer.address?.path == "/printers/Office")
        #expect(defaults.string(forKey: "printerURI") == "ipp://mac.local:631/printers/Office")
    }

    @Test func reportsStatusOnceAPollAnswersOrFails() async {
        PrinterProtocol.handler = { request in self.printerReply(request) }
        let printer = IPPPhotoPrinter(host: "192.0.2.5", session: session())
        // Starts offline and unreported: the Print Queue treats that as "not known yet", not "not ready".
        #expect(printer.isConfigured)
        #expect(!printer.hasReportedStatus)
        await printer.refreshStatus()
        #expect(printer.hasReportedStatus)
        #expect(printer.status == .ready)
    }

    @Test func aFailedPollCountsAsReportingOffline() async {
        PrinterProtocol.handler = { _ in throw URLError(.cannotConnectToHost) }
        let printer = IPPPhotoPrinter(host: "192.0.2.6", session: session())
        #expect(!printer.hasReportedStatus)
        await printer.refreshStatus()
        #expect(printer.hasReportedStatus)
        #expect(printer.status == .offline)
    }

    @Test func aNewHostHasNotReportedAndNoHostIsNotConfigured() async {
        let defaults = UserDefaults(suiteName: "IPP-report-\(UUID().uuidString)")!
        PrinterProtocol.handler = { request in self.printerReply(request) }
        let printer = IPPPhotoPrinter(host: "printer-a.local", session: session(), defaults: defaults)
        await printer.refreshStatus()
        #expect(printer.hasReportedStatus)
        #expect(printer.setAddress("printer-b.local"))
        #expect(!printer.hasReportedStatus)
        #expect(printer.setAddress(nil))
        #expect(!printer.isConfigured)
        #expect(!IPPPhotoPrinter().isConfigured)
    }

    @Test func cassetteSizeIsASetting() {
        let defaults = UserDefaults(suiteName: "IPP-capacity-\(UUID().uuidString)")!
        PrinterProtocol.handler = { request in self.printerReply(request) }
        let printer = IPPPhotoPrinter(host: "192.0.2.7", session: session(), defaults: defaults)
        #expect(printer.paperCapacity == 400)
        printer.paperCapacity = 10
        #expect(printer.paperRemaining == 10)
        printer.paperCapacity = 50
        printer.paperReloaded()
        #expect(printer.paperRemaining == 50)
        #expect(IPPPhotoPrinter(host: "192.0.2.8", session: session(), defaults: defaults).paperCapacity == 50)
    }

    @Test func aSavedRX1HSRollAndCountComeBackAsAFullDS40Roll() {
        let defaults = UserDefaults(suiteName: "DS40-\(UUID().uuidString)")!
        defaults.set(700, forKey: IPPPhotoPrinter.capacityKey)
        defaults.set(650, forKey: PrinterAddress(host: "192.0.2.50").paperKey)
        PrinterProtocol.handler = { request in self.printerReply(request) }
        let printer = IPPPhotoPrinter(host: "192.0.2.50", session: session(), defaults: defaults)
        #expect(printer.paperCapacity == 400)
        #expect(printer.paperRemaining == 400)
        defaults.set(120, forKey: PrinterAddress(host: "192.0.2.51").paperKey)
        #expect(IPPPhotoPrinter(host: "192.0.2.51", session: session(), defaults: defaults).paperRemaining == 120)
        #expect(AirPrintPhotoPrinter(defaults: defaults).paperCapacity == 400)
    }

    @Test func printsOnThePaperThePrinterListsAndRefusesWithoutJPEG() async throws {
        var sentMedia: IPPValue?
        var formats = ["image/jpeg"]
        PrinterProtocol.handler = { request in
            switch request.code {
            case 0x000b:
                return reply(request, [IPPAttribute("printer-state", .integer(3, tag: 0x23)),
                                       IPPAttribute("printer-state-reasons", .string("none", tag: 0x44)),
                                       IPPAttribute("document-format-supported", .string(formats[0], tag: 0x49)),
                                       IPPAttribute("media-supported", .string("na_index-4x6_4x6in", tag: 0x44))])
            case 0x0002:
                sentMedia = request.values("media-col").first
                return reply(request, [IPPAttribute("job-id", .integer(15))])
            default: return reply(request, [IPPAttribute("job-state", .integer(9, tag: 0x23))])
            }
        }
        let printer = IPPPhotoPrinter(host: "192.0.2.9", session: session(),
                                      defaults: UserDefaults(suiteName: "IPP-\(UUID().uuidString)")!, jobInterval: .milliseconds(10))
        await printer.refreshStatus()
        try await printer.print(composite(), copies: 1)
        guard case .collection(let members)? = sentMedia else { Issue.record("No media-col sent"); return }
        #expect(IPPJobTicket.size(in: members) == .init(x: 10160, y: 15240))

        formats = ["image/pwg-raster"]
        await printer.refreshStatus()
        #expect(printer.status == .offline)
        #expect(printer.printProblem != nil)
    }
}

// MARK: The DNP DS-RX1HS behind a CUPS queue

extension IPPPrinterTests {
    private func dnpComposite(layoutID: String) throws -> Composite {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1800)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1200, height: 1800))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DNP-\(UUID().uuidString).jpg")
        try image.jpegData(compressionQuality: 0.9)!.write(to: url)
        return Composite(layoutID: layoutID, layoutName: layoutID, fileURL: url)
    }

    private func dnpStatusReply(_ request: IPPMessage, accepting: Bool = true, state: Int32 = 3) -> IPPMessage {
        reply(request, [IPPAttribute("printer-state", .integer(state, tag: 0x23)),
                        IPPAttribute("printer-state-reasons", .string("none", tag: 0x44)),
                        IPPAttribute("printer-is-accepting-jobs", .raw(0x22, Data([accepting ? 1 : 0]))),
                        IPPAttribute("document-format-supported", .string("image/jpeg", tag: 0x49)),
                        IPPAttribute("media-supported", .string("om_w288h432_104.99x162.56mm", tag: 0x44),
                                     .string("om_w288h432-div2_104.99x162.56mm", tag: 0x44))])
    }

    @Test func aPhotoAndAStripSheetAskTheQueueForTheirOwnMedia() async throws {
        var sent: [String] = []
        PrinterProtocol.handler = { request in
            switch request.code {
            case 0x000b: return self.dnpStatusReply(request)
            case 0x0002:
                sent.append(request.values("media").first?.text ?? "none")
                return self.reply(request, [IPPAttribute("job-id", .integer(Int32(40 + sent.count)))])
            default: return self.reply(request, [IPPAttribute("job-state", .integer(9, tag: 0x23))])
            }
        }
        let defaults = UserDefaults(suiteName: "DNP-\(UUID().uuidString)")!
        let printer = IPPPhotoPrinter(address: PrinterAddress(host: "192.0.2.20", path: "/printers/dnp"), session: session(),
                                      defaults: defaults, jobInterval: .milliseconds(10))
        await printer.refreshStatus()
        #expect(printer.status == .ready)
        try await printer.print(dnpComposite(layoutID: "heroAndTwo"), copies: 1)
        try await printer.print(dnpComposite(layoutID: "stripPair"), copies: 1)
        #expect(sent == ["om_w288h432_104.99x162.56mm", "om_w288h432-div2_104.99x162.56mm"])
        // Each sheet comes off the roll once, whatever it carries.
        #expect(printer.paperRemaining == 398)
    }

    @Test func aQueueThatIsNotAcceptingJobsIsOffline() async {
        PrinterProtocol.handler = { request in self.dnpStatusReply(request, accepting: false) }
        let printer = IPPPhotoPrinter(host: "192.0.2.21", session: session(),
                                      defaults: UserDefaults(suiteName: "DNP-\(UUID().uuidString)")!)
        await printer.refreshStatus()
        #expect(printer.status == .offline)
        PrinterProtocol.handler = { request in self.dnpStatusReply(request, accepting: true) }
        await printer.refreshStatus()
        #expect(printer.status == .ready)
    }

    @Test func readsBothBooleanForms() {
        #expect(IPPPhotoPrinter.isFalse(.raw(0x22, Data([0]))))
        #expect(!IPPPhotoPrinter.isFalse(.raw(0x22, Data([1]))))
        #expect(IPPPhotoPrinter.isFalse(.integer(0, tag: 0x22)))
        #expect(!IPPPhotoPrinter.isFalse(nil))
        #expect(!IPPPhotoPrinter.isFalse(.integer(0)))
    }
}

/// The prints left on the DNP's roll, from Gutenprint's driver through the CUPS queue.
extension IPPPrinterTests {
    private func countReply(_ request: IPPMessage, message: String, changed: Int32) -> IPPMessage {
        reply(request, [IPPAttribute("printer-state", .integer(3, tag: 0x23)),
                        IPPAttribute("printer-state-reasons", .string("none", tag: 0x44)),
                        IPPAttribute("marker-levels", .integer(93)),
                        IPPAttribute("marker-message", .string(message, tag: 0x41)),
                        IPPAttribute("marker-change-time", .integer(changed)),
                        IPPAttribute("document-format-supported", .string("image/jpeg", tag: 0x49),
                                     .string("application/vnd.cups-command", tag: 0x49))])
    }

    @Test func readsTheCountFromGutenprintsMarkerMessage() {
        #expect(ReportedMediaCount.count(in: "650 native prints remaining on 4x6 media") == 650)
        #expect(ReportedMediaCount.count(in: "\"0 native prints remaining on 4x6 media\"") == 0)
        #expect(ReportedMediaCount.count(in: "Unknown remaining prints on 4x6 media") == nil)
        #expect(ReportedMediaCount.count(in: "One or more remaining prints on 4x6 media") == nil)
        #expect(ReportedMediaCount.count(in: "Unable to query remaining prints on 4x6 media") == nil)
    }

    @Test func asksTheDriverAndTakesEachNewCountOnce() async {
        var message = "350 native prints remaining on 4x6 media"
        var changed: Int32 = 100
        var asked: [IPPMessage] = []
        PrinterProtocol.handler = { request in
            if request.code == 0x0002 { asked.append(request); return self.reply(request, [IPPAttribute("job-id", .integer(9))]) }
            return self.countReply(request, message: message, changed: changed)
        }
        let defaults = UserDefaults(suiteName: "DNP-\(UUID().uuidString)")!
        let printer = IPPPhotoPrinter(address: PrinterAddress(host: "192.0.2.30", path: "/printers/dnp"), session: session(),
                                      defaults: defaults, levelsInterval: .seconds(3600))
        #expect(!printer.paperCountFromPrinter)
        await printer.refreshStatus()
        #expect(printer.paperRemaining == 350)
        #expect(printer.paperCountFromPrinter)
        #expect(asked.count == 1)
        let command = asked[0]
        #expect(command.values("document-format").compactMap(\.text) == ["application/vnd.cups-command"])
        #expect(String(decoding: command.document, as: UTF8.self).contains("ReportLevels"))

        // Reloaded: the driver's report is from the old roll until it reads the new one.
        printer.paperReloaded()
        await printer.refreshStatus()
        #expect(printer.paperRemaining == 400)
        #expect(!printer.paperCountFromPrinter)
        #expect(asked.count == 2) // asked again straight after the reload

        message = "380 native prints remaining on 4x6 media"
        changed = 200
        await printer.refreshStatus()
        #expect(printer.paperRemaining == 380)
        #expect(printer.paperCountFromPrinter)
        #expect(asked.count == 2) // not due again for an hour

        // A relaunch keeps the count and doesn't take the same report twice.
        let reopened = IPPPhotoPrinter(address: PrinterAddress(host: "192.0.2.30", path: "/printers/dnp"), session: session(),
                                       defaults: defaults, levelsInterval: .seconds(3600))
        reopened.paperReloaded()
        await reopened.refreshStatus()
        #expect(reopened.paperRemaining == 400)
        #expect(!reopened.paperCountFromPrinter)
    }

    @Test func aQueueWithoutCommandsKeepsTheBoothsCount() async {
        var asked = 0
        PrinterProtocol.handler = { request in
            if request.code == 0x0002 {
                asked += 1
                return IPPMessage(code: 0x040A, requestID: request.requestID, groups: [])
            }
            return self.countReply(request, message: "Unknown remaining prints on 4x6 media", changed: 1)
        }
        let printer = IPPPhotoPrinter(address: PrinterAddress(host: "192.0.2.31"), session: session(),
                                      defaults: UserDefaults(suiteName: "DNP-\(UUID().uuidString)")!, levelsInterval: .zero)
        await printer.refreshStatus()
        await printer.refreshStatus()
        #expect(asked == 1)
        #expect(printer.status == .ready)
        #expect(printer.paperRemaining == 400)
        #expect(!printer.paperCountFromPrinter)
    }

    @Test func aPrinterThatListsNoCommandFilesIsNeverAsked() async {
        var asked = 0
        PrinterProtocol.handler = { request in
            if request.code == 0x0002 { asked += 1 }
            return self.printerReply(request)
        }
        let printer = IPPPhotoPrinter(address: PrinterAddress(host: "192.0.2.32"), session: session(),
                                      defaults: UserDefaults(suiteName: "DNP-\(UUID().uuidString)")!, levelsInterval: .zero)
        await printer.refreshStatus()
        #expect(printer.status == .ready)
        #expect(asked == 0)
    }
}
