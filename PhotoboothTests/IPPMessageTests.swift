import Foundation
import Testing
@testable import PhotoboothPOC

struct IPPMessageTests {
    @Test func handBuiltPrinterResponse() throws {
        // IPP 2.0, successful response, request 1, printer-state=idle and reason=none.
        let bytes: [UInt8] = [
            2, 0, 0, 0, 0, 0, 0, 1,
            4,
            0x23, 0, 13, 112,114,105,110,116,101,114,45,115,116,97,116,101, 0, 4, 0,0,0,3,
            0x44, 0, 21, 112,114,105,110,116,101,114,45,115,116,97,116,101,45,114,101,97,115,111,110,115,
            0, 4, 110,111,110,101,
            3
        ]
        let decoded = try IPPMessage.decode(Data(bytes))
        #expect(decoded.values("printer-state").first?.int == 3)
        #expect(decoded.values("printer-state-reasons").first?.text == "none")
        #expect(decoded.encode() == Data(bytes))
    }

    @Test func collectionAndUnknownTagRoundTrip() throws {
        let message = IPPMessage(code: 2, requestID: 43, groups: [
            IPPGroup(tag: 1, attributes: [IPPAttribute("attributes-charset", .string("utf-8", tag: 0x47))]),
            IPPGroup(tag: 2, attributes: [IPPAttribute("media-col", .collection([
                IPPAttribute("media-size", .collection([
                    IPPAttribute("x-dimension", .integer(10000)),
                    IPPAttribute("y-dimension", .integer(14800)),
                ])),
                IPPAttribute("media-left-margin", .integer(0)),
            ])), IPPAttribute("future-attribute", .raw(0x7f, Data([0, 255])))])
        ], document: Data([0xff, 0xd8]))
        #expect(try IPPMessage.decode(message.encode()) == message)
    }

    @Test func canonicalSupplyExcerptKeepsUnknownLevel() throws {
        // Canon dump: printer-supply=...type=inkRibbon;unit=sheets;maxcapacity=36;level=-2.
        let value = "type=inkRibbon;unit=sheets;maxcapacity=36;level=-2"
        let message = IPPMessage(code: 0, requestID: 1, groups: [
            IPPGroup(tag: 4, attributes: [IPPAttribute("printer-supply", .string(value, tag: 0x42))])
        ])
        #expect(try IPPMessage.decode(message.encode()).values("printer-supply").first?.text == value)
    }
}
