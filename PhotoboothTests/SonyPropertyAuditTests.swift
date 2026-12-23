import XCTest
@testable import PhotoboothPOC

final class SonyPropertyAuditTests: XCTestCase {
    /// Three entries: an enum with a second (settable) list, a signed range, and a string.
    private func blob() -> Data {
        var d = Data()
        d.appendLE(UInt32(3)); d.appendLE(UInt32(0))
        // 0xD222 StillImageStoreDestination, u8, settable, enabled, default 0x11, current 0x01
        d.appendLE(UInt16(0xD222)); d.appendLE(UInt16(0x0002)); d.append(contentsOf: [1, 1, 0x11, 0x01])
        d.append(2); d.appendLE(UInt16(3)); d.append(contentsOf: [0x01, 0x11, 0x10])
        d.appendLE(UInt16(2)); d.append(contentsOf: [0x01, 0x11])
        // 0x5010 ExposureBiasCompensation, i16, settable, current -3, range -15...15 step 1
        d.appendLE(UInt16(0x5010)); d.appendLE(UInt16(0x0003)); d.append(contentsOf: [1, 1])
        d.appendLE(Int16(0)); d.appendLE(Int16(-3))
        d.append(1); d.appendLE(Int16(-15)); d.appendLE(Int16(15)); d.appendLE(Int16(1))
        // 0xD999 unknown string, read-only
        d.appendLE(UInt16(0xD999)); d.appendLE(UInt16(0xFFFF)); d.append(contentsOf: [0, 1])
        for _ in 0..<2 { d.append(3); [UInt16(0x41), 0x37, 0].forEach { d.appendLE($0) } }
        d.append(0)
        return d
    }

    func testParsesEveryEntryWithItsForm() {
        let table = SonyPropertyAudit.parse(blob())
        XCTAssertEqual(table.declared, 3)
        XCTAssertEqual(table.properties.map(\.code), [0xD222, 0x5010, 0xD999])

        let dest = table[0xD222]
        XCTAssertEqual(dest?.name, "Where photos are saved")
        XCTAssertEqual(dest?.writable, true)
        XCTAssertEqual(dest?.current.raw, 0x01)
        XCTAssertEqual(dest?.choices.compactMap(\.raw), [0x01, 0x11], "the settable list wins over the supported one")

        XCTAssertEqual(table[0x5010]?.current.description, "-3")
        XCTAssertEqual(table[0xD999]?.current, .string("A7"))
        XCTAssertEqual(table[0xD999]?.writable, false)
        XCTAssertEqual(table[0xD999]?.name, "Unknown 0xD999")
    }

    func testAlternativesStayInsideWhatTheCameraAccepts() throws {
        let table = SonyPropertyAudit.parse(blob())
        let dest = try XCTUnwrap(table[0xD222])
        XCTAssertEqual(SonyPropertyAudit.alternative(for: dest)?.raw, 0x11)
        XCTAssertEqual(SonyPropertyAudit.alternative(for: dest)?.payload, Data([0x11]))

        let bias = try XCTUnwrap(table[0x5010])
        XCTAssertEqual(SonyPropertyAudit.alternative(for: bias)?.description, "-2")
        XCTAssertEqual(SonyPropertyAudit.alternative(for: bias)?.payload, Data([0xFE, 0xFF]))
        var atMax = bias
        atMax.current = .integer(15, bytes: 2, signed: true)
        XCTAssertEqual(SonyPropertyAudit.alternative(for: atMax)?.description, "14")
    }

    func testStopsAtATruncatedEntry() {
        let table = SonyPropertyAudit.parse(blob().prefix(20))
        XCTAssertEqual(table.declared, 3)
        XCTAssertTrue(table.properties.isEmpty)
    }

    func testReadsFilenameAndSizeFromObjectInfo() {
        var info = Data(count: 52)
        info.replaceSubrange(8..<12, with: withUnsafeBytes(of: UInt32(11_000_000).littleEndian) { Data($0) })
        info.replaceSubrange(26..<30, with: withUnsafeBytes(of: UInt32(6000).littleEndian) { Data($0) })
        info.replaceSubrange(30..<34, with: withUnsafeBytes(of: UInt32(4000).littleEndian) { Data($0) })
        let name = "DSC01234.JPG"
        info.append(UInt8(name.utf16.count + 1))
        (name.utf16 + [0]).forEach { info.appendLE($0) }

        XCTAssertEqual(SonyPropertyAudit.filename(fromObjectInfo: info), "DSC01234.JPG")
        XCTAssertEqual(SonyPropertyAudit.pixelSize(fromObjectInfo: info)?.width, 6000)
        XCTAssertEqual(SonyPropertyAudit.pixelSize(fromObjectInfo: info)?.height, 4000)
        XCTAssertEqual(SonyPropertyAudit.compressedSize(fromObjectInfo: info), 11_000_000)
    }

    func testMarkdownTableListsEachSetting() {
        let md = SonyPropertyAudit.markdownTable(SonyPropertyAudit.parse(blob()))
        XCTAssertTrue(md.contains("| 0x5010 | Exposure compensation | 0x0003 | yes | 1 | -3 | -15 to 15, step 1 |"))
        XCTAssertTrue(md.contains("0x1, 0x11, 0x10 (settable now: 0x1, 0x11)"))
    }

    func testNeverWriteTestsButtonsOrFormat() {
        for code in [0xD2C1, 0xD2C2, 0xD2C8, 0xD2CA, 0xD2E2] as [UInt16] {
            XCTAssertFalse(SonyPropertyAudit.writeTestCodes.contains(code))
        }
    }

    /// The A7 III's real GetAllDevicePropData reply (dial on M, 2026-10-13, the author's camera).
    private let a7iiiBlob = Data(base64Encoded: """
        PAAAAAAAAAAEUAIAAQECAwIHAAIDBBATFBIFUAQAAQECAAIAAg8AAgAEABGAEIAGAAGAAoADgASABwAwgBKAIIAhgCKAB1AEAAAB
        //8YAQEAAP//AQAKUAQAAAIBAAWAAgYAAQACAASABYAGgAmAC1AEAAACAQABgAIGAAGAAoAEgAWAA4AGgAxQBAAAAAEAAwACCwAC
        AAEABAADAAUAAYADgDGAMoBBgEKADlAEAAACAQABAAIUAACAAgADAAQAAQBQgFGAUoBTgISAhYCGgIeABwARgBWAFIASgBOAF4AQ
        UAMAAAIAACwBAikAAACIE1wSlBHMEKAPdA6sDeQMuAuMCsQJ/AjQB6QG3AUUBegDvAL0ASwB1P4M/kT9GPzs+iT6XPkw+AT3PPZ0
        9Uj0HPNU8ozxYPA072zupO147BNQBAABAQEAAQACMgABABCAAgAVgBKABYADgASACIAJgAyADYAOgA+AN4M3hTeJV4NXhVeJd4N3
        hXeJEYMRhRGJIYMhhTGDMYU2gzaFNolWg1aFVol2g3aFdokQgxCFEIkggyCFMIMwhRiAKIAZgCmAANIDAAABAAAAAAIZAAAAuAuM
        CsQJ/AjQB6QG3AUUBegDvAL0ASwB1P4M/kT9GPzs+iT6XPkw+AT3PPZ09Uj0AdICAAEBAR8CDgABHxESExQVICEiIyQlJgPSAgAB
        AQQBAgMAAQIDDdIGAAAB/////30AAQABAAAAAP////8BAAAADtICAAACAQcCEAABAgMLCAkKBAwFDQYOBw8QD9IEAAEAfBUAAAHE
        CawmZAAR0gIAAQEBAQICAAECE9ICAAACAQECBgABAgMFBgce0gYAAAH///8A////AAJZAP///wAZAAAAMgAAAEAAAABQAAAAZAAA
        AH0AAACgAAAAyAAAAPoAAABAAQAAkAEAAPQBAACAAgAAIAMAAOgDAADiBAAAQAYAANAHAADECQAAgAwAAKAPAACIEwAAABkAAEAf
        AAAQJwAAADIAAIA+AAAgTgAAAGQAAAB9AABAnAAAAMgAAAD6AACAOAEAAJABAAD0AQAAcQIAACADAADoAwAA4gQAAEAGAP///wEZ
        AAABMgAAAUAAAAFQAAABZAAAAX0AAAGgAAAByAAAAfoAAAFAAQABkAEAAfQBAAGAAgABIAMAAegDAAHiBAABQAYAAdAHAAHECQAB
        gAwAAaAPAAGIEwABABkAAUAfAAEQJwABADIAAYA+AAEAZAABAMgAAQCQAQEAIAMBAEAGAf///wJkAAACyAAAApABAAIgAwACQAYA
        AoAMAAIAGQACADIAAgBkAAIAyAACAJABAgAgAwIAQAYCG9IEAAEBAIAAgAIRAACAAYACgAOABIAFgBCAIIAhgDCAQIBQgFGAUoBT
        gGCAkIAd0gIAAAIAAAEAAgEf0gIAAAEBAQICAAIBF9ICAAABAQECAgACARjSAQAAAv9kAf9kARnSAgAAAgEBAgIAAgHB0gQAgQEB
        AAEAAgIAAQACAMLSBACBAQEAAQACAgABAAIAw9IEAIEBAQABAAICAAEAAgDJ0gQAgQEBAAEAAgIAAQACAMjSBACBAQEAAQACAgAB
        AAIAEtICAAABAAABAA8BENICAAEBgMABpNwBHNICAAEBgMABpNwCItIEAAABAAARAAICAAEAEQAs0gQAAQEAAAEAAgcAAQACAAMA
        AQECAQMBBAEt0gIAAAIAAAIDAAABAi7SBAAAAgAAOwACAAAv0gQAAAIAAAAAAgAAMNIGAAACAAAAANYAQAECAAAx0gIAAQEAAQIC
        AAECMtIGAAEAAAAAANYAQAECAAAz0gIAAAEAAQICAAABNdICAAAAAAACAgAAATbSAgAAAQABAgIAAAFP0gIAAQEAAQICAAIBUNIC
        AAACAAACAgAAASHSAgABAQABAgMAAAECFNIGAAAB/////wD4CQIBAAAAAP////8BAAAAFdIEAAABAAAAAAEAAP//AQDF0gQAgwEB
        AAEAAgIAAQACAMfSBACBAQEAAQACAgABAAIAy9IEAIEBAQABAAICAAEAAgDM0gQAgQEBAAEAAgIAAQACAM3SBACBAQEAAQACAgAB
        AAIAztIEAIEBAQABAAICAAEAAgDP0gQAgQEBAAEAAgIAAQACANDSBACBAQEAAQACAgABAAIA0tIEAIEBAQABAAICAAEAAgDT0gQA
        gQEBAAEAAgIAAQACANTSBACBAQEAAQACAgABAAIA0dIDAIIBAAAAAAH5/wcAAQA=
        """, options: .ignoreUnknownCharacters)!

    func testParsesTheA7IIIsRealReply() throws {
        let table = SonyPropertyAudit.parse(a7iiiBlob)
        XCTAssertEqual(table.declared, 60)
        XCTAssertEqual(table.properties.count, 60)
        let dest = try XCTUnwrap(table[0xD222])
        XCTAssertEqual(dest.current.raw, 0x11, "PC+Camera")
        XCTAssertFalse(dest.writable, "set in the camera menu, not over USB")
        XCTAssertEqual(dest.choices.compactMap(\.raw), [0x01, 0x11])
        XCTAssertEqual(table[0xD218]?.current.description, "100", "battery percent")
        XCTAssertEqual(table[0x5005]?.writable, true, "white balance")
        XCTAssertEqual(table[0xD21E]?.writable, false, "ISO")
        // The kiosk's own parser reads the same reply.
        XCTAssertEqual(PTP.parseSonyProps(a7iiiBlob).parsed, 60)
    }

    // MARK: - What the kiosk reads (SonyMainCamera)

    func testMainCameraReadsBatteryDialAndSaveDestinationFromTheA7IIIsReply() {
        let readings = SonyMainCamera.readings(fromProps: a7iiiBlob)
        XCTAssertEqual(readings.batteryPercent, 100)
        XCTAssertEqual(readings.dialMode, .manual, "the audit ran with the dial on M")
        XCTAssertEqual(readings.savesToCard, true, "PC+Camera")
        XCTAssertEqual(readings.singleShotDrive, true, "the audit's body was in Single drive")
    }

    func testMainCameraReadsPCOnlyAndLeavesUnreportedSettingsNil() {
        // The synthetic blob reports 0xD222 at 0x01 (PC only) and no battery or dial.
        let readings = SonyMainCamera.readings(fromProps: blob())
        XCTAssertEqual(readings.savesToCard, false)
        XCTAssertNil(readings.batteryPercent)
        XCTAssertNil(readings.dialMode)
        XCTAssertNil(readings.singleShotDrive)
        XCTAssertEqual(SonyMainCamera.readings(fromProps: Data()), SonyMainCamera.Readings())
    }

    func testDialModesAndSaveDestinations() {
        XCTAssertEqual(SonyMainCamera.dialMode(0x1), .manual)
        XCTAssertEqual(SonyMainCamera.dialMode(0x2), .program)
        XCTAssertEqual(SonyMainCamera.dialMode(0x3), .aperturePriority)
        XCTAssertEqual(SonyMainCamera.dialMode(0x4), .shutterPriority)
        XCTAssertEqual(SonyMainCamera.dialMode(0x8000), .other)
        XCTAssertEqual(SonyMainCamera.savesToCard(0x11), true)
        XCTAssertEqual(SonyMainCamera.savesToCard(0x10), true)
        XCTAssertEqual(SonyMainCamera.savesToCard(0x01), false)
        XCTAssertNil(SonyMainCamera.savesToCard(0x00))
    }

    func testOnlySingleDriveIsSingle() {
        XCTAssertTrue(SonyMainCamera.singleShotDrive(0x0001))
        // 0x8015 is what the booth's camera reported on 2026-11-01, when every Shot began making a burst.
        for raw: UInt64 in [0x0002, 0x8010, 0x8012, 0x8015, 0x8004] {
            XCTAssertFalse(SonyMainCamera.singleShotDrive(raw), "0x\(String(raw, radix: 16))")
        }
    }

    func testCardFilenameFromTheA7IIIsObjectInfo() {
        // ObjectInfo as the A7 III sends it: width and height 0, then the card filename.
        var info = Data(count: 52)
        info.replaceSubrange(4..<6, with: withUnsafeBytes(of: UInt16(0x3801).littleEndian) { Data($0) })
        let name = "DSC02860.JPG"
        info.append(UInt8(name.utf16.count + 1))
        (name.utf16 + [0]).forEach { info.appendLE($0) }
        info.append(contentsOf: [0, 0, 0]) // empty capture date, modification date, keywords

        XCTAssertEqual(SonyPropertyAudit.filename(fromObjectInfo: info), "DSC02860.JPG")
        XCTAssertEqual(SonyPropertyAudit.pixelSize(fromObjectInfo: info)?.width, 0)
        XCTAssertNil(SonyPropertyAudit.filename(fromObjectInfo: Data()), "a failed ObjectInfo has no filename")
    }
}
