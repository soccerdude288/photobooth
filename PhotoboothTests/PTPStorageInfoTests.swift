import XCTest
@testable import PhotoboothPOC

/// Decoding the standard PTP storage replies the camera settings audit records.
final class PTPStorageInfoTests: XCTestCase {
    private func ptpString(_ s: String) -> Data {
        guard !s.isEmpty else { return Data([0]) }
        let units = Array(s.utf16) + [0]
        var d = Data([UInt8(units.count)])
        units.forEach { d.appendLE($0) }
        return d
    }

    /// A 64 GB SD card in slot 1: removable RAM, DCF, read-write, 1234 images left.
    private func cardIn() -> Data {
        var d = Data()
        d.appendLE(UInt16(4)); d.appendLE(UInt16(3)); d.appendLE(UInt16(0))
        d.appendLE(UInt64(63_864_569_856)); d.appendLE(UInt64(58_301_399_040)); d.appendLE(UInt32(1234))
        d.append(ptpString("SD Card Slot 1"))
        d.append(ptpString("NO NAME"))
        return d
    }

    func testDecodesAStorageInfoDataset() throws {
        let info = try XCTUnwrap(PTPStorageInfo(cardIn()))
        XCTAssertEqual(info, PTPStorageInfo(storageType: 4, filesystemType: 3, accessCapability: 0,
                                            maxCapacity: 63_864_569_856, freeSpaceInBytes: 58_301_399_040,
                                            freeSpaceInImages: 1234, storageDescription: "SD Card Slot 1",
                                            volumeLabel: "NO NAME"))
        XCTAssertEqual(info.storageTypeName, "Removable RAM")
        XCTAssertEqual(info.accessName, "read-write")
        XCTAssertEqual(info.freeImagesText, "1234")
    }

    func testEmptyStringsAndUnreportedImages() throws {
        var d = Data()
        d.appendLE(UInt16(0)); d.appendLE(UInt16(0)); d.appendLE(UInt16(0))
        d.appendLE(UInt64(0)); d.appendLE(UInt64(0)); d.appendLE(UInt32(0xFFFF_FFFF))
        d.append(contentsOf: [0, 0])
        let info = try XCTUnwrap(PTPStorageInfo(d))
        XCTAssertEqual(info.storageDescription, "")
        XCTAssertEqual(info.volumeLabel, "")
        XCTAssertEqual(info.freeImagesText, "not reported")
        XCTAssertEqual(info.storageTypeName, "undefined (0x0000)")
    }

    func testTruncatedRepliesDecodeToNil() {
        let full = cardIn()
        XCTAssertNil(PTPStorageInfo(full.prefix(25)), "fixed fields cut short")
        XCTAssertNil(PTPStorageInfo(full.prefix(26)), "no description")
        XCTAssertNil(PTPStorageInfo(full.prefix(full.count - 1)), "volume label cut short")
        XCTAssertNil(PTPStorageInfo(Data()))
    }

    /// A reply sliced out of a larger buffer (non-zero startIndex) decodes the same.
    func testDecodesASlice() throws {
        let padded = Data([0xAA, 0xBB, 0xCC]) + cardIn()
        let slice = padded[3...]
        XCTAssertNotEqual(slice.startIndex, 0)
        XCTAssertEqual(try XCTUnwrap(PTPStorageInfo(slice)).freeSpaceInImages, 1234)

        var ids = Data([0xFF])
        ids.appendLE(UInt32(1)); ids.appendLE(UInt32(0x0001_0001))
        XCTAssertEqual(PTPStorageInfo.storageIDs(from: ids[1...]), [0x0001_0001])
    }

    func testStorageIDs() {
        var d = Data()
        d.appendLE(UInt32(2)); d.appendLE(UInt32(0x0001_0001)); d.appendLE(UInt32(0x0002_0000))
        let ids = PTPStorageInfo.storageIDs(from: d)
        XCTAssertEqual(ids, [0x0001_0001, 0x0002_0000])
        XCTAssertEqual(ids?.map(PTPStorageInfo.isPresent), [true, false], "logical store 0 is an empty slot")

        var empty = Data(); empty.appendLE(UInt32(0))
        XCTAssertEqual(PTPStorageInfo.storageIDs(from: empty), [])
        XCTAssertNil(PTPStorageInfo.storageIDs(from: d.prefix(8)), "count says 2, one ID present")
        XCTAssertNil(PTPStorageInfo.storageIDs(from: Data([1, 0])))
    }

    func testNamesStorageResponseCodes() {
        XCTAssertEqual(PTPStorageInfo.responseName(0x2013), "StoreNotAvailable")
        XCTAssertEqual(PTPStorageInfo.responseName(0x2008), "InvalidStorageID")
        XCTAssertEqual(PTPStorageInfo.responseName(0x2001), "OK")
    }
}
