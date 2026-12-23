import Foundation

/// A guest asked for their photo (or GIF) by email. Nothing is sent from the iPad (the booth is offline); the Operator sends these after the party from `emails.csv` in the export.
struct ShareRecord: Identifiable, Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case photo, gif }

    let id: UUID
    let email: String
    /// File name of the shared item inside the Event (a Composite JPEG or a GIF).
    let fileName: String
    let kind: Kind
    let eventID: UUID
    let createdAt: Date

    init(id: UUID = UUID(), email: String, fileName: String, kind: Kind, eventID: UUID, createdAt: Date = Date()) {
        self.id = id
        self.email = email
        self.fileName = fileName
        self.kind = kind
        self.eventID = eventID
        self.createdAt = createdAt
    }
}

/// What a guest types into "Email me", checked on the iPad (no network, so shape only).
enum EmailAddress {
    /// Trimmed and lowercased, or nil when it doesn't look like an address.
    static func normalized(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return isValid(trimmed) ? trimmed : nil
    }

    /// `local@domain.tld`: one "@", an alphanumeric first character (so a spreadsheet never reads
    /// the address as a formula), no spaces or empty parts, and a domain with a dot and a 2+ letter ending.
    static func isValid(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let local = String(parts[0]), domain = String(parts[1])
        guard (1...64).contains(local.count), domain.count <= 253 else { return false }

        let localAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._%+-'"))
        guard local.unicodeScalars.allSatisfy(localAllowed.contains),
              local.first.map({ $0.isLetter || $0.isNumber }) == true,
              !local.hasSuffix("."), !local.contains("..") else { return false }

        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        let labelAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        for label in labels {
            guard (1...63).contains(label.count), !label.hasPrefix("-"), !label.hasSuffix("-"),
                  label.unicodeScalars.allSatisfy(labelAllowed.contains) else { return false }
        }
        guard let tld = labels.last else { return false }
        return tld.count >= 2 && tld.allSatisfy(\.isLetter)
    }
}

enum ShareRecordCSV {
    static let fileName = "emails.csv"

    /// `email,file name,time` with a header row; times are ISO 8601 (UTC). Oldest first.
    static func make(from records: [ShareRecord]) -> String {
        let formatter = ISO8601DateFormatter()
        let rows = records.sorted { $0.createdAt < $1.createdAt }.map { record in
            [record.email, record.fileName, formatter.string(from: record.createdAt)].map(field).joined(separator: ",")
        }
        return (["email,file name,time"] + rows).joined(separator: "\r\n") + "\r\n"
    }

    private static func field(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

extension EventStore {
    static let shareRecordsFileName = "ShareRecords.json"

    /// Adds a guest's email request to an Event (the current one unless `eventID` says otherwise).
    func addShareRecord(_ record: ShareRecord) throws {
        do {
            var records = try readShareRecords(forEvent: record.eventID)
            records.append(record)
            try writeShareRecords(records, forEvent: record.eventID)
        } catch {
            let affected = allEvents().first { $0.id == record.eventID } ?? Event(id: record.eventID, name: "Event")
            reportSaveFailure(error, operation: "the email request", event: affected)
            throw error
        }
    }

    /// An Event's email requests, oldest first.
    func shareRecords(forEvent id: UUID) -> [ShareRecord] {
        (try? readShareRecords(forEvent: id)) ?? []
    }

    /// Read before mutation must throw for corrupt/unreadable files, otherwise adding a receipt
    /// could overwrite every existing request with a list containing only the latest guest.
    private func readShareRecords(forEvent id: UUID) throws -> [ShareRecord] {
        let url = directory(forEvent: id).appendingPathComponent(Self.shareRecordsFileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        let records = try JSONDecoder().decode([ShareRecord].self, from: data)
        return records.sorted { $0.createdAt < $1.createdAt }
    }

    /// Drops the email requests for a shared item that no longer exists (a retaken Composite).
    func removeShareRecords(forFileName fileName: String, event id: UUID) {
        do {
            try deleteShareRecords(forFileName: fileName, event: id)
        } catch {
            let affected = allEvents().first { $0.id == id } ?? Event(id: id, name: "Event")
            reportSaveFailure(error, operation: "the email request changes", event: affected)
        }
    }

    /// The throwing form, for a deletion journal step that only counts as done once the file is saved.
    func deleteShareRecords(forFileName fileName: String, event id: UUID) throws {
        try Self.removeShareRecords(forFileName: fileName, inEventDirectory: directory(forEvent: id))
    }

    /// Rewrites `ShareRecords.json` in `dir` without `fileName`'s requests. A missing file (or Event
    /// folder) has none, so nothing is written and a deleted Event folder isn't recreated.
    nonisolated static func removeShareRecords(forFileName fileName: String, inEventDirectory dir: URL) throws {
        let url = dir.appendingPathComponent(shareRecordsFileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let records = try JSONDecoder().decode([ShareRecord].self, from: Data(contentsOf: url))
        let kept = records.filter { $0.fileName != fileName }
        guard kept.count != records.count else { return }
        try JSONEncoder().encode(kept).write(to: url, options: .atomic)
    }

    func shareRecordCount(forEvent id: UUID) -> Int { shareRecords(forEvent: id).count }

    /// Writes `emails.csv` into `folder` (an Event folder being staged for export).
    func writeEmailsCSV(forEvent id: UUID, into folder: URL) throws {
        let csv = ShareRecordCSV.make(from: shareRecords(forEvent: id))
        try Data(csv.utf8).write(to: folder.appendingPathComponent(ShareRecordCSV.fileName), options: .atomic)
    }

    private func writeShareRecords(_ records: [ShareRecord], forEvent id: UUID) throws {
        let dir = directory(forEvent: id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: dir.appendingPathComponent(Self.shareRecordsFileName), options: .atomic)
    }
}
