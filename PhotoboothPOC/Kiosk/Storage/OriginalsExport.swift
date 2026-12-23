import Foundation

/// How an export lays out Original Shots so a person can match them up, and the card manifest
/// beside them:
///
///     Originals/<session time> <layout>/1.jpg   one folder per Session, Shots by position
///     card-files.csv                            one row per Original Shot, with its card file
///     README.txt                                what the card files are
///
/// Paths are relative to the export's top folder, as the zip holds them.
struct OriginalsExport {
    struct Entry: Hashable {
        var source: URL
        /// `/`-separated path inside the export's top folder.
        var path: String
        var date: Date
    }

    static let manifestFileName = "card-files.csv"
    static let readmeFileName = "README.txt"

    private(set) var entries: [Entry] = []
    private var rows: [[String]] = []

    /// `sessions` are each saved Composite with its Original Shots; only Composites that are still
    /// in the Event and not from a Test Session belong here. `compositePath` is the Composite's
    /// own path in the export.
    init(_ sessions: [(composite: Composite, compositePath: String, originals: [OriginalShot])]) {
        var used: Set<String> = []
        for session in sessions.sorted(by: { $0.composite.createdAt < $1.composite.createdAt }) where !session.composite.isTest {
            guard !session.originals.isEmpty else { continue }
            let base = Self.folderName(for: session.composite)
            var folder = base
            var suffix = 2
            while used.contains(folder) { folder = "\(base) \(suffix)"; suffix += 1 }
            used.insert(folder)
            for original in session.originals.sorted(by: { $0.position < $1.position }) {
                let path = "Originals/\(folder)/\(original.position).jpg"
                entries.append(Entry(source: original.fileURL, path: path, date: original.takenAt))
                rows.append([Self.timeFormatter.string(from: session.composite.createdAt), session.compositePath,
                             String(original.position), path, original.cardFilename ?? ""])
            }
        }
    }

    /// `card-files.csv`: a header row, then one row per Original Shot. The card filename is blank
    /// when the Shot has none (the Fallback Camera).
    var manifest: String {
        let header = "session time,composite file,position,original shot file,card filename"
        return ([header] + rows.map { $0.map(Self.field).joined(separator: ",") }).joined(separator: "\r\n") + "\r\n"
    }

    static let readme = """
        This export holds the Event's Composites, GIFs and Guestbook Messages.

        Originals/ holds each Photo Session's Original Shots at the size the Event kept (Full, Large \
        or Print): one folder per Session, named by its time and Layout, with the Shots numbered in \
        the order they were taken.

        card-files.csv lists every Original Shot with its Session, its Composite and the Main \
        Camera's file for it on the memory card. The card files are the full-size versions; copy \
        the card along with this export. A blank card filename means the Shot has no card copy \
        (it came from the device's own camera).

        """

    /// `<session time> <layout>`, safe as a folder name on Windows and macOS (Windows also drops a
    /// trailing dot).
    static func folderName(for composite: Composite) -> String {
        let layout = composite.layoutName.components(separatedBy: unsafeCharacters).joined(separator: "-")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let time = folderTimeFormatter.string(from: composite.createdAt)
        return layout.isEmpty ? time : "\(time) \(layout)"
    }

    private static let unsafeCharacters = CharacterSet(charactersIn: "<>:\"/\\|?*").union(.controlCharacters)

    private static let folderTimeFormatter = formatter("yyyy-MM-dd HH.mm.ss")
    private static let timeFormatter = formatter("yyyy-MM-dd HH:mm:ss")

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = format
        return formatter
    }

    private static func field(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Writes `card-files.csv` and `README.txt` into `folder`.
    func writeManifest(into folder: URL) throws {
        try Data(manifest.utf8).write(to: folder.appendingPathComponent(Self.manifestFileName), options: .atomic)
        try Data(Self.readme.utf8).write(to: folder.appendingPathComponent(Self.readmeFileName), options: .atomic)
    }
}

/// An export refused before it starts.
enum EventExportError: LocalizedError, Equatable {
    case notEnoughSpace(needed: Int64, available: Int64)

    var errorDescription: String? {
        switch self {
        case .notEnoughSpace(let needed, let available):
            let format = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            return "There isn't enough free space. This export needs about \(format(needed)) and the device has \(format(available)) free. "
                + "Free up space (for example, delete an Event you've already exported) and try again."
        }
    }
}

extension EventStore {
    /// An export stages a copy and a zip (or decrypts and zips), so it needs about twice the
    /// Event's exported size free.
    static let exportSpaceFactor: Int64 = 2

    /// Free space for an export in temporary storage; nil when the system won't say.
    nonisolated static func freeTemporarySpace() -> Int64? {
        let values = try? FileManager.default.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// Bytes of an Event folder that go into its export: everything but Test Sessions and the Reel.
    func exportableSize(ofEventDirectory dir: URL) -> Int64 {
        let fm = FileManager.default
        let left = ["TestSessions", "Reel"].reduce(Int64(0)) { $0 + Self.sizeOnDisk(of: dir.appendingPathComponent($1), fileManager: fm) }
        return max(0, Self.sizeOnDisk(of: dir, fileManager: fm) - left)
    }

    /// Throws `EventExportError.notEnoughSpace` unless there's room to export the Event in `dir`.
    func checkExportSpace(forEventDirectory dir: URL) throws {
        let needed = exportableSize(ofEventDirectory: dir) * Self.exportSpaceFactor
        guard let available = availableExportSpace(), available < needed else { return }
        throw EventExportError.notEnoughSpace(needed: needed, available: available)
    }

    /// An ordinary Event's Original Shots for one Composite, read from `<event dir>/Originals/<id>/`
    /// (any Event, not just the current one), in Shot order.
    nonisolated static func plainOriginals(for compositeID: UUID, inEventDirectory dir: URL) -> [OriginalShot] {
        let fm = FileManager.default
        let directory = dir.appendingPathComponent(OriginalShot.folder(for: compositeID), isDirectory: true)
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        return files.filter { $0.pathExtension == "json" }.compactMap { url -> OriginalShot? in
            guard let data = try? Data(contentsOf: url), var original = try? decoder.decode(OriginalShot.self, from: data) else { return nil }
            original.fileURL = directory.appendingPathComponent(original.fileURL.lastPathComponent)
            return fm.fileExists(atPath: original.fileURL.path) ? original : nil
        }.sorted { $0.position < $1.position }
    }
}
