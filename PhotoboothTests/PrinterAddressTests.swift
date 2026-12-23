import Foundation
import Testing
@testable import PhotoboothPOC

/// Printer addresses (`PrinterAddress`): what Printer settings accepts, what discovery builds, and
/// the move from a saved host to a saved URI.
struct PrinterAddressTests {
    @Test func aBareHostIsTheSelphysExactURI() throws {
        // Accepted jobs saved before full URIs compare against this string (`IPPPhotoPrinter.resume`).
        let address = try #require(PrinterAddress(parsing: " selphy.local "))
        #expect(address.uri == "ipp://selphy.local:631/ipp/print")
        #expect(address.httpURL.absoluteString == "http://selphy.local:631/ipp/print")
        #expect(address.uri == IPPClient(host: "selphy.local").printerURI)
        #expect(address.displayText == "selphy.local")
        #expect(address.paperKey == "ipp.paperRemaining.selphy.local")
        #expect(PrinterAddress(parsing: "192.168.1.20")?.uri == "ipp://192.168.1.20:631/ipp/print")
    }

    @Test func fullURLsKeepSchemePortAndPath() throws {
        let queue = try #require(PrinterAddress(parsing: "ipp://mac.local:631/printers/Office_Printer"))
        #expect(queue.path == "/printers/Office_Printer")
        #expect(queue.displayText == queue.uri)
        #expect(queue.paperKey == "ipp.paperRemaining.ipp://mac.local:631/printers/Office_Printer")

        let secure = try #require(PrinterAddress(parsing: "ipps://printer.local:443/ipp/print"))
        #expect(secure.scheme == .ipps)
        #expect(secure.port == 443)
        #expect(secure.httpURL.absoluteString == "https://printer.local:443/ipp/print")

        #expect(PrinterAddress(parsing: "ipps://printer.local")?.uri == "ipps://printer.local:631/ipp/print")
        #expect(PrinterAddress(parsing: "printer.local:8631")?.uri == "ipp://printer.local:8631/ipp/print")
        #expect(PrinterAddress(parsing: "http://printer.local:631/ipp/print")?.scheme == .ipp)
    }

    @Test func rejectsWhatIsntAPrinter() {
        for text in ["", "  ", "bad/host", "two words", "ftp://printer.local", "ipp://", "ipp://user@printer.local",
                     "ipp://printer.local/ipp/print?x=1", "printer.local:99999"] {
            #expect(PrinterAddress(parsing: text) == nil, "\(text)")
        }
    }

    @MainActor @Test func movesASavedHostToASavedURI() {
        let defaults = UserDefaults(suiteName: "PrinterAddress-\(UUID().uuidString)")!
        #expect(PrinterAddress.saved(in: defaults) == nil)
        defaults.set("selphy.local", forKey: "printerHost")
        defaults.set(5, forKey: "ipp.paperRemaining.selphy.local")
        #expect(PrinterAddress.saved(in: defaults)?.uri == "ipp://selphy.local:631/ipp/print")
        #expect(defaults.string(forKey: "printerURI") == "ipp://selphy.local:631/ipp/print")
        #expect(defaults.string(forKey: "printerHost") == nil)
        // The cassette count saved under the host carries over.
        #expect(IPPPhotoPrinter.saved(in: defaults).paperRemaining == 5)
        PrinterAddress.save(nil, in: defaults)
        #expect(PrinterAddress.saved(in: defaults) == nil)
    }

    @Test func discoveryReadsTheResourcePath() {
        let rp = { (path: String) in ["rp": Data(path.utf8)] }
        #expect(PrinterAddress.discovered(host: "mac.local", port: 631, serviceType: "_ipp._tcp.", txt: rp("printers/Office")).uri
                == "ipp://mac.local:631/printers/Office")
        #expect(PrinterAddress.discovered(host: "selphy.local", port: 443, serviceType: "_ipps._tcp.", txt: rp("ipp/print")).uri
                == "ipps://selphy.local:443/ipp/print")
        #expect(PrinterAddress.discovered(host: "old.local", port: 631, serviceType: "_ipp._tcp.", txt: [:]).uri
                == "ipp://old.local:631/ipp/print")
    }

    @MainActor @Test func discoveryListsEachPrinterOnceCanonFirst() {
        typealias Found = PrinterDiscovery.FoundPrinter
        let merged = PrinterDiscovery.merge([
            Found(name: "Office", type: "_ipps._tcp", domain: "local."),
            Found(name: "Canon SELPHY CP1500", type: "_ipps._tcp", domain: "local."),
            Found(name: "Canon SELPHY CP1500", type: "_ipp._tcp", domain: "local."),
        ])
        #expect(merged.map(\.name) == ["Canon SELPHY CP1500", "Office"])
        #expect(merged.map(\.type) == ["_ipp._tcp", "_ipps._tcp"])
    }

    @Test func ippsRemembersTheFirstCertificateAndRefusesAnother() {
        let defaults = UserDefaults(suiteName: "PrinterTrust-\(UUID().uuidString)")!
        let trust = PrinterTrust(host: "printer.local", port: 443, defaults: defaults)
        #expect(trust.pinnedDigest == nil)
        #expect(trust.accept(leafDigest: "aa"))
        #expect(trust.pinnedDigest == "aa")
        #expect(trust.accept(leafDigest: "aa"))
        #expect(!trust.certificateMismatch)
        #expect(!trust.accept(leafDigest: "bb"))
        #expect(trust.certificateMismatch)
        #expect(trust.pinnedDigest == "aa")
        // Forget certificate: the next one is remembered instead.
        trust.forget()
        #expect(!trust.certificateMismatch)
        #expect(trust.accept(leafDigest: "bb"))
        #expect(trust.pinnedDigest == "bb")
        #expect(PrinterTrust(host: "PRINTER.local", port: 443, defaults: defaults).pinnedDigest == "bb")
        #expect(PrinterTrust(host: "printer.local", port: 631, defaults: defaults).pinnedDigest == nil)
    }

    @MainActor @Test func onlyIppsPrintersPin() {
        let defaults = UserDefaults(suiteName: "PrinterTrust-\(UUID().uuidString)")!
        #expect(IPPClient(address: PrinterAddress(parsing: "ipps://printer.local:443")!, defaults: defaults).trust?.host == "printer.local")
        #expect(IPPClient(address: PrinterAddress(parsing: "printer.local")!, defaults: defaults).trust == nil)
    }

    @MainActor @Test func aNewPrinterAddressForgetsTheCertificate() {
        let defaults = UserDefaults(suiteName: "PrinterTrust-\(UUID().uuidString)")!
        let printer = IPPPhotoPrinter(defaults: defaults)
        #expect(printer.setAddress("ipps://printer.local:443/ipp/print"))
        let key = PrinterTrust.pinKey(host: "printer.local", port: 443)
        defaults.set("aa", forKey: key)
        #expect(printer.hasPinnedCertificate)
        // Saving the same printer again keeps what it remembered.
        #expect(printer.setAddress("ipps://printer.local:443/ipp/print"))
        #expect(defaults.string(forKey: key) == "aa")
        printer.forgetCertificate()
        #expect(defaults.string(forKey: key) == nil)
        defaults.set("aa", forKey: key)
        #expect(printer.setAddress("other.local"))
        #expect(defaults.string(forKey: key) == nil)
        #expect(!printer.certificateMismatch)
        printer.setAddress(nil)
    }
}
