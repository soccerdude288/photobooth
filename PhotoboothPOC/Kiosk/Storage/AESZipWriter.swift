import CommonCrypto
import CryptoKit
import Foundation

/// Writes a WinZip AE-2 zip: each entry AES-256 encrypted and stored uncompressed (photos and
/// videos are compressed already). ZIP64 records are added once the archive passes 4 GB. It opens
/// in 7-Zip, Keka, WinZip and Windows Explorer; macOS Archive Utility can't open AES zips.
///
/// Per entry (WinZip "AES Encryption Information"): a 16-byte salt, PBKDF2-HMAC-SHA1 with 1000
/// rounds giving the AES key, the HMAC key and a 2-byte password check, then AES-256-CTR (a
/// little-endian counter from 1) over the file and the first 10 bytes of HMAC-SHA1 of the ciphertext.
/// AE-2 leaves the CRC at zero; the HMAC authenticates instead.
final class AESZipWriter {
    enum ZipError: LocalizedError {
        case entryTooLarge(String)
        case cryptoFailed

        var errorDescription: String? {
            switch self {
            case .entryTooLarge(let name): return "\(name) is larger than 4 GB, which this export can't hold."
            case .cryptoFailed: return "Couldn't encrypt the export."
            }
        }
    }

    private struct Entry {
        var name: Data
        var localHeaderOffset: UInt64
        var compressedSize: UInt32
        var uncompressedSize: UInt32
        var time: UInt16
        var date: UInt16
    }

    static let iterations: UInt32 = 1000
    private static let chunkSize = 1 << 20
    private static let overhead = 16 + 2 + 10

    private let output: FileHandle
    private let password: String
    /// Writes the ZIP64 records even for a small archive (tests check them with 7-Zip).
    private let forceZip64: Bool
    private var entries: [Entry] = []
    private var offset: UInt64 = 0

    init(url: URL, password: String, forceZip64: Bool = false) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: url)
        guard fm.createFile(atPath: url.path, contents: nil, attributes: [.protectionKey: FileProtectionType.complete]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        output = try FileHandle(forWritingTo: url)
        self.password = password
        self.forceZip64 = forceZip64
    }

    deinit { try? output.close() }

    /// Adds the file at `source` as `name` (a `/`-separated path inside the zip).
    func addFile(at source: URL, as name: String, modified: Date = Date()) throws {
        let size = try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? UInt64 ?? 0
        guard size + UInt64(Self.overhead) <= UInt64(UInt32.max) else { throw ZipError.entryTooLarge(name) }
        let (time, date) = Self.dosDateTime(modified)
        let entry = Entry(name: Data(name.utf8), localHeaderOffset: offset, compressedSize: UInt32(size) + UInt32(Self.overhead),
                          uncompressedSize: UInt32(size), time: time, date: date)
        try write(localHeader(entry))

        var salt = Data(count: 16)
        salt.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        let keys = try Self.deriveKeys(password: password, salt: salt)
        try write(salt + keys.check)
        let cipher = try CTRCipher(key: keys.aes)
        var mac = HMAC<Insecure.SHA1>(key: SymmetricKey(data: keys.hmac))
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        while let chunk = try input.read(upToCount: Self.chunkSize), !chunk.isEmpty {
            let encrypted = try cipher.apply(chunk)
            mac.update(data: encrypted)
            try write(encrypted)
        }
        try write(Data(mac.finalize()).prefix(10))
        entries.append(entry)
    }

    /// Writes the central directory and closes the file.
    func finish() throws {
        let directoryOffset = offset
        for entry in entries { try write(centralHeader(entry)) }
        let directorySize = offset - directoryOffset
        let needsZip64 = forceZip64 || directoryOffset > UInt64(UInt32.max) || entries.count >= 0xFFFF
        if needsZip64 {
            let recordOffset = offset
            var record = Data()
            record.le(UInt32(0x0606_4b50)); record.le(UInt64(44))
            record.le(UInt16(45)); record.le(UInt16(45))
            record.le(UInt32(0)); record.le(UInt32(0))
            record.le(UInt64(entries.count)); record.le(UInt64(entries.count))
            record.le(directorySize); record.le(directoryOffset)
            record.le(UInt32(0x0706_4b50)); record.le(UInt32(0)); record.le(recordOffset); record.le(UInt32(1))
            try write(record)
        }
        var end = Data()
        end.le(UInt32(0x0605_4b50)); end.le(UInt16(0)); end.le(UInt16(0))
        end.le(UInt16(min(entries.count, 0xFFFF))); end.le(UInt16(min(entries.count, 0xFFFF)))
        end.le(UInt32(min(directorySize, UInt64(UInt32.max))))
        end.le(needsZip64 ? UInt32.max : UInt32(directoryOffset))
        end.le(UInt16(0))
        try write(end)
        try output.synchronize()
        try output.close()
    }

    // MARK: Records

    private static let aesExtra: Data = {
        var extra = Data()
        extra.le(UInt16(0x9901)); extra.le(UInt16(7))
        extra.le(UInt16(2))          // AE-2
        extra.append(contentsOf: Array("AE".utf8))
        extra.append(3)              // AES-256
        extra.le(UInt16(0))          // stored
        return extra
    }()

    /// Bit 0: encrypted; bit 11: UTF-8 names.
    private static let flags: UInt16 = 0x0801

    private func localHeader(_ entry: Entry) -> Data {
        var header = Data()
        header.le(UInt32(0x0403_4b50)); header.le(UInt16(51)); header.le(Self.flags); header.le(UInt16(99))
        header.le(entry.time); header.le(entry.date); header.le(UInt32(0))
        header.le(entry.compressedSize); header.le(entry.uncompressedSize)
        header.le(UInt16(entry.name.count)); header.le(UInt16(Self.aesExtra.count))
        return header + entry.name + Self.aesExtra
    }

    private func centralHeader(_ entry: Entry) -> Data {
        let farOffset = forceZip64 || entry.localHeaderOffset > UInt64(UInt32.max)
        var extra = Data()
        if farOffset { extra.le(UInt16(0x0001)); extra.le(UInt16(8)); extra.le(entry.localHeaderOffset) }
        extra += Self.aesExtra
        var header = Data()
        header.le(UInt32(0x0201_4b50)); header.le(UInt16(0x033F)); header.le(UInt16(51)); header.le(Self.flags); header.le(UInt16(99))
        header.le(entry.time); header.le(entry.date); header.le(UInt32(0))
        header.le(entry.compressedSize); header.le(entry.uncompressedSize)
        header.le(UInt16(entry.name.count)); header.le(UInt16(extra.count)); header.le(UInt16(0))
        header.le(UInt16(0)); header.le(UInt16(0)); header.le(UInt32(0o100644) << 16)
        header.le(farOffset ? UInt32.max : UInt32(entry.localHeaderOffset))
        return header + entry.name + extra
    }

    private func write(_ data: Data) throws {
        try output.write(contentsOf: data)
        offset += UInt64(data.count)
    }

    // MARK: Crypto

    static func deriveKeys(password: String, salt: Data) throws -> (aes: Data, hmac: Data, check: Data) {
        let secret = Array(password.precomposedStringWithCanonicalMapping.utf8)
        var derived = [UInt8](repeating: 0, count: 66)
        let status = salt.withUnsafeBytes { saltBytes in
            secret.withUnsafeBufferPointer { passwordBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     passwordBytes.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) },
                                     passwordBytes.count, saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), iterations, &derived, derived.count)
            }
        }
        guard status == kCCSuccess else { throw ZipError.cryptoFailed }
        return (Data(derived[0..<32]), Data(derived[32..<64]), Data(derived[64..<66]))
    }

    /// AES-256-CTR with WinZip's counter: 16 bytes, little-endian, starting at 1.
    final class CTRCipher {
        private let cryptor: CCCryptorRef
        private var counter: UInt64 = 0
        private var keystream = Data()

        init(key: Data) throws {
            var ref: CCCryptorRef?
            let status = key.withUnsafeBytes {
                CCCryptorCreate(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                                $0.baseAddress, key.count, nil, &ref)
            }
            guard status == kCCSuccess, let ref else { throw ZipError.cryptoFailed }
            cryptor = ref
        }

        deinit { CCCryptorRelease(cryptor) }

        func apply(_ data: Data) throws -> Data {
            while keystream.count < data.count {
                // Counter blocks for at least the rest of `data`, encrypted in one call.
                let blocks = (data.count - keystream.count + 15) / 16
                var counters = Data(capacity: blocks * 16)
                for _ in 0..<blocks {
                    counter += 1
                    counters.le(counter)
                    counters.append(Data(count: 8))
                }
                var encrypted = Data(count: counters.count)
                var moved = 0
                let status = encrypted.withUnsafeMutableBytes { out in
                    counters.withUnsafeBytes { input in
                        CCCryptorUpdate(cryptor, input.baseAddress, counters.count, out.baseAddress, counters.count, &moved)
                    }
                }
                guard status == kCCSuccess, moved == counters.count else { throw ZipError.cryptoFailed }
                keystream.append(encrypted)
            }
            var result = Data(count: data.count)
            result.withUnsafeMutableBytes { out in
                data.withUnsafeBytes { input in
                    keystream.withUnsafeBytes { stream in
                        let o = out.bindMemory(to: UInt8.self), i = input.bindMemory(to: UInt8.self), s = stream.bindMemory(to: UInt8.self)
                        for index in 0..<data.count { o[index] = i[index] ^ s[index] }
                    }
                }
            }
            keystream.removeFirst(data.count)
            return result
        }
    }

    // MARK: Dates

    static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max((c.year ?? 1980) - 1980, 0)
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        let day = UInt16(year << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (time, day)
    }
}

private extension Data {
    mutating func le<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
