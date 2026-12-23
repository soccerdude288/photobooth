import Foundation

/// Every setting a Sony body reports over PC Remote, read in full from GetAllDevicePropData:
/// whether the host may set it, its current value and the values it accepts. `PTP.parseSonyProps`
/// keeps only current integer values; this keeps the rest for the camera settings audit
/// (`CameraAuditSession`, launch with `-cameraAudit`).
enum SonyPropertyAudit {
    struct Property: Equatable {
        var code: UInt16
        var dataType: UInt16
        /// 1 when the host may set it (PTP GetSet).
        var writable: Bool
        /// Sony's "IsEnabled": 1 enabled, 0 disabled, 2 shown but not usable.
        var enabled: UInt8
        var current: Value
        var form: Form

        var name: String { SonyPropertyAudit.propertyNames[code] ?? String(format: "Unknown 0x%04X", code) }
        /// The values a write may pick: the settable list when the body sends one, else the supported list.
        var choices: [Value] {
            switch form {
            case .enumeration(let supported, let settable): return settable.isEmpty ? supported : settable
            case .range, .none: return []
            }
        }
    }

    enum Value: Equatable, CustomStringConvertible {
        case integer(UInt64, bytes: Int, signed: Bool)
        case string(String)
        case array(count: Int)

        var raw: UInt64? { if case .integer(let v, _, _) = self { v } else { nil } }

        var description: String {
            switch self {
            case .integer(let v, let bytes, let signed):
                if signed {
                    let shift = UInt64(64 - bytes * 8)
                    return "\(Int64(bitPattern: v << shift) >> Int64(shift))"
                }
                return String(format: "0x%llX", v)
            case .string(let s): return "\"\(s)\""
            case .array(let n): return "[\(n) items]"
            }
        }

        /// Little-endian payload for SetControlDeviceA, the width of the property's type.
        var payload: Data? {
            guard case .integer(let v, let bytes, _) = self else { return nil }
            return Data((0..<bytes).map { UInt8(truncatingIfNeeded: v >> (8 * UInt64($0))) })
        }
    }

    enum Form: Equatable {
        case none
        case range(min: Value, max: Value, step: Value)
        /// Newer bodies send two lists (supported, then currently settable); older ones send one.
        case enumeration(supported: [Value], settable: [Value])
    }

    struct Table {
        var properties: [Property] = []
        /// Entry count from the blob header; more than `properties.count` means parsing stopped early.
        var declared: UInt32 = 0
        subscript(code: UInt16) -> Property? { properties.first { $0.code == code } }
    }

    /// Walks the blob: u32 count, u32 reserved, then per entry code u16, type u16, getset u8,
    /// enabled u8, default, current, form flag u8, form. Mirrors ptp_unpack_Sony_DPD in libgphoto2.
    static func parse(_ blob: Data) -> Table {
        let d = Data([UInt8](blob)) // rebase indices to 0
        var table = Table()
        guard d.count >= 8 else { return table }
        table.declared = d.u32(at: 0)
        var o = 8
        var type: UInt16 = 0

        func read(_ type: UInt16) -> Value? {
            func int(_ bytes: Int, signed: Bool) -> Value? {
                guard o + bytes <= d.count else { return nil }
                var v: UInt64 = 0
                for i in 0..<bytes { v |= UInt64(d[o + i]) << (8 * UInt64(i)) }
                o += bytes
                return .integer(v, bytes: bytes, signed: signed)
            }
            switch type {
            case 0x0001: return int(1, signed: true)
            case 0x0002: return int(1, signed: false)
            case 0x0003: return int(2, signed: true)
            case 0x0004: return int(2, signed: false)
            case 0x0005: return int(4, signed: true)
            case 0x0006: return int(4, signed: false)
            case 0x0007: return int(8, signed: true)
            case 0x0008: return int(8, signed: false)
            case 0xFFFF: // u8 char count (including the terminator), UTF-16LE chars
                guard o < d.count else { return nil }
                let n = Int(d[o]); o += 1
                guard o + n * 2 <= d.count else { return nil }
                let units = (0..<n).map { d.u16(at: o + $0 * 2) }
                o += n * 2
                return .string(String(decoding: units.prefix { $0 != 0 }, as: UTF16.self))
            default:
                // Arrays: u32 count, then that many elements of the base type.
                guard type & 0x4000 != 0, o + 4 <= d.count else { return nil }
                let n = Int(d.u32(at: o)); o += 4
                for _ in 0..<n { guard read(type & ~0x4000) != nil else { return nil } }
                return .array(count: n)
            }
        }
        func readList() -> [Value]? {
            guard o + 2 <= d.count else { return nil }
            let n = Int(d.u16(at: o)); o += 2
            var values: [Value] = []
            for _ in 0..<n {
                guard let v = read(type) else { return nil }
                values.append(v)
            }
            return values
        }
        while o + 6 <= d.count {
            let code = d.u16(at: o)
            type = d.u16(at: o + 2)
            let getSet = d[o + 4], enabled = d[o + 5]
            o += 6
            guard read(type) != nil, let current = read(type), o < d.count else { break }
            let flag = d[o]; o += 1
            var form = Form.none
            switch flag {
            case 1:
                guard let lo = read(type), let hi = read(type), let step = read(type) else { return table }
                form = .range(min: lo, max: hi, step: step)
            case 2:
                guard let supported = readList() else { return table }
                var settable: [Value] = []
                // Newer bodies append a second list; old ones go straight to the next code (>= 0x5000).
                if o + 2 <= d.count, d.u16(at: o) < 0x200 {
                    guard let second = readList() else { return table }
                    settable = second
                }
                form = .enumeration(supported: supported, settable: settable)
            default: break
            }
            table.properties.append(Property(code: code, dataType: type, writable: getSet == 1,
                                             enabled: enabled, current: current, form: form))
        }
        return table
    }

    /// Value settings the audit may change and put back. Never buttons (0xD2C1…), Format Media or
    /// movie recording: writing those takes a picture, records or erases the card.
    static let writeTestCodes: [UInt16] = [
        0xD222, // StillImageStoreDestination
        0xD268, // PcSaveImageSize
        0xD269, // PcSaveImageFormat
        0xD21E, // ISO
        0xD20D, // ShutterSpeed
        0x5007, // FNumber
        0x5005, // WhiteBalance
        0xD20F, // ColorTemp
        0x5010, // ExposureBiasCompensation
        0x500A, // FocusMode
        0x500B, // ExposureMeteringMode
        0x5013, // StillCaptureMode (drive mode)
        0xD203, // ImageSize
        0xD211, // AspectRatio
        0xD252, // JpegQuality
        0xD253, // CompressionSetting
        0xD201, // DRangeOptimize
        0xD240, // CreativeStyle
    ]

    /// A different value to try: the next allowed one, or one step along a range.
    static func alternative(for p: Property) -> Value? {
        switch p.form {
        case .enumeration:
            let choices = p.choices
            guard let i = choices.firstIndex(of: p.current) else { return choices.first { $0 != p.current } }
            return choices.count > 1 ? choices[(i + 1) % choices.count] : nil
        case .range(let lo, let hi, let step):
            guard case .integer(let v, let bytes, let signed) = p.current, let s = step.raw, s > 0,
                  let l = lo.raw, let h = hi.raw else { return nil }
            if signed {
                let shift = UInt64(64 - bytes * 8)
                let int = { (x: UInt64) in Int64(bitPattern: x << shift) >> Int64(shift) }
                let mask = bytes == 8 ? UInt64.max : (UInt64(1) << UInt64(bytes * 8)) - 1
                let (cur, low, high, stride) = (int(v), int(l), int(h), int(s))
                let next = cur + stride <= high ? cur + stride : cur - stride >= low ? cur - stride : nil
                return next.map { .integer(UInt64(bitPattern: $0) & mask, bytes: bytes, signed: true) }
            }
            if v + s <= h { return .integer(v + s, bytes: bytes, signed: false) }
            if v >= l + s { return .integer(v - s, bytes: bytes, signed: false) }
            return nil
        case .none:
            return nil
        }
    }

    /// Filename from a PTP ObjectInfo dataset: a PTP string after 52 bytes of fixed fields.
    static func filename(fromObjectInfo d: Data) -> String? {
        let d = Data([UInt8](d))
        guard d.count > 52 else { return nil }
        let n = Int(d[52])
        guard n > 0, 53 + n * 2 <= d.count else { return nil }
        let units = (0..<n).map { d.u16(at: 53 + $0 * 2) }
        return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }

    /// Image width and height from a PTP ObjectInfo dataset.
    static func pixelSize(fromObjectInfo d: Data) -> (width: UInt32, height: UInt32)? {
        let d = Data([UInt8](d))
        guard d.count >= 34 else { return nil }
        return (d.u32(at: 26), d.u32(at: 30))
    }

    /// File size in bytes from a PTP ObjectInfo dataset.
    static func compressedSize(fromObjectInfo d: Data) -> UInt32? {
        let d = Data([UInt8](d))
        return d.count >= 12 ? d.u32(at: 8) : nil
    }

    /// One Markdown table row per property, for the report.
    static func markdownTable(_ table: Table) -> String {
        var lines = ["| Code | Name | Type | Host can set | Enabled | Current | Allowed |",
                     "|---|---|---|---|---|---|---|"]
        for p in table.properties.sorted(by: { $0.code < $1.code }) {
            let allowed: String
            switch p.form {
            case .none: allowed = ""
            case .range(let lo, let hi, let step): allowed = "\(lo) to \(hi), step \(step)"
            case .enumeration(let supported, let settable):
                let s = supported.map(\.description).joined(separator: ", ")
                allowed = settable.isEmpty || settable == supported ? s
                    : "\(s) (settable now: \(settable.map(\.description).joined(separator: ", ")))"
            }
            lines.append("| \(String(format: "0x%04X", p.code)) | \(p.name) | \(String(format: "0x%04X", p.dataType)) | "
                + "\(p.writable ? "yes" : "no") | \(p.enabled) | \(p.current) | \(allowed) |")
        }
        return lines.joined(separator: "\n")
    }
}
