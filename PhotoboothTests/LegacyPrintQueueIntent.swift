import Foundation
@testable import PhotoboothPOC

/// The intent file an older build's Print Queue deletion left beside `print-queue.json`, built by hand.
/// Nothing in the app writes one now that the deletion journal does this, but a file left
/// by an older build is still reconciled at launch, so tests make one as
/// that build did once it had saved the intent: the records of the removed Prints, with whether each
/// Composite's metadata was present, the queue's order, and the queue saved without them.
enum LegacyPrintQueueIntent {
    struct Source {
        var path: String
        var isDirectory = false
    }

    struct Malformed: Error {}

    /// Writes the intent for the saved Prints in `removed` and returns its URL. `rolledBack` leaves the
    /// queue file as it was, as an older build did after a failed file deletion.
    @discardableResult
    static func write(storage: URL, removing removed: Set<Print.ID>, sources: [Source],
                      completionSource: String? = nil, rolledBack: Bool = false) throws -> URL {
        guard var queue = try JSONSerialization.jsonObject(with: Data(contentsOf: storage)) as? [String: Any],
              let prints = queue["prints"] as? [[String: Any]] else { throw Malformed() }
        func printID(_ record: [String: Any]) -> UUID? {
            ((record["print"] as? [String: Any])?["id"] as? String).flatMap(UUID.init(uuidString:))
        }
        let root = storage.deletingLastPathComponent()
        let records = try prints.filter { printID($0).map(removed.contains) == true }.map { record -> [String: Any] in
            guard let path = record["relativeCompositePath"] as? String,
                  let compositeID = ((record["print"] as? [String: Any])?["composite"] as? [String: Any])?["id"] as? String
            else { throw Malformed() }
            let metadata = root.appendingPathComponent(path).deletingLastPathComponent().appendingPathComponent("\(compositeID).json")
            var record = record
            record["metadataPresent"] = FileManager.default.fileExists(atPath: metadata.path)
            return record
        }
        var intent: [String: Any] = [
            "version": 1,
            "sources": sources.map { ["path": $0.path, "isDirectory": $0.isDirectory] },
            "records": records,
            "originalOrder": prints.compactMap { printID($0)?.uuidString },
        ]
        if let completionSource { intent["completionSource"] = completionSource }
        let url = storage.appendingPathExtension("deletion.json")
        try JSONSerialization.data(withJSONObject: intent).write(to: url, options: .atomic)
        if !rolledBack {
            queue["prints"] = prints.filter { printID($0).map(removed.contains) != true }
            try JSONSerialization.data(withJSONObject: queue).write(to: storage, options: .atomic)
        }
        return url
    }
}
