import Foundation

/// PTP codes used by this POC. Sony values are taken from libgphoto2 (camlibs/ptp2/ptp.h).
enum PTP {
    enum Op {
        static let getObjectInfo: UInt16 = 0x1008
        static let getObject: UInt16 = 0x1009

        static let sonySDIOConnect: UInt16 = 0x9201
        static let sonyGetExtDeviceInfo: UInt16 = 0x9202
        static let sonySetExtDevicePropValue: UInt16 = 0x9205 // "SetControlDeviceA"
        static let sonyControlDevice: UInt16 = 0x9207 // "SetControlDeviceB" (buttons)
        static let sonyGetAllExtDevicePropInfo: UInt16 = 0x9209
    }

    enum Prop {
        static let sonyFocusFound: UInt16 = 0xD213 // 2 (or 3 on some bodies) once focus is achieved
        static let sonyObjectInMemory: UInt16 = 0xD215 // >= 0x8000 means a captured image is waiting at 0xFFFFC001
        static let focusMode: UInt16 = 0x500A // 1 MF, 2 AF-S, 0x8004 AF-C, 0x8005 AF-A, 0x8006 DMF
        static let sonyPriorityMode: UInt16 = 0xD25A // 1 = application (host) has priority
        static let sonyShutterHalfRelease: UInt16 = 0xD2C1 // S1 (autofocus)
        static let sonyShutterRelease: UInt16 = 0xD2C2 // S2 (take picture)
    }

    enum Event {
        static let sonyObjectAdded: UInt16 = 0xC201
        static let sonyDevicePropChanged: UInt16 = 0xC203
    }

    enum Handle {
        static let sonyCapturedImage: UInt32 = 0xFFFF_C001
        static let sonyLiveView: UInt32 = 0xFFFF_C002
    }

    enum Response {
        static let ok: UInt16 = 0x2001
        static let invalidObjectHandle: UInt16 = 0x2009
        static let accessDenied: UInt16 = 0x200F
        static let deviceBusy: UInt16 = 0x2019
    }

    /// Sony "old" (pre-2020 bodies, e.g. A7 III / A6000) and "new" protocol versions.
    static let sonyProtocol3: UInt32 = 0x12C

    enum ContainerType: UInt16 {
        case command = 1, data = 2, response = 3, event = 4
    }

    static func container(type: ContainerType, code: UInt16, transactionID: UInt32 = 0, params: [UInt32] = [], payload: Data = Data()) -> Data {
        var d = Data()
        d.appendLE(UInt32(12 + params.count * 4 + payload.count))
        d.appendLE(type.rawValue)
        d.appendLE(code)
        d.appendLE(transactionID)
        params.forEach { d.appendLE($0) }
        d.append(payload)
        return d
    }

    static func name(of code: UInt16) -> String {
        switch code {
        case Op.getObjectInfo: return "GetObjectInfo"
        case Op.getObject: return "GetObject"
        case Op.sonySDIOConnect: return "Sony.SDIOConnect"
        case Op.sonyGetExtDeviceInfo: return "Sony.GetExtDeviceInfo"
        case Op.sonySetExtDevicePropValue: return "Sony.SetControlDeviceA"
        case Op.sonyControlDevice: return "Sony.ControlDevice"
        case Op.sonyGetAllExtDevicePropInfo: return "Sony.GetAllDevicePropData"
        case Response.ok: return "OK"
        case Response.invalidObjectHandle: return "InvalidObjectHandle"
        case Response.accessDenied: return "AccessDenied"
        case Response.deviceBusy: return "DeviceBusy"
        case Event.sonyObjectAdded: return "Sony.ObjectAdded"
        case Event.sonyDevicePropChanged: return "Sony.DevicePropChanged"
        default: return String(format: "0x%04X", code)
        }
    }
}

struct PTPResult {
    var responseCode: UInt16
    var params: [UInt32]
    var data: Data

    var isOK: Bool { responseCode == PTP.Response.ok }
}

struct PTPError: Error, CustomStringConvertible {
    var description: String
}

extension PTP {
    /// ImageCaptureCore hands back two blobs (data-in payload and response container) and the
    /// order is not documented, so identify the response container by its type field.
    static func decodeResult(_ a: Data, _ b: Data) -> PTPResult? {
        func asResponse(_ d: Data) -> (UInt16, [UInt32])? {
            guard d.count >= 12, d.u16(at: 4) == ContainerType.response.rawValue else { return nil }
            let n = min((d.count - 12) / 4, 5)
            return (d.u16(at: 6), (0..<n).map { d.u32(at: 12 + $0 * 4) })
        }
        if let (code, params) = asResponse(b) { return PTPResult(responseCode: code, params: params, data: stripDataContainer(a)) }
        if let (code, params) = asResponse(a) { return PTPResult(responseCode: code, params: params, data: stripDataContainer(b)) }
        return nil
    }

    /// If the payload arrives still wrapped in a PTP data container, unwrap it.
    private static func stripDataContainer(_ d: Data) -> Data {
        guard d.count >= 12, d.u16(at: 4) == ContainerType.data.rawValue, Int(d.u32(at: 0)) == d.count else { return d }
        return d.subdata(in: d.startIndex + 12 ..< d.endIndex)
    }

    /// Finds the embedded JPEG in a Sony live-view object. The first u32 is usually the offset
    /// to the JPEG (gphoto2 issue #389); fall back to scanning for SOI..EOI.
    static func extractJPEG(fromLiveView d: Data) -> Data? {
        let bytes = [UInt8](d)
        var start: Int?
        if bytes.count > 4 {
            let off = Int(d.u32(at: 0))
            if off + 1 < bytes.count, bytes[off] == 0xFF, bytes[off + 1] == 0xD8 { start = off }
        }
        if start == nil {
            var i = 0
            while i + 1 < bytes.count {
                if bytes[i] == 0xFF, bytes[i + 1] == 0xD8 { start = i; break }
                i += 1
            }
        }
        guard let s = start else { return nil }
        var end = bytes.count
        var j = s + 2
        while j + 1 < bytes.count {
            if bytes[j] == 0xFF, bytes[j + 1] == 0xD9 { end = j + 2; break }
            j += 1
        }
        return Data(bytes[s..<end])
    }

    struct SonyProps {
        var values: [UInt16: UInt64] = [:] // current value of each integer property
        var parsed = 0 // entries walked before stopping
        var declared: UInt32 = 0 // entry count from the blob header
    }

    /// Walks the Sony GetAllDevicePropData blob.
    /// Layout per entry (old protocol, A7 III / A6000): code u16, type u16, getset u8, enabled u8,
    /// default value, current value, form flag u8, form. Mirrors ptp_unpack_Sony_DPD in libgphoto2.
    static func parseSonyProps(_ blob: Data) -> SonyProps {
        let d = Data([UInt8](blob)) // rebase indices to 0
        var result = SonyProps()
        guard d.count >= 8 else { return result }
        result.declared = d.u32(at: 0)
        var o = 8 // u32 entry count + u32 reserved
        func valueSize(_ type: UInt16, at offset: Int) -> Int? {
            switch type {
            case 0x0001, 0x0002: return 1
            case 0x0003, 0x0004: return 2
            case 0x0005, 0x0006: return 4
            case 0x0007, 0x0008: return 8
            case 0x0009, 0x000A: return 16
            case 0xFFFF: // string: u8 char count, UTF-16 chars
                guard offset < d.count else { return nil }
                return 1 + Int(d[offset]) * 2
            default:
                if type & 0x4000 != 0, let elem = valueSize(type & ~0x4000, at: 0), offset + 4 <= d.count {
                    return 4 + Int(d.u32(at: offset)) * elem
                }
                return nil
            }
        }
        func readUInt(_ type: UInt16, at offset: Int) -> UInt64? {
            switch type {
            case 0x0001, 0x0002: return UInt64(d[offset])
            case 0x0003, 0x0004: return UInt64(d.u16(at: offset))
            case 0x0005, 0x0006: return UInt64(d.u32(at: offset))
            default: return nil
            }
        }
        while o + 6 <= d.count {
            let prop = d.u16(at: o), type = d.u16(at: o + 2)
            o += 6
            guard let defSize = valueSize(type, at: o) else { break }
            o += defSize
            guard o < d.count, let curSize = valueSize(type, at: o), o + curSize <= d.count else { break }
            result.values[prop] = readUInt(type, at: o)
            result.parsed += 1
            o += curSize
            guard o < d.count else { break }
            let form = d[o]; o += 1
            func skipValues(_ n: Int) -> Bool {
                for _ in 0..<n {
                    guard let s = valueSize(type, at: o) else { return false }
                    o += s
                }
                return o <= d.count
            }
            switch form {
            case 1: guard skipValues(3) else { return result } // range: min, max, step
            case 2:
                guard o + 2 <= d.count else { return result }
                let n = Int(d.u16(at: o)); o += 2
                guard skipValues(n) else { return result }
                // Newer bodies append a second enum list; old ones go straight to the next prop code (>= 0x5000).
                if o + 2 <= d.count, d.u16(at: o) < 0x200 {
                    let n2 = Int(d.u16(at: o)); o += 2
                    guard skipValues(n2) else { return result }
                }
            default: break
            }
        }
        return result
    }

    static func sonyPropValue(_ code: UInt16, in blob: Data) -> UInt64? {
        parseSonyProps(blob).values[code]
    }
}

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ v: T) {
        Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) }
    }

    func u16(at i: Int) -> UInt16 {
        let b = startIndex + i
        return UInt16(self[b]) | UInt16(self[b + 1]) << 8
    }

    func u32(at i: Int) -> UInt32 {
        let b = startIndex + i
        return UInt32(self[b]) | UInt32(self[b + 1]) << 8 | UInt32(self[b + 2]) << 16 | UInt32(self[b + 3]) << 24
    }

    var hexPrefix: String {
        prefix(32).map { String(format: "%02X", $0) }.joined(separator: " ") + (count > 32 ? " …" : "")
    }
}
