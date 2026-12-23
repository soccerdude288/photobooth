import CryptoKit
import Foundation
import Testing
@testable import PhotoboothPOC

struct EventVaultTests {
    /// Few iterations keep the suite fast; the stored count is what unlock uses.
    static let iterations = 1_000

    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("EventVault-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func randomData(_ count: Int) -> Data {
        var data = Data(count: count)
        if count > 0 { data.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) } }
        return data
    }

    @Test(arguments: [0, 1, SealedFile.chunkSize, SealedFile.chunkSize * 5 / 2])
    func roundTripsBodiesOfEverySize(count: Int) throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (vault, _) = try EventVault.create(password: "hunter2", iterations: Self.iterations)
        let body = randomData(count)
        let header = Data(#"{"id":"x"}"#.utf8)

        let fromData = dir.appendingPathComponent("a.sealed")
        try SealedFile.seal(header: header, body: body, to: fromData, publicKey: vault.sealingKey)
        let source = dir.appendingPathComponent("source.bin")
        try body.write(to: source)
        let fromFile = dir.appendingPathComponent("b.sealed")
        try SealedFile.seal(header: header, bodyFileAt: source, to: fromFile, publicKey: vault.sealingKey)

        let unlocked = try vault.unlock(password: "hunter2")
        for url in [fromData, fromFile] {
            #expect(SealedFile.isSealed(url))
            let opened = try unlocked.open(url)
            #expect(opened.header == header)
            #expect(opened.body == body)
            let out = dir.appendingPathComponent("out-\(url.lastPathComponent).bin")
            #expect(try unlocked.open(url, writingBodyTo: out) == header)
            #expect(try Data(contentsOf: out) == body)
            #expect(try SealedFile.openHeader(url, privateKey: unlocked.privateKey) == header)
        }
    }

    @Test func wrongPasswordIsRejected() throws {
        let (vault, _) = try EventVault.create(password: "hunter2", iterations: Self.iterations)
        #expect(throws: EventVault.VaultError.wrongPassword) { try vault.unlock(password: "hunter3") }
        #expect(throws: EventVault.VaultError.wrongPassword) { try vault.unlock(recoveryKey: "AAAA-AAAA-AAAA-AAAA-AAAA-AAAA") }
    }

    @Test func recoveryKeyUnlocksInAnyCaseAndSpacing() throws {
        let (vault, recoveryKey) = try EventVault.create(password: "hunter2", iterations: Self.iterations)
        #expect(recoveryKey.count == 29)
        let sloppy = recoveryKey.lowercased().replacingOccurrences(of: "-", with: " ")
        let viaRecovery = try vault.unlock(recoveryKey: sloppy)
        let viaPassword = try vault.unlock(password: "hunter2")
        #expect(viaRecovery.privateKey.rawRepresentation == viaPassword.privateKey.rawRepresentation)
    }

    @Test func vaultFileHoldsNoSecrets() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (vault, recoveryKey) = try EventVault.create(password: "correct horse", iterations: Self.iterations)
        try vault.write(toEventDirectory: dir)
        let raw = try Data(contentsOf: dir.appendingPathComponent(EventVault.fileName))
        let text = String(decoding: raw, as: UTF8.self)
        let privateKey = try vault.unlock(password: "correct horse").privateKey.rawRepresentation
        #expect(!text.contains("correct horse"))
        #expect(!text.contains(recoveryKey))
        #expect(!text.contains(RecoveryKey.normalized(recoveryKey)))
        #expect(!text.contains(privateKey.base64EncodedString()))
        #expect(raw.range(of: privateKey) == nil)
        #expect(try EventVault.load(fromEventDirectory: dir) == vault)
        #expect(try EventVault.load(fromEventDirectory: dir.appendingPathComponent("missing")) == nil)
    }

    // MARK: Tampering

    private func sealedFixture() throws -> (dir: URL, url: URL, vault: EventVault, unlocked: UnlockedVault, bytes: Data) {
        let dir = try makeDirectory()
        let (vault, _) = try EventVault.create(password: "pw", iterations: Self.iterations)
        let url = dir.appendingPathComponent("item.sealed")
        try SealedFile.seal(header: Data("h".utf8), body: randomData(SealedFile.chunkSize * 2 + 10), to: url, publicKey: vault.sealingKey)
        return (dir, url, vault, try vault.unlock(password: "pw"), try Data(contentsOf: url))
    }

    /// Byte offsets of each chunk's length prefix.
    private func chunkOffsets(_ bytes: Data) -> [Int] {
        let keyLength = Int(bytes[8]) << 8 | Int(bytes[9])
        var offset = 10 + keyLength, offsets: [Int] = []
        while offset < bytes.count {
            offsets.append(offset)
            let length = bytes[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
            offset += 4 + length
        }
        return offsets
    }

    @Test func flippedByteIsRejected() throws {
        let f = try sealedFixture()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        var bytes = f.bytes
        bytes[bytes.count / 2] ^= 0x01
        try bytes.write(to: f.url)
        #expect(throws: EventVault.VaultError.corruptFile) { try f.unlocked.open(f.url) }
    }

    @Test func fileCutAtAChunkBoundaryIsRejected() throws {
        let f = try sealedFixture()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        let offsets = chunkOffsets(f.bytes)
        #expect(offsets.count == 4) // header + 3 body chunks
        try f.bytes.prefix(offsets.last!).write(to: f.url)
        #expect(throws: EventVault.VaultError.corruptFile) { try f.unlocked.open(f.url) }
        let out = f.dir.appendingPathComponent("out.bin")
        #expect(throws: EventVault.VaultError.corruptFile) { try f.unlocked.open(f.url, writingBodyTo: out) }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    @Test func truncatedLastChunkIsRejected() throws {
        let f = try sealedFixture()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        try f.bytes.dropLast(3).write(to: f.url)
        #expect(throws: EventVault.VaultError.corruptFile) { try f.unlocked.open(f.url) }
    }

    @Test func droppedMiddleChunkIsRejected() throws {
        let f = try sealedFixture()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        let offsets = chunkOffsets(f.bytes)
        var bytes = f.bytes.prefix(offsets[1])
        bytes.append(f.bytes[offsets[2]...])
        try Data(bytes).write(to: f.url)
        #expect(throws: EventVault.VaultError.corruptFile) { try f.unlocked.open(f.url) }
    }

    @Test func trailingBytesAreRejected() throws {
        let f = try sealedFixture()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        try (f.bytes + Data([0, 0, 0, 0])).write(to: f.url)
        #expect(throws: EventVault.VaultError.corruptFile) { try f.unlocked.open(f.url) }
    }

    @Test func anotherVaultsKeyIsRejected() throws {
        let f = try sealedFixture()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        let (other, _) = try EventVault.create(password: "pw", iterations: Self.iterations)
        #expect(throws: EventVault.VaultError.corruptFile) { try other.unlock(password: "pw").open(f.url) }
    }

    @Test func recoveryKeysUseTheUnambiguousAlphabet() {
        for _ in 0..<50 {
            let key = RecoveryKey.generate()
            let groups = key.split(separator: "-")
            #expect(groups.count == 6 && groups.allSatisfy { $0.count == 4 })
            #expect(key.allSatisfy { $0 == "-" || RecoveryKey.alphabet.contains($0) })
        }
    }
}
