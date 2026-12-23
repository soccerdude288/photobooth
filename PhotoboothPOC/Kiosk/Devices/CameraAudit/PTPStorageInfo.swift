import Foundation

/// Standard PTP storage queries for the camera settings audit:
/// GetStorageIDs (`0x1004`) and GetStorageInfo (`0x1005`), ISO 15740 / PTP 1.0
/// §5.5.3. Here rather than in `PTP.swift`, which stays unchanged.
struct PTPStorageInfo: Equatable, Sendable {
    static let getStorageIDs: UInt16 = 0x1004
    static let getStorageInfo: UInt16 = 0x1005
    /// FreeSpaceInImages when the device doesn't use it.
    static let imagesNotReported: UInt32 = 0xFFFF_FFFF

    var storageType: UInt16
    var filesystemType: UInt16
    var accessCapability: UInt16
    var maxCapacity: UInt64
    var freeSpaceInBytes: UInt64
    var freeSpaceInImages: UInt32
    var storageDescription: String
    var volumeLabel: String

    /// GetStorageIDs' reply: a PTP array of u32 (count, then the IDs). Nil when truncated.
    static func storageIDs(from data: Data) -> [UInt32]? {
        let d = Data(data) // index from 0 whatever slice it came from
        guard d.count >= 4 else { return nil }
        let n = Int(d.u32(at: 0))
        guard n <= (d.count - 4) / 4 else { return nil }
        return (0..<n).map { d.u32(at: 4 + $0 * 4) }
    }

    /// A StorageInfo dataset: three u16, two u64, a u32, then two PTP strings. Nil when truncated.
    init?(_ data: Data) {
        let d = Data(data)
        guard d.count >= 26 else { return nil }
        storageType = d.u16(at: 0)
        filesystemType = d.u16(at: 2)
        accessCapability = d.u16(at: 4)
        maxCapacity = Self.u64(d, at: 6)
        freeSpaceInBytes = Self.u64(d, at: 14)
        freeSpaceInImages = d.u32(at: 22)
        var offset = 26
        guard let description = Self.string(d, at: &offset), let label = Self.string(d, at: &offset) else { return nil }
        storageDescription = description
        volumeLabel = label
    }

    init(storageType: UInt16, filesystemType: UInt16, accessCapability: UInt16, maxCapacity: UInt64,
         freeSpaceInBytes: UInt64, freeSpaceInImages: UInt32, storageDescription: String, volumeLabel: String) {
        self.storageType = storageType
        self.filesystemType = filesystemType
        self.accessCapability = accessCapability
        self.maxCapacity = maxCapacity
        self.freeSpaceInBytes = freeSpaceInBytes
        self.freeSpaceInImages = freeSpaceInImages
        self.storageDescription = storageDescription
        self.volumeLabel = volumeLabel
    }

    /// A storage ID's low 16 bits are its logical store; 0 means the store isn't there (no card).
    static func isPresent(_ id: UInt32) -> Bool { id & 0xFFFF != 0 }

    var storageTypeName: String {
        switch storageType {
        case 1: return "Fixed ROM"
        case 2: return "Removable ROM"
        case 3: return "Fixed RAM"
        case 4: return "Removable RAM"
        default: return String(format: "undefined (0x%04X)", storageType)
        }
    }

    var accessName: String {
        switch accessCapability {
        case 0: return "read-write"
        case 1: return "read-only"
        case 2: return "read-only with delete"
        default: return String(format: "0x%04X", accessCapability)
        }
    }

    var freeImagesText: String {
        freeSpaceInImages == Self.imagesNotReported ? "not reported" : "\(freeSpaceInImages)"
    }

    /// Response codes a storage query can return, by name (`PTP.name(of:)` doesn't know them).
    static func responseName(_ code: UInt16) -> String {
        switch code {
        case 0x2008: return "InvalidStorageID"
        case 0x2013: return "StoreNotAvailable"
        case 0x200C: return "StoreFull"
        case 0x2005: return "OperationNotSupported"
        default: return PTP.name(of: code)
        }
    }

    private static func u64(_ d: Data, at i: Int) -> UInt64 {
        UInt64(d.u32(at: i)) | UInt64(d.u32(at: i + 4)) << 32
    }

    /// A PTP string: a u8 count of UTF-16 units including the terminating null (0 for empty), then the units.
    private static func string(_ d: Data, at offset: inout Int) -> String? {
        guard offset < d.count else { return nil }
        let n = Int(d[offset])
        guard offset + 1 + n * 2 <= d.count else { return nil }
        let units = (0..<n).map { d.u16(at: offset + 1 + $0 * 2) }
        offset += 1 + n * 2
        return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }
}
