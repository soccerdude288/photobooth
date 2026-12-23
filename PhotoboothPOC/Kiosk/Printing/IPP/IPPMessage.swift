import Foundation

enum IPPError: Error, Equatable {
    case malformedResponse
    case unsuccessfulStatus(UInt16)
    case missingJobID
    case timedOut
}

struct IPPAttribute: Equatable {
    var name: String
    var values: [IPPValue]

    init(_ name: String, _ values: IPPValue...) {
        self.name = name
        self.values = values
    }
}

indirect enum IPPValue: Equatable {
    case integer(Int32, tag: UInt8 = 0x21)
    case string(String, tag: UInt8)
    case collection([IPPAttribute])
    case raw(UInt8, Data)

    var int: Int? {
        if case .integer(let value, _) = self { return Int(value) }
        return nil
    }

    var text: String? {
        if case .string(let value, _) = self { return value }
        return nil
    }
}

struct IPPGroup: Equatable {
    var tag: UInt8
    var attributes: [IPPAttribute]

    func values(_ name: String) -> [IPPValue] {
        attributes.filter { $0.name == name }.flatMap(\.values)
    }
}

struct IPPMessage: Equatable {
    var major: UInt8 = 2
    var minor: UInt8 = 0
    var code: UInt16
    var requestID: Int32
    var groups: [IPPGroup]
    var document = Data()

    func values(_ name: String) -> [IPPValue] {
        groups.flatMap { $0.values(name) }
    }

    func encode() -> Data {
        var data = Data([major, minor])
        data.put16(code)
        data.put32(UInt32(bitPattern: requestID))
        for group in groups {
            data.append(group.tag)
            for attribute in group.attributes {
                for (index, value) in attribute.values.enumerated() {
                    encode(value, name: index == 0 ? attribute.name : "", into: &data)
                }
            }
        }
        data.append(0x03)
        data.append(document)
        return data
    }

    private func encode(_ value: IPPValue, name: String, into data: inout Data) {
        switch value {
        case .integer(let number, let tag):
            var bytes = Data()
            bytes.put32(UInt32(bitPattern: number))
            data.putValue(tag: tag, name: name, bytes: bytes)
        case .string(let string, let tag):
            data.putValue(tag: tag, name: name, bytes: Data(string.utf8))
        case .raw(let tag, let bytes):
            data.putValue(tag: tag, name: name, bytes: bytes)
        case .collection(let members):
            data.putValue(tag: 0x34, name: name, bytes: Data())
            for member in members {
                data.putValue(tag: 0x4a, name: "", bytes: Data(member.name.utf8))
                for value in member.values { encode(value, name: "", into: &data) }
            }
            data.putValue(tag: 0x37, name: "", bytes: Data())
        }
    }

    static func decode(_ data: Data) throws -> IPPMessage {
        var reader = IPPReader(data)
        let major = try reader.byte()
        let minor = try reader.byte()
        let code = try reader.word()
        let requestID = Int32(bitPattern: try reader.dword())
        var groups: [IPPGroup] = []
        var group: IPPGroup?
        while true {
            let tag = try reader.byte()
            if tag == 0x03 {
                if let group { groups.append(group) }
                return IPPMessage(major: major, minor: minor, code: code, requestID: requestID,
                                  groups: groups, document: reader.remaining)
            }
            if tag <= 0x0f {
                if let group { groups.append(group) }
                group = IPPGroup(tag: tag, attributes: [])
                continue
            }
            guard group != nil else { throw IPPError.malformedResponse }
            let name = try reader.string()
            let bytes = try reader.field()
            let value: IPPValue
            if tag == 0x34 {
                guard bytes.isEmpty else { throw IPPError.malformedResponse }
                value = .collection(try reader.collection())
            } else {
                value = IPPReader.value(tag: tag, bytes: bytes)
            }
            if name.isEmpty, let last = group!.attributes.indices.last {
                group!.attributes[last].values.append(value)
            } else {
                group!.attributes.append(IPPAttribute(name, value))
            }
        }
    }
}

private struct IPPReader {
    let data: Data
    var offset = 0

    init(_ data: Data) { self.data = data }
    var remaining: Data { data.subdata(in: offset..<data.count) }

    mutating func byte() throws -> UInt8 {
        guard offset < data.count else { throw IPPError.malformedResponse }
        defer { offset += 1 }
        return data[offset]
    }

    mutating func word() throws -> UInt16 {
        UInt16(try byte()) << 8 | UInt16(try byte())
    }

    mutating func dword() throws -> UInt32 {
        UInt32(try word()) << 16 | UInt32(try word())
    }

    mutating func field() throws -> Data {
        let count = Int(try word())
        guard count <= data.count - offset else { throw IPPError.malformedResponse }
        defer { offset += count }
        return data.subdata(in: offset..<(offset + count))
    }

    mutating func string() throws -> String {
        String(decoding: try field(), as: UTF8.self)
    }

    mutating func collection() throws -> [IPPAttribute] {
        var members: [IPPAttribute] = []
        var pendingName: String?
        while true {
            let tag = try byte()
            _ = try string() // collection member attribute names are always empty
            let bytes = try field()
            if tag == 0x37 { return members }
            if tag == 0x4a {
                pendingName = String(decoding: bytes, as: UTF8.self)
                continue
            }
            guard let name = pendingName else { throw IPPError.malformedResponse }
            let value: IPPValue
            if tag == 0x34 {
                guard bytes.isEmpty else { throw IPPError.malformedResponse }
                value = .collection(try collection())
            } else {
                value = Self.value(tag: tag, bytes: bytes)
            }
            if members.last?.name == name {
                members[members.count - 1].values.append(value)
            } else {
                members.append(IPPAttribute(name, value))
            }
            pendingName = nil
        }
    }

    static func value(tag: UInt8, bytes: Data) -> IPPValue {
        if [0x21, 0x22, 0x23].contains(tag), bytes.count == 4 {
            let number = bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            return .integer(Int32(bitPattern: number), tag: tag)
        }
        if (0x41...0x49).contains(tag) || tag == 0x35 || tag == 0x36 {
            return .string(String(decoding: bytes, as: UTF8.self), tag: tag)
        }
        return .raw(tag, bytes)
    }
}

private extension Data {
    mutating func put16(_ value: UInt16) {
        append(UInt8(value >> 8)); append(UInt8(truncatingIfNeeded: value))
    }

    mutating func put32(_ value: UInt32) {
        put16(UInt16(value >> 16)); put16(UInt16(truncatingIfNeeded: value))
    }

    mutating func putValue(tag: UInt8, name: String, bytes: Data) {
        append(tag)
        let nameBytes = Data(name.utf8)
        put16(UInt16(nameBytes.count)); append(nameBytes)
        put16(UInt16(bytes.count)); append(bytes)
    }
}
