import Foundation
import Testing
@testable import PhotoboothPOC

/// What a Print-Job asks for (`IPPJobTicket`), from what the printer says it supports.
struct IPPJobTicketTests {
    private func size(_ x: Int32, _ y: Int32, margins: Int32? = nil) -> [IPPAttribute] {
        var members = [IPPAttribute("media-size", .collection([IPPAttribute("x-dimension", .integer(x)),
                                                               IPPAttribute("y-dimension", .integer(y))]))]
        if let margins {
            members += ["media-top-margin", "media-bottom-margin", "media-left-margin", "media-right-margin"]
                .map { IPPAttribute($0, .integer(margins)) }
        }
        return members
    }

    private func choose(formats: [String] = [], supported: [String] = [], ready: [String] = [],
                        database: [[IPPAttribute]] = [], types: [String] = [], sources: [String] = [],
                        margins: [Bool?] = [nil, nil, nil, nil]) -> IPPJobTicket {
        IPPJobTicket.choose(formats: formats, mediaSupported: supported, mediaReady: ready, mediaColDatabase: database,
                            mediaColReady: [], typesSupported: types, sourcesSupported: sources, zeroMarginsSupported: margins)
    }

    @Test func aPrinterThatSaysNothingGetsAPlainFourBySix() {
        #expect(choose() == .fourBySix)
        #expect(IPPJobTicket.choose(from: IPPMessage(code: 0, requestID: 1, groups: [])) == .fourBySix)
    }

    /// The same media-col the booth sent before it read the printer's capabilities.
    @Test func theSelphyTicketIsTodaysJob() {
        let media = IPPValue.collection([
            IPPAttribute("media-size", .collection([IPPAttribute("x-dimension", .integer(10000)),
                                                    IPPAttribute("y-dimension", .integer(14800))])),
            IPPAttribute("media-top-margin", .integer(0)), IPPAttribute("media-bottom-margin", .integer(0)),
            IPPAttribute("media-left-margin", .integer(0)), IPPAttribute("media-right-margin", .integer(0)),
            IPPAttribute("media-type", .string("photographic", tag: 0x44)),
            IPPAttribute("media-source", .string("photo", tag: 0x44)),
        ])
        #expect(IPPJobTicket.selphy.jobAttributes == [
            IPPAttribute("media-col", media),
            IPPAttribute("print-scaling", .string("fill", tag: 0x44)),
            IPPAttribute("copies", .integer(1)),
            IPPAttribute("orientation-requested", .integer(3, tag: 0x23)),
        ])
    }

    @Test func aSelphyAdvertisingPostcardGetsTheSelphyTicket() {
        let ticket = choose(formats: ["image/urf", "image/jpeg", "image/pwg-raster"],
                            supported: ["jpn_hagaki_100x148mm", "om_card_54x86mm"], ready: ["jpn_hagaki_100x148mm"],
                            types: ["photographic"], sources: ["photo"], margins: [true, true, true, true])
        #expect(ticket == .selphy)
    }

    @Test func picksLoadedFourBySixBorderlessAndOnlySupportedTypes() {
        let ticket = choose(formats: ["image/jpeg", "application/pdf"],
                            supported: ["na_letter_8.5x11in", "na_index-4x6_4x6in", "jpn_hagaki_100x148mm"],
                            ready: ["na_index-4x6_4x6in"],
                            types: ["stationery", "photographic-glossy"], sources: ["main", "auto"],
                            margins: [true, true, true, true])
        #expect(ticket.mediaSize == .init(x: 10160, y: 15240))
        #expect(ticket.borderless)
        #expect(ticket.mediaType == "photographic-glossy")
        #expect(ticket.mediaSource == nil)
        #expect(ticket.problem == nil)
    }

    @Test func bordersStayWhenThePrinterCantPrintToTheEdge() {
        let ticket = choose(supported: ["na_index-4x6_4x6in"], margins: [false, true, true, true])
        #expect(ticket.mediaSize == .init(x: 10160, y: 15240))
        #expect(!ticket.borderless)
        // A media-col-database entry with no margins says the size can go borderless after all.
        let database = choose(database: [size(10160, 15240, margins: 300), size(15240, 10160, margins: 0)],
                              margins: [false, false, false, false])
        #expect(database.borderless)
    }

    @Test func noPhotoPaperFallsBackToThePrintersDefault() {
        let ticket = choose(formats: ["image/jpeg"], supported: ["na_letter_8.5x11in", "iso_a4_210x297mm"],
                            types: ["photographic"])
        #expect(ticket.mediaSize == nil)
        #expect(ticket.mediaType == nil)
        #expect(ticket.note != nil)
        #expect(ticket.problem == nil)
        #expect(ticket.jobAttributes.first?.name == "print-scaling")
    }

    @Test func aPrinterWithoutJPEGSaysSo() {
        let ticket = choose(formats: ["image/urf", "image/pwg-raster"])
        #expect(ticket.documentFormat == nil)
        #expect(ticket.problem?.contains("image/pwg-raster") == true)
    }

    @Test func readsPWGMediaNames() {
        #expect(IPPJobTicket.size(named: "na_index-4x6_4x6in") == .init(x: 10160, y: 15240))
        #expect(IPPJobTicket.size(named: "jpn_hagaki_100x148mm") == .postcard)
        #expect(IPPJobTicket.size(named: "custom_max_8.5x14in") == .init(x: 21590, y: 35560))
        #expect(IPPJobTicket.size(named: "photo") == nil)
    }

    // MARK: A CUPS queue for the DNP DS-RX1HS

    private func queueReply(_ media: [String], ready: [String] = [], formats: [String] = ["image/jpeg", "image/png"]) -> IPPMessage {
        var attributes = media.map { IPPAttribute("media-supported", .string($0, tag: 0x44)) }
        attributes += ready.map { IPPAttribute("media-ready", .string($0, tag: 0x44)) }
        attributes += formats.map { IPPAttribute("document-format-supported", .string($0, tag: 0x49)) }
        return IPPMessage(code: 0, requestID: 1, groups: [IPPGroup(tag: 4, attributes: attributes)])
    }

    /// Both names share one size, so the ticket has to carry the name the queue listed.
    @Test func aDNPQueueIsAskedForItsMediaByTheNameItListed() {
        let reply = queueReply(["om_w288h432_104.99x162.56mm", "om_w288h432-div2_104.99x162.56mm", "om_w432h576_152.4x203.2mm"])
        let photo = IPPJobTicket.choose(from: reply)
        #expect(photo.mediaName == "om_w288h432_104.99x162.56mm")
        #expect(!photo.cutsStrips)
        #expect(photo.jobAttributes.first == IPPAttribute("media", .string("om_w288h432_104.99x162.56mm", tag: 0x44)))
        #expect(!photo.jobAttributes.contains { $0.name == "media-col" })
        let strips = IPPJobTicket.choose(from: reply, kind: .strips)
        #expect(strips.mediaName == "om_w288h432-div2_104.99x162.56mm")
        #expect(strips.cutsStrips)
        #expect(strips.note == nil)
        #expect(strips.jobAttributes.first == IPPAttribute("media", .string("om_w288h432-div2_104.99x162.56mm", tag: 0x44)))
    }

    @Test func aDNPQueueListingPlainPPDNamesIsReadToo() {
        let reply = queueReply(["w288h432", "w288h432-div2", "w432h576"])
        #expect(IPPJobTicket.choose(from: reply).mediaName == "w288h432")
        #expect(IPPJobTicket.choose(from: reply, kind: .strips).mediaName == "w288h432-div2")
    }

    @Test func stripsPrintWholeAndTheOperatorIsToldWhenTheQueueListsNoCutMedia() {
        let reply = queueReply(["w288h432", "w432h576"])
        let strips = IPPJobTicket.choose(from: reply, kind: .strips)
        #expect(strips.mediaName == "w288h432")
        #expect(!strips.cutsStrips)
        #expect(strips.note?.contains("aren't cut") == true)
        #expect(IPPJobTicket.choose(from: reply).note == nil)
        // A printer that says nothing: stripped sheets print on 4×6 and say so as well.
        let silent = IPPJobTicket.choose(from: IPPMessage(code: 0, requestID: 1, groups: []), kind: .strips)
        #expect(silent.mediaName == nil && silent.note != nil)
    }

    @Test func aPrinterWithoutDNPMediaKeepsTheSizeRules() {
        let reply = queueReply(["na_index-4x6_4x6in", "jpn_hagaki_100x148mm"], ready: ["na_index-4x6_4x6in"])
        let ticket = IPPJobTicket.choose(from: reply)
        #expect(ticket.mediaName == nil)
        #expect(ticket.mediaSize == .init(x: 10160, y: 15240))
        #expect(IPPJobTicket.choose(from: queueReply(["jpn_hagaki_100x148mm"])).mediaSize == .postcard)
    }

    /// The Pi's real Get-Printer-Attributes reply (CUPS 2.4, Gutenprint 5.3.4, 2026-11-14): the 4×6 and the
    /// cut-in-half sheet collapse into one `custom_` entry, so neither name is listed.
    private func piReply(model: String = "Dai Nippon Printing DSRX1 - CUPS+Gutenprint v5.3.4",
                         deviceID: String = "MANUFACTURER:Dai Nippon Printing ;MODEL:DS-RX1;") -> IPPMessage {
        let media = ["custom_92.12x162.56mm_92.12x162.56mm", "custom_104.99x162.56mm_104.99x162.56mm",
                     "custom_130.39x162.56mm_130.39x162.56mm", "custom_162.56x181.02mm_162.56x181.02mm",
                     "custom_162.56x184.23mm_162.56x184.23mm", "custom_155.45x162.56mm_155.45x162.56mm",
                     "custom_162.56x206.25mm_162.56x206.25mm", "custom_162.56x211.5mm_162.56x211.5mm"]
        var reply = queueReply(media)
        reply.groups[0].attributes += [
            IPPAttribute("printer-make-and-model", .string(model, tag: 0x41)),
            IPPAttribute("printer-device-id", .string(deviceID, tag: 0x41)),
            IPPAttribute("media-default", .string("custom_104.99x162.56mm_104.99x162.56mm", tag: 0x44)),
        ]
        return reply
    }

    @Test func aGutenprintDNPQueueListingOnlyCustomSizesIsAskedForThePlainNames() {
        let strips = IPPJobTicket.choose(from: piReply(), kind: .strips)
        #expect(strips.mediaName == "w288h432-div2")
        #expect(strips.cutsStrips)
        #expect(strips.note == nil)
        #expect(strips.jobAttributes.first == IPPAttribute("media", .string("w288h432-div2", tag: 0x44)))
        let photo = IPPJobTicket.choose(from: piReply())
        #expect(photo.mediaName == "w288h432")
        #expect(!photo.cutsStrips)
        #expect(photo.note == nil)
        // The device ID alone is enough.
        #expect(IPPJobTicket.choose(from: piReply(model: "DNP"), kind: .strips).mediaName == "w288h432-div2")
    }

    /// The DS40's queue may call itself "DNP DS40" rather than "Dai Nippon Printing", and its device ID may use
    /// MFG/MDL keys. UNVERIFIED: not yet checked against a real DS40's reply.
    @Test func aDS40QueueIsAskedForTheCutStripsToo() {
        let byModel = piReply(model: "DNP DS40 - CUPS+Gutenprint v5.3.4", deviceID: "")
        #expect(IPPJobTicket.isGutenprintDNP(byModel))
        #expect(IPPJobTicket.choose(from: byModel, kind: .strips).mediaName == "w288h432-div2")
        #expect(IPPJobTicket.choose(from: byModel).mediaName == "w288h432")
        #expect(IPPJobTicket.isGutenprintDNP(piReply(model: "Dai Nippon Printing DS40 - CUPS+Gutenprint v5.3.4", deviceID: "")))
        #expect(IPPJobTicket.isGutenprintDNP(piReply(model: "Photo", deviceID: "MFG:Dai Nippon Printing;MDL:DS40;")))
        #expect(IPPJobTicket.isGutenprintDNP(piReply(model: "Photo", deviceID: "MFG:DNP;MDL:DS40;")))
        // A DNP name without Gutenprint isn't a Gutenprint queue.
        #expect(!IPPJobTicket.isGutenprintDNP(piReply(model: "DNP DS40", deviceID: "")))
    }

    @Test func anotherPrinterWithTheSameCustomSizesGetsNoDNPNames() {
        let reply = piReply(model: "Generic Photo - CUPS+Gutenprint v5.3.4", deviceID: "MANUFACTURER:Generic;MODEL:Photo;")
        let strips = IPPJobTicket.choose(from: reply, kind: .strips)
        #expect(strips.mediaName == nil)
        #expect(!strips.cutsStrips)
        #expect(strips.note?.contains("aren't cut") == true)
        #expect(IPPJobTicket.choose(from: reply).mediaName == nil)
    }

    @Test func aDNPQueueThatCantTakeJPEGSaysSo() {
        let reply = queueReply(["w288h432"], formats: ["application/pdf"])
        #expect(IPPJobTicket.choose(from: reply).problem?.contains("application/pdf") == true)
    }

    @Test func readsTheNameInsideAPWGMediaKeyword() {
        #expect(IPPJobTicket.mediaBaseName("om_w288h432-div2_104.99x162.56mm") == "w288h432-div2")
        #expect(IPPJobTicket.mediaBaseName("w288h432") == "w288h432")
        #expect(IPPJobTicket.mediaBaseName("na_index-4x6_4x6in") == "index-4x6")
    }
}
