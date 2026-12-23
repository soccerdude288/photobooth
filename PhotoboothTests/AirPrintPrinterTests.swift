import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// The AirPrint backend (`AirPrintPhotoPrinter`) with iOS printing stubbed out, the paper it picks,
/// and switching backends (`BoothPrinter`).
@Suite(.serialized)
@MainActor
struct AirPrintPrinterTests {
    private let url = URL(string: "ipp://office.local.:631/ipp/print")!

    private func defaults() -> UserDefaults { UserDefaults(suiteName: "AirPrint-\(UUID().uuidString)")! }

    private func composite() throws -> Composite {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1800, height: 1200)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1800, height: 1200))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("AirPrint-\(UUID().uuidString).jpg")
        try image.jpegData(compressionQuality: 0.9)!.write(to: url)
        return Composite(layoutPreset: .heroAndTwo, fileURL: url)
    }

    @Test func printsAPortraitJPEGAndCountsPaper() async throws {
        var sent: [Data] = []
        let store = defaults()
        let printer = AirPrintPhotoPrinter(defaults: store, contact: { _ in true }, send: { _, jpeg, _ in sent.append(jpeg) })
        #expect(!printer.isConfigured)
        printer.setPrinter(url: url, name: "Office")
        #expect(printer.isConfigured)
        #expect(!printer.hasReportedStatus)
        await printer.refreshStatus()
        #expect(printer.hasReportedStatus)
        #expect(printer.status == .ready)
        #expect(printer.inkRemaining == nil)

        try await printer.print(composite(), copies: 2)
        #expect(sent.count == 2)
        let image = try #require(UIImage(data: sent[0]))
        #expect(image.size.width < image.size.height)
        #expect(printer.paperRemaining == 398)

        // The choice and the count survive a relaunch.
        let reopened = AirPrintPhotoPrinter(defaults: store, contact: { _ in true }, send: { _, _, _ in })
        #expect(reopened.printerURL == url)
        #expect(reopened.printerName == "Office")
        #expect(reopened.paperRemaining == 398)
    }

    @Test func unreachableIsOfflineAndAFailedHandOffThrows() async throws {
        var reachable = false
        let printer = AirPrintPhotoPrinter(defaults: defaults(), contact: { _ in reachable },
                                           send: { _, _, _ in throw AirPrintJob.Failure.notCompleted })
        printer.setPrinter(url: url, name: nil)
        await printer.refreshStatus()
        #expect(printer.status == .offline)
        await #expect(throws: KioskError.printerUnavailable(.offline)) { try await printer.print(composite(), copies: 1) }

        reachable = true
        await printer.refreshStatus()
        #expect(printer.status == .ready)
        await #expect(throws: KioskError.printerUnavailable(.offline)) { try await printer.print(composite(), copies: 1) }
        #expect(printer.status == .offline)
        #expect(printer.paperRemaining == 400)
    }

    @Test func runsOutOfPaperByItsOwnCount() async throws {
        let printer = AirPrintPhotoPrinter(defaults: defaults(), contact: { _ in true }, send: { _, _, _ in })
        printer.setPrinter(url: url, name: nil)
        printer.paperCapacity = 1
        await printer.refreshStatus()
        try await printer.print(composite(), copies: 1)
        #expect(printer.status == .outOfPaper)
        await printer.refreshStatus()
        #expect(printer.status == .outOfPaper)
        printer.paperReloaded()
        #expect(printer.status == .ready)
        #expect(printer.paperRemaining == 1)
        printer.setPrinter(url: nil, name: nil)
        #expect(!printer.isConfigured)
        #expect(printer.paperRemaining == nil)
    }

    @Test func picksFourBySixBorderlessPaper() {
        let full = { (w: CGFloat, h: CGFloat) in (size: CGSize(width: w, height: h), printable: CGRect(x: 0, y: 0, width: w, height: h)) }
        let bordered = { (w: CGFloat, h: CGFloat) in (size: CGSize(width: w, height: h), printable: CGRect(x: 12, y: 12, width: w - 24, height: h - 24)) }
        #expect(AirPrintPaper.choose([full(612, 792), bordered(288, 432), full(283.46, 419.53)]) == 2)
        #expect(AirPrintPaper.choose([full(612, 792), bordered(288, 432)]) == 1)
        #expect(AirPrintPaper.choose([full(612, 792), full(432, 288)]) == 1)
        #expect(AirPrintPaper.choose([full(612, 792), full(595, 842)]) == nil)
    }

    @Test func switchesBackendsAndRemembers() async throws {
        let store = defaults()
        let booth = BoothPrinter(ipp: IPPPhotoPrinter(defaults: store),
                                 airPrint: AirPrintPhotoPrinter(defaults: store, contact: { _ in true }, send: { _, _, _ in }),
                                 defaults: store)
        #expect(booth.backend == .ipp)
        #expect(!booth.isConfigured)
        #expect(!booth.statusIsLimited)
        #expect(booth.setBackend(.airPrint))
        #expect(booth.statusIsLimited)
        booth.airPrint.setPrinter(url: url, name: "Office")
        #expect(booth.isConfigured)
        await booth.airPrint.refreshStatus()
        #expect(booth.status == .ready)
        booth.paperCapacity = 30
        #expect(booth.ipp.paperCapacity == 30)
        booth.paperReloaded()
        #expect(booth.paperRemaining == 30)
        let job = AcceptedPrintJob(id: 1, printerURI: "ipp://selphy.local:631/ipp/print", name: "x", acceptedAt: Date())
        #expect(try await booth.resume(job) == .unknown)

        let reopened = BoothPrinter.saved(in: store)
        #expect(reopened.backend == .airPrint)
        reopened.airPrint.stopMonitoring()
        booth.airPrint.stopMonitoring()
    }
}
