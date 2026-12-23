import Foundation

/// What a Print-Job asks for, chosen from what the printer says it supports in its
/// Get-Printer-Attributes reply. A printer that says nothing (before its first poll) gets the
/// plain 4×6 borderless ticket. A CUPS queue for a DNP printer (Gutenprint: the DS40, the DS-RX1HS) is asked for its media
/// by name, because its 4×6 and its cut-in-half 2×6 two-up share one size.
struct IPPJobTicket: Equatable {
    struct MediaSize: Equatable {
        /// Hundredths of a millimetre, portrait (x < y), as IPP sends them.
        let x: Int
        let y: Int
        func matches(_ other: MediaSize) -> Bool { abs(x - other.x) <= 100 && abs(y - other.y) <= 100 }
        static let postcard = MediaSize(x: 10000, y: 14800)
        static let fourBySix = MediaSize(x: 10160, y: 15240)
        static let metric4x6 = MediaSize(x: 10000, y: 15000)
        /// Photo sizes the booth's 1200×1800 Composite fills, best first.
        static let preferred = [fourBySix, postcard, metric4x6]
    }

    /// Nil when the printer takes none of the formats the booth sends.
    let documentFormat: String?
    /// Nil to leave paper to the printer's default.
    let mediaSize: MediaSize?
    let borderless: Bool
    let mediaType: String?
    let mediaSource: String?
    /// Why the booth can't print to this printer, for Printer settings and the Status dashboard.
    let problem: String?
    /// Something the Operator should know that doesn't stop printing.
    var note: String?
    /// The printer's own name for the media, sent as the `media` keyword instead of a `media-col`
    /// (`w288h432` for a DNP 4×6, `w288h432-div2` for the sheet it cuts in half). Nil otherwise.
    var mediaName: String?
    /// The sheet is cut into two 2×6 strips: set only when the printer listed its cut-in-half media or is a
    /// Gutenprint DNP queue.
    var cutsStrips = false

    /// A plain borderless 4×6, for a printer that hasn't said what it has.
    static let fourBySix = IPPJobTicket(documentFormat: "image/jpeg", mediaSize: .fourBySix, borderless: true,
                                        mediaType: nil, mediaSource: nil, problem: nil, note: nil)

    /// What the Canon SELPHY CP1500 asked for: 100×148 mm borderless photo paper. Kept for a printer
    /// that lists postcard media; the booth no longer starts from it.
    static let selphy = IPPJobTicket(documentFormat: "image/jpeg", mediaSize: .postcard, borderless: true,
                                     mediaType: "photographic", mediaSource: "photo", problem: nil, note: nil)

    var jobAttributes: [IPPAttribute] {
        var media: [IPPAttribute] = []
        if let mediaSize {
            media.append(IPPAttribute("media-size", .collection([
                IPPAttribute("x-dimension", .integer(Int32(mediaSize.x))),
                IPPAttribute("y-dimension", .integer(Int32(mediaSize.y))),
            ])))
            if borderless {
                media += ["media-top-margin", "media-bottom-margin", "media-left-margin", "media-right-margin"]
                    .map { IPPAttribute($0, .integer(0)) }
            }
        }
        if let mediaType { media.append(IPPAttribute("media-type", .string(mediaType, tag: 0x44))) }
        if let mediaSource { media.append(IPPAttribute("media-source", .string(mediaSource, tag: 0x44))) }
        // UNVERIFIED (needs the printer): photographic/photo media-col and fill produce borderless output.
        let mediaAttributes = mediaName.map { [IPPAttribute("media", .string($0, tag: 0x44))] }
            ?? (media.isEmpty ? [] : [IPPAttribute("media-col", .collection(media))])
        return mediaAttributes + [
            IPPAttribute("print-scaling", .string("fill", tag: 0x44)),
            IPPAttribute("copies", .integer(1)),
            IPPAttribute("orientation-requested", .integer(3, tag: 0x23)),
        ]
    }

    /// Gutenprint's 4×6 page sizes for its DNP printers, the DS40 and the DS-RX1 among them (PPD names). One
    /// size, two names: only the name says whether the printer cuts the sheet in half.
    static let cupsPhotoName = "w288h432"
    static let cupsStripName = "w288h432-div2"

    /// The name inside a PWG media keyword (`om_w288h432-div2_105x163mm` is `w288h432-div2`), or the
    /// keyword itself when it isn't of that shape.
    static func mediaBaseName(_ keyword: String) -> String {
        let parts = keyword.split(separator: "_", omittingEmptySubsequences: false)
        return parts.count == 3 ? String(parts[1]) : keyword
    }

    /// Whether the reply is from a CUPS + Gutenprint queue for a DNP printer. CUPS 2.4 lists its media as
    /// `custom_104.99x162.56mm_…` only, but the queue still takes the PPD names as the `media` keyword
    /// (checked on the DS-RX1HS, 2026-11-14). The RX1HS's queue read "Dai Nippon Printing DSRX1"; Gutenprint and
    /// OpenPrinting also file DNP printers under "DNP" ("DNP DS40"), so either name counts.
    /// UNVERIFIED (needs the DS40): the DS40 queue's make-and-model and device ID.
    static func isGutenprintDNP(_ reply: IPPMessage) -> Bool {
        let model = reply.values("printer-make-and-model").compactMap(\.text).first ?? ""
        let deviceID = reply.values("printer-device-id").compactMap(\.text).first ?? ""
        let dnpModels = ["Dai Nippon Printing", "DNP", "DSRX1", "DS-RX1", "DS40"]
        let gutenprintDNP = model.contains("CUPS+Gutenprint") && dnpModels.contains { model.localizedCaseInsensitiveContains($0) }
        let dnpDevice = ["MANUFACTURER:Dai Nippon Printing", "MFG:Dai Nippon Printing", "MANUFACTURER:DNP", "MFG:DNP"]
            .contains { deviceID.localizedCaseInsensitiveContains($0) }
        return gutenprintDNP || dnpDevice
    }

    /// The ticket for a printer's Get-Printer-Attributes reply, for a whole 4×6 or, with `.strips`, a
    /// sheet that should be cut in half. A queue that lists Gutenprint's DNP media is asked for them by
    /// the keyword it listed, and a Gutenprint DNP queue that doesn't list them by their plain names; any
    /// other printer gets the 4×6 it lists (strips are then printed whole).
    static func choose(from reply: IPPMessage, kind: PrintSheetKind = .photo) -> IPPJobTicket {
        var ticket = chooseBySize(from: reply)
        let listed = ["media-supported", "media-ready", "media-default"].flatMap { reply.values($0).compactMap(\.text) }
        let dnp = isGutenprintDNP(reply)
        let photo = listed.first { mediaBaseName($0) == cupsPhotoName } ?? (dnp ? cupsPhotoName : nil)
        let strips = listed.first { mediaBaseName($0) == cupsStripName } ?? (dnp ? cupsStripName : nil)
        if kind == .strips, let strips {
            ticket.mediaName = strips
            ticket.cutsStrips = true
        } else if let photo {
            ticket.mediaName = photo
        }
        // The size rules can't read a DNP queue's 105×163 mm pages, so their "no 4×6 listed" note is wrong here.
        if ticket.mediaName != nil { ticket.note = nil }
        if kind == .strips, strips == nil {
            ticket.note = "This printer lists no 2×6 cut media, so Photo strips print on a whole 4×6 sheet and aren't cut."
        }
        return ticket
    }

    /// The ticket from the sizes a printer lists.
    private static func chooseBySize(from reply: IPPMessage) -> IPPJobTicket {
        let texts = { (name: String) in reply.values(name).compactMap(\.text) }
        let collections = { (name: String) -> [[IPPAttribute]] in
            reply.values(name).compactMap { if case .collection(let members) = $0 { return members }; return nil }
        }
        return choose(formats: texts("document-format-supported"),
                      mediaSupported: texts("media-supported"), mediaReady: texts("media-ready"),
                      mediaColDatabase: collections("media-col-database"), mediaColReady: collections("media-col-ready"),
                      typesSupported: texts("media-type-supported"), sourcesSupported: texts("media-source-supported"),
                      zeroMarginsSupported: ["top", "bottom", "left", "right"].map { side -> Bool? in
                          let values = reply.values("media-\(side)-margin-supported").compactMap(\.int)
                          return values.isEmpty ? nil : values.contains(0)
                      })
    }

    /// `zeroMarginsSupported`: per side, whether 0 is listed (nil when the printer doesn't say).
    static func choose(formats: [String], mediaSupported: [String], mediaReady: [String],
                       mediaColDatabase: [[IPPAttribute]], mediaColReady: [[IPPAttribute]],
                       typesSupported: [String], sourcesSupported: [String],
                       zeroMarginsSupported: [Bool?]) -> IPPJobTicket {
        let advertisesMedia = !mediaSupported.isEmpty || !mediaColDatabase.isEmpty || !mediaColReady.isEmpty
        let format = formats.isEmpty || formats.contains("image/jpeg") ? "image/jpeg" : nil
        let problem = format == nil
            ? "This printer doesn't take JPEG photos (it takes \(formats.joined(separator: ", "))). Choose AirPrint on the Printer page."
            : nil
        guard advertisesMedia else {
            return IPPJobTicket(documentFormat: format, mediaSize: fourBySix.mediaSize, borderless: true,
                                mediaType: nil, mediaSource: nil, problem: problem, note: nil)
        }

        let ready = mediaReady.compactMap(Self.size(named:)) + mediaColReady.compactMap(Self.size(in:))
        let supported = mediaSupported.compactMap(Self.size(named:)) + mediaColDatabase.compactMap(Self.size(in:)) + ready
        let wanted = MediaSize.preferred.first { want in ready.contains { $0.matches(want) } }
            ?? MediaSize.preferred.first { want in supported.contains { $0.matches(want) } }
        // Ask for the printer's own figure for the size, so a 4×6 isn't refused for being 0.4 mm off.
        let exact = wanted.flatMap { want in (ready + supported).first { $0.matches(want) } }

        let zeroEverySide = zeroMarginsSupported.allSatisfy { $0 ?? true }
        let borderlessEntry = (mediaColReady + mediaColDatabase).contains { members in
            guard let entry = Self.size(in: members), let exact, entry.matches(exact) else { return false }
            let margins = ["media-top-margin", "media-bottom-margin", "media-left-margin", "media-right-margin"]
                .compactMap { name in members.first { $0.name == name }?.values.first?.int }
            return margins.count == 4 && margins.allSatisfy { $0 == 0 }
        }
        let type = typesSupported.first { $0 == "photographic" } ?? typesSupported.first { $0.hasPrefix("photographic") }
        let source = sourcesSupported.first { $0 == "photo" }
        return IPPJobTicket(documentFormat: format, mediaSize: exact, borderless: exact != nil && (zeroEverySide || borderlessEntry),
                            mediaType: exact == nil ? nil : type, mediaSource: exact == nil ? nil : source, problem: problem,
                            note: exact == nil ? "No 4×6 photo paper listed; Prints use the printer's default paper." : nil)
    }

    /// Builds a Print-Job ticket for an explicit `PrintPaperSize` chosen by the Operator (manual photo print),
    /// keeping the printer's supported document format, media type and media source from `base`.
    static func forPaperSize(_ paperSize: PrintPaperSize, base: IPPJobTicket) -> IPPJobTicket {
        IPPJobTicket(documentFormat: base.documentFormat,
                     mediaSize: paperSize.ippMediaSize,
                     borderless: paperSize.borderless,
                     mediaType: base.mediaType,
                     mediaSource: base.mediaSource,
                     problem: base.problem,
                     note: nil,
                     mediaName: paperSize.mediaName,
                     cutsStrips: false)
    }

    /// The size in a PWG self-describing media name, such as `na_index-4x6_4x6in` or `jpn_hagaki_100x148mm`.
    static func size(named name: String) -> MediaSize? {
        guard let last = name.split(separator: "_").last else { return nil }
        let unit: Double
        let body: Substring
        if last.hasSuffix("mm") { unit = 100; body = last.dropLast(2) }
        else if last.hasSuffix("in") { unit = 2540; body = last.dropLast(2) }
        else { return nil }
        let parts = body.split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2 else { return nil }
        let a = Int((parts[0] * unit).rounded()), b = Int((parts[1] * unit).rounded())
        return MediaSize(x: min(a, b), y: max(a, b))
    }

    /// The `media-size` in a `media-col` entry.
    static func size(in members: [IPPAttribute]) -> MediaSize? {
        guard case .collection(let size)? = members.first(where: { $0.name == "media-size" })?.values.first,
              let x = size.first(where: { $0.name == "x-dimension" })?.values.first?.int,
              let y = size.first(where: { $0.name == "y-dimension" })?.values.first?.int else { return nil }
        return MediaSize(x: min(x, y), y: max(x, y))
    }
}
