import Foundation

/// One line of an Event's `log.jsonl`: something that happened at the booth.
struct EventLogEntry: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case sessionStart, sessionFinish, abandon, retake, printEnqueued, printFinished, cameraRecovery
        /// A guest switched Review's Layout; `detail` is the Layout id.
        case layoutSwitch
        /// A Remote reprinted or deleted a Gallery item; `detail` names the Remote (its `RemoteHello`
        /// device name), the item and, for a reprint, the copies.
        case remoteReprint, remoteDelete
        /// A Remote unlocked the Protected Event for its Gallery, or its wrong passwords started the
        /// lockout; `detail` names the Remote. Never the password.
        case remoteUnlock
    }

    var at: Date
    var kind: Kind
    /// The `SessionPreset` raw value, when the entry belongs to a Session.
    var session: String?
    /// The guest screen an abandon happened on.
    var screen: String?
    var detail: String?
}

/// What Status shows about a stretch of an Event's log.
struct EventLogSummary: Equatable, Sendable {
    var sessions = 0
    var finished = 0
    var abandoned = 0
    var retakes = 0
    var printsEnqueued = 0
    var printsFinished = 0
    var cameraRecoveries = 0

    /// "Today: 23 Sessions · 4 retakes · 15 prints"
    func line(label: String = "Today") -> String {
        func n(_ count: Int, _ one: String, _ many: String) -> String { "\(count) \(count == 1 ? one : many)" }
        return "\(label): \(n(sessions, "Session", "Sessions")) · \(n(retakes, "retake", "retakes")) · \(n(printsFinished, "print", "prints"))"
    }
}

/// An append-only JSON-lines log in the Event's folder (`log.jsonl`). It rides along in the
/// export and answers "how many groups started, gave up, retook, printed?". Writes never throw:
/// logging must not disturb a Session.
struct EventLog: Sendable {
    static let fileName = "log.jsonl"
    let url: URL

    func append(_ entry: EventLogEntry) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard var line = try? encoder.encode(entry) else { return }
        line.append(0x0A)
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: url, options: .atomic)
        }
    }

    func entries() -> [EventLogEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(EventLogEntry.self, from: Data($0)) }
    }

    func summary(since start: Date = .distantPast) -> EventLogSummary {
        var summary = EventLogSummary()
        for entry in entries() where entry.at >= start {
            switch entry.kind {
            case .sessionStart: summary.sessions += 1
            case .sessionFinish: summary.finished += 1
            case .abandon: summary.abandoned += 1
            case .retake: summary.retakes += 1
            case .printEnqueued: summary.printsEnqueued += 1
            case .printFinished: summary.printsFinished += 1
            case .cameraRecovery: summary.cameraRecoveries += 1
            case .layoutSwitch, .remoteReprint, .remoteDelete, .remoteUnlock: break
            }
        }
        return summary
    }

    /// A booth day runs past midnight, so "today" starts at 6 am.
    static func startOfBoothDay(_ now: Date = Date(), calendar: Calendar = .current) -> Date {
        let shift: TimeInterval = 6 * 3600
        return calendar.startOfDay(for: now.addingTimeInterval(-shift)).addingTimeInterval(shift)
    }
}

extension EventStore {
    /// The current Event's log.
    var eventLog: EventLog { EventLog(url: eventDirectory.appendingPathComponent(EventLog.fileName)) }
}
