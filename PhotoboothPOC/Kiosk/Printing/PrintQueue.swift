import Foundation
import Observation

/// A persistent FIFO Print Queue. Each paper copy is sent separately because the printer has no
/// queue of its own. A recovered printer resumes the oldest waiting Print automatically.
/// The Operator can pause it: the sheet already at the printer finishes and nothing new starts
/// until resume. The paused flag is saved with the queue.
@Observable
@MainActor
final class PrintQueue {
    private(set) var items: [Print] = []
    /// Set by the Operator. A paused queue lets the sheet at the printer finish and sends nothing new.
    private(set) var isPaused = false
    /// Operator-visible failure to save or restore the queue; printing can continue in memory.
    private(set) var persistenceError: String? {
        didSet {
            if let persistenceError, persistenceError != oldValue { onPersistenceFailure?(persistenceError) }
        }
    }
    @ObservationIgnored var onPersistenceFailure: (@MainActor (String) -> Void)?
    @ObservationIgnored let printer: any PhotoPrinter
    /// File URL for `print-queue.json`; nil keeps the queue in memory.
    @ObservationIgnored let storageURL: URL?
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var blockedTimer: Task<Void, Never>?
    /// This device left booth role: no sheet is sent again (not saved, unlike a pause).
    @ObservationIgnored private var isStopped = false
    /// Kit runs (`-hardwareTest`): how many more sheets may be sent; nil is no limit. At 0 every Print
    /// waits as if paused, so a test sees the queue without using paper (`-hardwarePrint` allows one).
    @ObservationIgnored var sheetLimit: Int?
    private var blockedTooLong = false
    @ObservationIgnored private var completedCopies: [Print.ID: Int] = [:]
    /// The sheet the printer has accepted for a Print. While set, the queue asks the printer
    /// about it and never sends that sheet again until the printer says it ended unprinted.
    private var acceptedJobs: [Print.ID: AcceptedPrintJob] = [:]
    @ObservationIgnored private var attempts: [Print.ID: Int] = [:]
    @ObservationIgnored private var deletingSources: [UUID: [DeletionSource]] = [:]
    @ObservationIgnored private var interruptedSources: [DeletionSource] = []
    @ObservationIgnored private var reconciliationError: String?
    @ObservationIgnored private var blocksAllSources = false
    /// Composites named by deletion journal entries that launch replay couldn't finish.
    /// Their Prints are never sent, cancelled or retried until a relaunch finishes the deletion.
    @ObservationIgnored private let journaledComposites: Set<Composite.ID>
    /// The same for Prints in the folders of an Event whose deletion replay couldn't finish.
    @ObservationIgnored private let journaledFolders: [DeletionSource]

    private struct DeletionSource {
        let url: URL
        let isDirectory: Bool

        func contains(_ fileURL: URL) -> Bool {
            let source = StoragePath.components(url)
            let candidate = StoragePath.components(fileURL)
            return isDirectory ? candidate.starts(with: source) : candidate == source
        }
    }

    enum SourceDeletionError: LocalizedError {
        case printing, deletionInProgress, invalidReservation

        var errorDescription: String? {
            switch self {
            case .printing: return "A copy is printing now. Wait for it to finish before deleting its source."
            case .deletionInProgress: return "These files are already being deleted. Wait for that deletion to finish."
            case .invalidReservation: return "The deletion is no longer active. Open the deletion page again."
            }
        }
    }

    /// Shown when the printer can't account for a sheet it accepted.
    nonisolated static let unknownJobReason = "Printer lost track of a sheet. Check the tray, then Retry or Cancel."

    /// The printer ended an accepted sheet without printing it, so sending it again is safe.
    private struct JobEnded: LocalizedError {
        let reason: String
        var errorDescription: String? { "The printer stopped the sheet (\(reason))." }
    }

    /// Called when every copy of a Print has come out of the printer.
    @ObservationIgnored var onFinished: (@MainActor (Print) -> Void)?

    /// The printer takes about this long per sheet; used for the guest-facing wait (`PrinterProfile`).
    nonisolated static let secondsPerSheet = PrinterProfile.current.secondsPerSheet

    private struct StoredPrint: Codable {
        var print: Print
        var relativeCompositePath: String
        var completedCopies: Int
        /// Absent in queues saved before accepted jobs were tracked.
        var acceptedJob: AcceptedPrintJob?
        /// Deletion intents remember whether metadata was present, so a crash between
        /// metadata and media removal can be surfaced without guessing how to rebuild it.
        var metadataPresent: Bool?
    }

    /// The intent file older builds wrote before changing the queue, read once at launch and never
    /// written now (the deletion journal took over). Only affected records are restored; the
    /// original order places them back ahead of surviving and subsequently enqueued Prints.
    private struct DeletionIntent: Codable {
        var version = 1
        var sources: [StoredSource]
        var records: [StoredPrint]
        var originalOrder: [Print.ID]
        /// Event recovery files intentionally survive Event deletion. Once its Event folder
        /// is absent, their Prints must stay cancelled as well.
        var completionSource: String?
    }

    /// The saved file. Queues saved before pausing existed are a bare `[StoredPrint]`.
    private struct StoredQueue: Codable {
        var paused: Bool
        var prints: [StoredPrint]
    }

    private struct StoredSource: Codable {
        var path: String
        var isDirectory: Bool
    }

    /// The queue's file name at the storage root.
    nonisolated static let fileName = "print-queue.json"

    /// The intent file older builds wrote. Still read and reconciled at launch; nothing writes it now.
    private var deletionURL: URL? {
        storageURL?.appendingPathExtension("deletion.json")
    }

    /// `heldComposites` and `heldFolders`: Composites, and Event and Recovery folders, whose deletion
    /// launch replay couldn't finish. Replay runs before the queue is built, so normally their Prints are
    /// already gone; these stay held if not.
    init(printer: any PhotoPrinter, storageURL: URL? = nil,
         clock: any Clock<Duration> = ContinuousClock(), heldComposites: Set<Composite.ID> = [],
         heldFolders: [URL] = []) {
        self.printer = printer
        self.storageURL = storageURL
        self.clock = clock
        self.journaledComposites = heldComposites
        self.journaledFolders = heldFolders.map { DeletionSource(url: $0, isDirectory: true) }
        load()
        reconcileInterruptedDeletion()
        observePrinter()
        unlockObserver = NotificationCenter.default.addObserver(forName: SealedMediaCache.didUnlock, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pump() }
        }
        updateBlockedState()
        pump()
    }

    @ObservationIgnored private var unlockObserver: NSObjectProtocol?

    /// A waiting Print of a Protected Event that can't be read until the Event is unlocked: one
    /// queued before a restart, with no in-memory copy. The queue passes over it meanwhile.
    private func waitsForUnlock(_ item: Print) -> Bool {
        item.status == .waiting && item.composite.fileURL.pathExtension == SealedFile.fileExtension
            && !SealedMediaCache.shared.canRead(item.composite.fileURL)
    }

    /// Prints waiting for their Protected Event to be unlocked.
    var lockedCount: Int {
        items.filter(waitsForUnlock).count
    }

    /// The next Print to work on: the first unfinished one, passing over Prints that wait for an unlock
    /// and Prints of a Composite whose deletion a relaunch still has to finish (they are never sent).
    private var head: Print? {
        items.first { $0.status != .done && !waitsForUnlock($0) && !isJournaled($0) }
    }

    /// True if a failed Print blocks the FIFO head, or the printer has been continuously
    /// not ready for at least 60 seconds while one or more Prints are pending.
    var isFailing: Bool {
        let head = items.first { $0.status != .done }
        if let head, case .failed = head.status { return true }
        return blockedTooLong && pendingCount > 0 && printer.status != .ready
    }

    var pendingCount: Int {
        items.filter { $0.status == .waiting || $0.status == .printing }.count
    }

    var failedItems: [Print] {
        items.filter { if case .failed = $0.status { return true }; return false }
    }

    /// 1-based place in line for a Print that has not finished (a failed Print ahead still
    /// holds the line, so it counts). Nil once done, cancelled or unknown.
    func position(of id: Print.ID) -> Int? {
        let line = items.filter { $0.status != .done }
        return line.firstIndex { $0.id == id }.map { $0 + 1 }
    }

    /// About how long until `id` has finished printing: every sheet still to come out of the
    /// Prints ahead of it, plus its own, at `secondsPerSheet` each.
    func estimatedWait(of id: Print.ID) -> Duration? {
        guard let position = position(of: id) else { return nil }
        let line = items.filter { $0.status != .done }.prefix(position)
        return Self.wait(forSheets: line.reduce(0) { $0 + remainingCopies(of: $1) })
    }

    /// The place a Print enqueued right now would take.
    var nextPosition: Int { items.filter { $0.status != .done }.count + 1 }

    /// About how long a Print of `copies` sheets enqueued right now would take.
    func estimatedWaitIfEnqueued(copies: Int) -> Duration {
        let ahead = items.filter { $0.status != .done }.reduce(0) { $0 + remainingCopies(of: $1) }
        return Self.wait(forSheets: ahead + max(1, copies))
    }

    private func remainingCopies(of item: Print) -> Int {
        max(0, item.copies - completedCopies[item.id, default: 0])
    }

    private static func wait(forSheets sheets: Int) -> Duration { .seconds(sheets * secondsPerSheet) }

    /// True while the printer holds a sheet of this Print that hasn't been confirmed yet.
    func hasAcceptedJob(_ id: Print.ID) -> Bool { acceptedJobs[id] != nil }

    @discardableResult
    func enqueue(_ composite: Composite, copies: Int) -> Print {
        let job = Print(composite: composite, copies: max(1, copies))
        items.append(job)
        persist()
        updateBlockedState()
        pump()
        return job
    }

    /// Stops sending sheets. The sheet already at the printer finishes; the rest of its Print
    /// and every later Print wait, in order, until `resume()`.
    func pause() {
        guard !isPaused else { return }
        isPaused = true
        persist()
    }

    /// The device is becoming a Remote: the sheet at the printer finishes, nothing else is sent,
    /// and the saved queue is left as it was for the next booth to pick up.
    func stop() {
        isStopped = true
        blockedTimer?.cancel()
        blockedTimer = nil
    }

    /// Carries on from the oldest waiting Print.
    func resume() {
        guard isPaused else { return }
        isPaused = false
        persist()
        updateBlockedState()
        pump()
    }

    func retry(_ id: Print.ID) {
        guard let i = items.firstIndex(where: { $0.id == id }),
              case .failed = items[i].status else { return }
        guard !sourceHasUnresolvedDeletion(items[i]) else {
            persistenceError = "This Print is held by an interrupted deletion. Restart to reconcile it before retrying."
            return
        }
        attempts[id] = 0
        items[i].status = .waiting
        persist()
        updateBlockedState()
        pump()
    }

    /// Removes a waiting or failed Print. An in-flight paper copy cannot be cancelled.
    func cancel(_ id: Print.ID) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].status != .printing else { return }
        guard !sourceHasUnresolvedDeletion(items[i]) else {
            persistenceError = "This Print is held by an interrupted deletion. Restart to reconcile it before cancelling."
            return
        }
        items.remove(at: i)
        completedCopies.removeValue(forKey: id)
        acceptedJobs.removeValue(forKey: id)
        attempts.removeValue(forKey: id)
        persist()
        updateBlockedState()
        pump()
    }

    /// Clear waiting Prints: cancels every Print that may be cancelled. A Print already printing
    /// finishes, and one held by an interrupted deletion stays. Returns how many went.
    @discardableResult
    func cancelWaiting() -> Int {
        cancel(items.filter { $0.status != .done }.map(\.id))
    }

    /// Cancels the chosen Prints that may be cancelled; the others stay. Returns how many went.
    @discardableResult
    func cancel(_ ids: [Print.ID]) -> Int {
        let chosen = ids.filter(canCancel)
        for id in chosen { cancel(id) }
        return chosen.count
    }

    /// Prints that Clear waiting Prints would cancel.
    var cancellableCount: Int {
        items.filter { $0.status != .done && canCancel($0.id) }.count
    }

    func canCancel(_ id: Print.ID) -> Bool {
        guard let item = items.first(where: { $0.id == id }) else { return false }
        return item.status != .printing && !sourceHasUnresolvedDeletion(item)
    }

    func canRetry(_ id: Print.ID) -> Bool {
        guard let item = items.first(where: { $0.id == id }), case .failed = item.status else { return false }
        return !sourceHasUnresolvedDeletion(item)
    }

    /// Holds matching sources through the asynchronous Photos confirmation. A held FIFO head
    /// pauses the line; later Prints never overtake it. Existing in-flight Prints are refused.
    func beginDeletingSource(at url: URL, isDirectory: Bool = false) throws -> UUID {
        try beginDeletingSources(at: [url], isDirectory: isDirectory)
    }

    /// Reserves all directories belonging to one Event, including its recovery staging folder.
    func beginDeletingSources(at urls: [URL], isDirectory: Bool) throws -> UUID {
        let sources = urls.map { DeletionSource(url: $0, isDirectory: isDirectory) }
        guard !blocksAllSources, !interruptedSources.contains(where: { existing in
            sources.contains { existing.contains($0.url) || $0.contains(existing.url) }
        }) else { throw SourceDeletionError.deletionInProgress }
        guard !items.contains(where: { item in
            item.status == .printing && sources.contains { $0.contains(item.composite.fileURL) }
        }) else {
            throw SourceDeletionError.printing
        }
        guard !deletingSources.values.joined().contains(where: { existing in
            sources.contains { existing.contains($0.url) || $0.contains(existing.url) }
        }) else {
            throw SourceDeletionError.deletionInProgress
        }
        let id = UUID()
        deletingSources[id] = sources
        return id
    }

    /// Delete everywhere's Print Queue step: drops every Print of the held Composite,
    /// waiting, failed or done, including any enqueued since the deletion page was planned. Writes no
    /// intent file: the deletion journal is the record. Nothing to drop saves nothing. If the save fails
    /// the Prints are still dropped here, so none is sent this session, and the error is thrown so the
    /// journal keeps the step for the next launch.
    func removePrints(of compositeID: Composite.ID, heldBy id: UUID) throws {
        try removePrints(heldBy: id) { $0.composite.id == compositeID }
    }

    /// Event deletion's Print Queue step: drops every Print in the held folders (the Event folder and
    /// its Recovery folder), as `removePrints(of:heldBy:)` does for a Composite.
    func removePrints(heldBy id: UUID) throws {
        try removePrints(heldBy: id) { _ in false }
    }

    private func removePrints(heldBy id: UUID, alsoMatching extra: (Print) -> Bool) throws {
        guard let sources = deletingSources[id] else { throw SourceDeletionError.invalidReservation }
        let matches = { (item: Print) in extra(item) || sources.contains { $0.contains(item.composite.fileURL) } }
        let removed = items.filter(matches)
        guard !removed.contains(where: { $0.status == .printing }) else { throw SourceDeletionError.printing }
        guard !removed.isEmpty else { return }
        items.removeAll(where: matches)
        for item in removed {
            completedCopies.removeValue(forKey: item.id)
            acceptedJobs.removeValue(forKey: item.id)
            attempts.removeValue(forKey: item.id)
        }
        updateBlockedState()
        try persist(items)
    }

    /// Replay's Print Queue step, before the queue is built: removes every saved Print of `compositeID`
    /// from the file at `storageURL`, keeping the rest and the paused flag as saved. A missing file has
    /// nothing to remove; an unreadable one throws, so the journal keeps the step.
    static func removeSavedPrints(of compositeID: Composite.ID, storageURL: URL) throws {
        try removeSavedPrints(storageURL: storageURL) { $0.print.composite.id == compositeID }
    }

    /// Replay's step for a deleted Event: removes every saved Print whose Composite lies in one of the
    /// root-relative `folders` (compared by path component, so `Events/one` doesn't match `Events/one-more`).
    static func removeSavedPrints(inFolders folders: [String], storageURL: URL) throws {
        let prefixes = folders.map { $0.split(separator: "/") }
        try removeSavedPrints(storageURL: storageURL) { record in
            let path = record.relativeCompositePath.split(separator: "/")
            return prefixes.contains { path.count > $0.count && path.starts(with: $0) }
        }
    }

    private static func removeSavedPrints(storageURL: URL, where matches: (StoredPrint) -> Bool) throws {
        guard FileManager.default.fileExists(atPath: storageURL.path) else { return }
        let data = try Data(contentsOf: storageURL)
        var stored: StoredQueue
        if let legacy = try? JSONDecoder().decode([StoredPrint].self, from: data) {
            stored = StoredQueue(paused: false, prints: legacy)
        } else {
            stored = try JSONDecoder().decode(StoredQueue.self, from: data)
        }
        let count = stored.prints.count
        stored.prints.removeAll(where: matches)
        guard stored.prints.count != count else { return }
        try JSONEncoder().encode(stored).write(to: storageURL, options: .atomic)
    }

    /// Always release the hold, including after Photos cancellation or filesystem failure.
    func endDeletingSource(_ id: UUID) {
        deletingSources.removeValue(forKey: id)
        updateBlockedState()
        pump()
    }

    private func sourceIsHeld(_ item: Print) -> Bool {
        sourceHasUnresolvedDeletion(item)
            || deletingSources.values.joined().contains { $0.contains(item.composite.fileURL) }
    }

    private func sourceHasUnresolvedDeletion(_ item: Print) -> Bool {
        blocksAllSources || isJournaled(item)
            || interruptedSources.contains { $0.contains(item.composite.fileURL) }
    }

    private func isJournaled(_ item: Print) -> Bool {
        journaledComposites.contains(item.composite.id) || journaledFolders.contains { $0.contains(item.composite.fileURL) }
    }

    private func observePrinter() {
        withObservationTracking {
            _ = printer.status
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observePrinter()
                self?.updateBlockedState()
                self?.pump()
            }
        }
    }

    private func updateBlockedState() {
        if printer.status == .ready || pendingCount == 0 {
            blockedTimer?.cancel()
            blockedTimer = nil
            blockedTooLong = false
        } else if blockedTimer == nil && !blockedTooLong {
            blockedTimer = Task { [weak self, clock] in
                try? await clock.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self else { return }
                self.blockedTimer = nil
                if self.printer.status != .ready && self.pendingCount > 0 { self.blockedTooLong = true }
            }
        }
    }

    private func pump() {
        guard worker == nil, !isStopped, !isPaused, sheetLimit != 0, printer.status == .ready,
              let head, head.status == .waiting,
              !sourceIsHeld(head) else { return }
        worker = Task { [weak self] in
            await self?.run()
        }
    }

    private func run() async {
        defer { worker = nil; updateBlockedState(); pump() }
        while !isStopped, !isPaused, sheetLimit != 0, printer.status == .ready,
              let head, head.status == .waiting,
              !sourceIsHeld(head) {
            let id = head.id
            update(id) { $0.status = .printing }
            do {
                // One call per sheet preserves progress when paper runs out between copies.
                // A sheet the printer already accepted is asked about, never sent again.
                let outcome: AcceptedJobOutcome
                if let job = acceptedJobs[id] {
                    outcome = try await printer.resume(job)
                } else {
                    // Counted before sending, so a sheet that fails after leaving still uses it up.
                    sheetLimit = sheetLimit.map { $0 - 1 }
                    outcome = try await printer.printSheet(head.composite) { [weak self] job in
                        // Saved before the printer is polled, so a relaunch can reconcile it.
                        self?.acceptedJobs[id] = job
                        self?.persist()
                    }
                }
                // Any outcome settles the sheet; only a thrown error leaves it to reconcile.
                acceptedJobs[id] = nil
                switch outcome {
                case .completed: break
                case .ended(let reason): throw JobEnded(reason: reason)
                case .unknown:
                    // It may have printed. Resending could duplicate it, so the Operator decides:
                    // Retry sends it again, Cancel drops it.
                    update(id) { $0.status = .failed(reason: Self.unknownJobReason) }
                    return
                }
                completedCopies[id, default: 0] += 1
                attempts[id] = 0
                if completedCopies[id, default: 0] >= head.copies {
                    update(id) { $0.status = .done }
                    if let finished = items.first(where: { $0.id == id }) { onFinished?(finished) }
                } else {
                    update(id) { $0.status = .waiting }
                }
            } catch {
                let count = attempts[id, default: 0] + 1
                attempts[id] = count
                if count >= 3 {
                    let reason = error.localizedDescription
                    update(id) { $0.status = .failed(reason: reason) }
                } else {
                    update(id) { $0.status = .waiting }
                }
                // A not-ready printer waits for observation; a ready printer can retry now.
                if printer.status != .ready || count >= 3 { break }
            }
        }
    }

    private func update(_ id: Print.ID, _ change: (inout Print) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        persist()
        updateBlockedState()
    }

    private func persist() {
        // The throwing variant records the failure for Operator Mode.
        try? persist(items)
    }

    private func relativePath(for url: URL) throws -> String {
        guard let storageURL, url.isFileURL else { throw CocoaError(.fileReadInvalidFileName) }
        let root = storageURL.deletingLastPathComponent()
        guard let relative = StoragePath.relative(url, to: root),
              StoragePath.isWithin(url, root, resolvingSymlinks: true) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return relative
    }

    private func sourceURL(for relative: String) throws -> URL {
        guard let storageURL, !relative.isEmpty, !relative.hasPrefix("/"),
              !relative.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
                  $0.isEmpty || $0 == "." || $0 == ".."
              }) else { throw CocoaError(.fileReadInvalidFileName) }
        let url = storageURL.deletingLastPathComponent().appendingPathComponent(relative)
        guard try relativePath(for: url) == relative else { throw CocoaError(.fileReadInvalidFileName) }
        return url
    }

    /// A permissions/read failure is uncertainty, not evidence that deletion succeeded.
    private func sourceExists(at url: URL) throws -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return true
        } catch {
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain,
               error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError { return false }
            throw error
        }
    }

    private func clearDeletionIntent() {
        guard let deletionURL else { return }
        do {
            if FileManager.default.fileExists(atPath: deletionURL.path) {
                try FileManager.default.removeItem(at: deletionURL)
            }
            interruptedSources = []
            reconciliationError = nil
        } catch {
            reconciliationError = "Couldn't finish reconciling the Print Queue deletion: \(error.localizedDescription)"
            persistenceError = reconciliationError
        }
    }

    private func reconcileInterruptedDeletion() {
        guard let deletionURL, FileManager.default.fileExists(atPath: deletionURL.path) else { return }
        // If validation fails before the affected sources can be trusted, keep all work held.
        blocksAllSources = true
        do {
            guard persistenceError == nil else { throw CocoaError(.fileReadCorruptFile) }
            let intent = try JSONDecoder().decode(DeletionIntent.self, from: Data(contentsOf: deletionURL))
            guard intent.version == 1, !intent.sources.isEmpty, !intent.records.isEmpty,
                  Set(intent.originalOrder).count == intent.originalOrder.count,
                  Set(intent.records.map { $0.print.id }).count == intent.records.count,
                  intent.records.allSatisfy({ intent.originalOrder.contains($0.print.id) }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let sources = try intent.sources.map {
                DeletionSource(url: try sourceURL(for: $0.path), isDirectory: $0.isDirectory)
            }
            let completion = try intent.completionSource.map(sourceURL)
            if let completion {
                guard sources.contains(where: { $0.isDirectory && $0.url == completion }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
            let committed = try completion.map { try !sourceExists(at: $0) } ?? false
            var restored: [Print] = []
            var progress: [Print.ID: Int] = [:]
            var metadataMissing = false
            for record in intent.records {
                let url = try sourceURL(for: record.relativeCompositePath)
                guard sources.contains(where: { $0.contains(url) }), record.print.copies > 0,
                      (0...record.print.copies).contains(record.completedCopies) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                if let existing = items.first(where: { $0.id == record.print.id }) {
                    guard existing.composite.id == record.print.composite.id,
                          StoragePath.key(existing.composite.fileURL) == StoragePath.key(url),
                          existing.copies == record.print.copies else { throw CocoaError(.fileReadCorruptFile) }
                }
                if !committed, try sourceExists(at: url) {
                    if record.metadataPresent == true {
                        let metadata = url.deletingLastPathComponent()
                            .appendingPathComponent("\(record.print.composite.id.uuidString).json")
                        _ = try relativePath(for: metadata)
                        if try !sourceExists(at: metadata) { metadataMissing = true }
                    }
                    var composite = record.print.composite
                    composite.fileURL = url
                    let count = max(record.completedCopies, completedCopies[record.print.id, default: 0])
                    let status: Print.Status = count >= record.print.copies ? .done
                        : record.print.status == .printing ? .waiting : record.print.status
                    restored.append(Print(id: record.print.id, composite: composite, copies: record.print.copies,
                                          status: status, createdAt: record.print.createdAt))
                    progress[record.print.id] = count
                    if status != .done, acceptedJobs[record.print.id] == nil {
                        acceptedJobs[record.print.id] = record.acceptedJob
                    }
                }
            }
            let recorded = Set(intent.records.map { $0.print.id })
            // New Prints can be enqueued while a failed deletion is held. They must follow
            // the same media-existence decision instead of escaping reconciliation.
            let additional = items.filter { item in
                !recorded.contains(item.id) && sources.contains { $0.contains(item.composite.fileURL) }
            }
            for item in additional {
                if !committed, try sourceExists(at: item.composite.fileURL) {
                    restored.append(item)
                    progress[item.id] = completedCopies[item.id, default: 0]
                }
            }
            interruptedSources = sources
            blocksAllSources = false
            let affected = recorded.union(additional.map(\.id))
            var merged = items.filter { !affected.contains($0.id) } + restored
            let order = Dictionary(uniqueKeysWithValues: intent.originalOrder.enumerated().map { ($0.element, $0.offset) })
            let currentOrder = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, $0.offset) })
            merged = merged.enumerated().sorted {
                let left = order[$0.element.id] ?? intent.originalOrder.count + (currentOrder[$0.element.id] ?? $0.offset)
                let right = order[$1.element.id] ?? intent.originalOrder.count + (currentOrder[$1.element.id] ?? $1.offset)
                return left < right
            }.map(\.element)
            // Keep the evidence and hold in place if restoring the queue fails.
            for (id, count) in progress { completedCopies[id] = count }
            try persist(merged)
            items = merged
            for id in affected where !progress.keys.contains(id) {
                completedCopies.removeValue(forKey: id)
                acceptedJobs.removeValue(forKey: id)
                attempts.removeValue(forKey: id)
            }
            clearDeletionIntent()
            if reconciliationError == nil, metadataMissing || restored.count != affected.count {
                reconciliationError = "The Print Queue recovered an interrupted deletion. Some local files were removed; check the Event's metadata, email requests and Photos references before using those items."
                persistenceError = reconciliationError
            }
        } catch {
            reconciliationError = "Couldn't reconcile an interrupted Print Queue deletion. Its saved intent was kept; printing affected sources is paused: \(error.localizedDescription)"
            persistenceError = reconciliationError
        }
    }

    private func persist(_ snapshot: [Print]) throws {
        guard let storageURL else { return }
        let root = storageURL.deletingLastPathComponent()
        let records = snapshot.map { item -> StoredPrint in
            let relative = StoragePath.relative(item.composite.fileURL, to: root) ?? item.composite.fileURL.lastPathComponent
            return StoredPrint(print: item, relativeCompositePath: relative,
                               completedCopies: completedCopies[item.id, default: 0],
                               acceptedJob: acceptedJobs[item.id])
        }
        do {
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(StoredQueue(paused: isPaused, prints: records)).write(to: storageURL, options: .atomic)
            persistenceError = reconciliationError
        } catch {
            persistenceError = "Couldn't save the Print Queue: \(error.localizedDescription)"
            throw error
        }
    }

    private func load() {
        guard let storageURL, FileManager.default.fileExists(atPath: storageURL.path) else { return }
        let records: [StoredPrint]
        let paused: Bool
        do {
            let data = try Data(contentsOf: storageURL)
            if let legacy = try? JSONDecoder().decode([StoredPrint].self, from: data) {
                (records, paused) = (legacy, false)
            } else {
                let stored = try JSONDecoder().decode(StoredQueue.self, from: data)
                (records, paused) = (stored.prints, stored.paused)
            }
            guard Set(records.map { $0.print.id }).count == records.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            for record in records { _ = try sourceURL(for: record.relativeCompositePath) }
        } catch {
            persistenceError = "Couldn't restore the Print Queue: \(error.localizedDescription)"
            return
        }
        isPaused = paused
        for record in records {
            var item = record.print
            var composite = item.composite
            // All paths were validated before accepting any record.
            composite.fileURL = storageURL.deletingLastPathComponent().appendingPathComponent(record.relativeCompositePath)
            item = Print(id: item.id, composite: composite, copies: item.copies,
                         status: item.status, createdAt: item.createdAt)
            // An interrupted sheet resumes as waiting; a saved accepted job makes the queue ask
            // the printer about it before anything is sent.
            if item.status == .printing { item.status = .waiting }
            items.append(item)
            completedCopies[item.id] = min(max(0, record.completedCopies), item.copies)
            acceptedJobs[item.id] = record.acceptedJob
        }
    }
}
