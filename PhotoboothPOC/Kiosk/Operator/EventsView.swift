import SwiftUI
import UIKit

/// Events: every Event on this device with its size and contents; start a new one, duplicate one
/// without its Gallery, switch to one, export one through the share sheet (a zip of its folder, with
/// `emails.csv` of the guests' email requests), delete past ones, delete an Event's Original Shots to
/// free space. Warns when free space runs low.
struct EventsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(EventStore.self) private var store
    @Environment(PrintQueue.self) private var printQueue
    @Environment(KioskRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var widthClass

    private struct Row: Identifiable {
        let event: Event
        let summary: EventStore.EventSummary
        let emailCount: Int
        let originalsBytes: Int64
        var id: UUID { event.id }
    }

    @State private var rows: [Row] = []
    @State private var namingNewEvent = false
    @State private var duplicatingEvent: Event?
    @State private var pendingDelete: Event?
    @State private var deletionError: String?
    @State private var exportURL: URL?
    @State private var exportError: String?
    @State private var reelEvent: Event?
    /// A Protected Event action waiting for the password; it runs once the unlock sheet closes.
    @State private var pendingUnlock: ProtectedAction?
    @State private var afterUnlock: ProtectedAction?
    /// A Protected Event to export: asks for the zip's own password.
    @State private var protectedExport: Event?
    @State private var protectedNotice: String?
    /// Delete originals: the plan waiting for the Operator's confirmation, then the deletion running.
    @State private var originalsPlan: OriginalsDeletionPlan?
    @State private var originalsWork: OriginalsWork?
    @State private var originalsError: String?
    /// Deleted from this device, but the Photos confirmation was declined.
    @State private var originalsLeftBehind: String?

    private struct OriginalsWork: Equatable {
        enum Phase { case planning, deleting }
        let eventID: UUID
        let phase: Phase
        var label: String { phase == .planning ? "Checking original Shots…" : "Deleting original Shots…" }
    }

    private enum ProtectedAction: Identifiable {
        case reel(Event), export(Event), deleteOriginals(Event)
        var event: Event { switch self { case .reel(let e), .export(let e), .deleteOriginals(let e): e } }
        var id: String {
            switch self {
            case .reel(let e): "reel-\(e.id)"
            case .export(let e): "export-\(e.id)"
            case .deleteOriginals(let e): "originals-\(e.id)"
            }
        }
    }

    /// Below this the booth is close to losing Composites (matches the yellow Status rule).
    private static let lowSpaceBytes: Int64 = 5_000_000_000

    var body: some View {
        List {
            if let free = env.device.storageFreeBytes, free < Self.lowSpaceBytes {
                Section {
                    Label("Only \(Self.format(free)) free on this device. Export and delete old Events before the next party.",
                          systemImage: "externaldrive.fill.badge.exclamationmark")
                        .foregroundStyle(free < 1_000_000_000 ? .red : .orange)
                        .accessibilityIdentifier("lowSpaceWarning")
                }
            }
            Section {
                ForEach(rows) { row in
                    eventRow(row)
                }
            }
        }
        .navigationTitle("Events")
        .operatorIdleHold(namingNewEvent)
        .operatorIdleHold(duplicatingEvent != nil)
        .operatorIdleHold(pendingDelete != nil)
        .operatorIdleHold(deletionError != nil)
        .operatorIdleHold(exportURL != nil)
        .operatorIdleHold(exportError != nil)
        .operatorIdleHold(reelEvent != nil)
        .operatorIdleHold(pendingUnlock != nil)
        .operatorIdleHold(protectedExport != nil)
        .operatorIdleHold(protectedNotice != nil)
        .operatorIdleHold(originalsPlan != nil || originalsWork != nil || originalsError != nil || originalsLeftBehind != nil)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Event…", systemImage: "plus") { namingNewEvent = true }
                .accessibilityIdentifier("newEvent")
            }
        }
        .task(id: reloadKey) { reload() }
        .task {
            // `-screen reelSheet`: open the sheet on the current Event for a screenshot.
            if KioskLaunch.screen == .reelSheet { reelEvent = store.event }
        }
        .sheet(item: $reelEvent) { event in
            ReelSheet(event: event, directory: store.directory(forEvent: event.id),
                      contentDirectory: event.isProtected ? store.reelContentDirectory(forEvent: event) : nil) { reelEvent = nil }
        }
        .sheet(item: $pendingUnlock, onDismiss: {
            if let action = afterUnlock { afterUnlock = nil; perform(action) }
        }) { action in
            NavigationStack {
                UnlockEventForm()
                    .navigationTitle("Unlock \(action.event.name)")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { pendingUnlock = nil } } }
            }
            // Unlocked at the iPad; a Remote's unlock opens nothing here.
            .onChange(of: store.isUnlockedAtBooth) { _, unlocked in
                if unlocked { afterUnlock = action; pendingUnlock = nil }
            }
        }
        .sheet(item: $protectedExport) { event in
            ProtectedExportSheet(event: event) { protectedExport = nil }
        }
        .alert("Protected Event", isPresented: Binding(get: { protectedNotice != nil }, set: { if !$0 { protectedNotice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(protectedNotice ?? "")
        }
        .sheet(isPresented: $namingNewEvent) {
            NewEventSheet { namingNewEvent = false }
        }
        .sheet(item: $duplicatingEvent) { source in
            NewEventSheet(duplicating: source) { duplicatingEvent = nil }
        }
        .confirmationDialog("Delete \(pendingDelete?.name ?? "Event")?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("Delete Event and its photos", role: .destructive) {
                if let event = pendingDelete {
                    do {
                        try EventDeleter(store: store, printQueue: printQueue).delete(event.id)
                        reload()
                    } catch {
                        deletionError = error.localizedDescription
                    }
                }
                pendingDelete = nil
            }
        } message: {
            Text("Its photos, GIFs, Guestbook Messages and queued Prints are removed from this device. Emergency recovery copies are retained for the host to recover separately. A copy currently printing must finish first. This can't be undone.")
        }
        .modifier(OriginalsDeletionDialogs(plan: $originalsPlan, error: $originalsError, leftBehind: $originalsLeftBehind) { plan in
            Task { await deleteOriginals(plan) }
        })
        .sheet(item: Binding(get: { exportURL.map(ExportItem.init) }, set: { if $0 == nil { exportURL = nil } })) { item in
            ShareSheet(items: [item.url])
                .presentationDetents([.medium, .large])
        }
        .alert("Couldn't export", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
        .alert("Couldn't delete Event", isPresented: Binding(get: { deletionError != nil }, set: { if !$0 { deletionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deletionError ?? "")
        }
    }

    private var reloadKey: String { "\(store.event.id)-\(store.event.name)-\(store.contentRevision)" }

    private func reload() {
        rows = store.allEvents().map {
            Row(event: $0, summary: store.summary(forEvent: $0.id), emailCount: store.shareRecordCount(forEvent: $0.id),
                originalsBytes: store.originalsSize(forEvent: $0.id))
        }
    }

    private func eventRow(_ row: Row) -> some View {
        let isCurrent = row.id == store.event.id
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(row.event.name).font(.headline)
                    if row.event.isProtected {
                        Image(systemName: "lock.fill")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Protected")
                            .accessibilityIdentifier("protectedEventBadge")
                    }
                    if isCurrent {
                        Text("Current")
                            .font(.caption.bold())
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(Capsule().fill(SnapSpotBrand.flashCoral))
                            .foregroundStyle(.black)
                    }
                }
                Text("\(row.event.createdAt.formatted(date: .abbreviated, time: .omitted)) · \(Self.format(row.summary.bytesOnDisk)) · "
                     + "\(row.summary.compositeCount) \(row.summary.compositeCount == 1 ? "photo" : "photos") · "
                     + "\(row.summary.guestbookMessageCount) \(row.summary.guestbookMessageCount == 1 ? "message" : "messages") · "
                     + "\(row.emailCount) \(row.emailCount == 1 ? "email" : "emails")")
                    .font(.subheadline).foregroundStyle(.secondary)
                if row.originalsBytes > 0 {
                    Text("Original Shots: \(Self.format(row.originalsBytes))")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("originalsSize")
                }
                if let work = originalsWork, work.eventID == row.id {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(work.label)
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("originalsWork")
                }
            }
            Spacer(minLength: 8)
            if !isCurrent {
                Button("Use") { store.switchToEvent(id: row.id) }
                    .buttonStyle(.bordered)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("switchEvent")
            }
            if widthClass == .compact {
                moreMenu(for: row, isCurrent: isCurrent, includePrimary: true)
            } else {
                Button("Party reel", systemImage: "film.stack") { request(.reel(row.event)) }
                    .buttonStyle(.bordered)
                    .labelStyle(.titleAndIcon)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("makeReelForEvent")
                Button("Export", systemImage: "square.and.arrow.up") { request(.export(row.event)) }
                    .buttonStyle(.bordered)
                    .labelStyle(.titleAndIcon)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("exportEvent")
                moreMenu(for: row, isCurrent: isCurrent, includePrimary: false)
            }
        }
        .padding(.vertical, 4)
    }

    private func moreMenu(for row: Row, isCurrent: Bool, includePrimary: Bool) -> some View {
        Menu {
            Section {
                if includePrimary {
                    Button("Make party reel…", systemImage: "film.stack") { request(.reel(row.event)) }
                        .accessibilityIdentifier("makeReelForEvent")
                    Button("Export…", systemImage: "square.and.arrow.up") { request(.export(row.event)) }
                        .accessibilityIdentifier("exportEvent")
                }
                Button("Duplicate…", systemImage: "square.on.square") { duplicatingEvent = row.event }
                    .accessibilityIdentifier("duplicateEvent")
            }
            if row.originalsBytes > 0 || !isCurrent {
                Section {
                    if row.originalsBytes > 0 {
                        Button("Delete original Shots…", systemImage: "trash", role: .destructive) {
                            request(.deleteOriginals(row.event))
                        }
                        .disabled(originalsWork != nil)
                        .accessibilityIdentifier("deleteOriginals")
                    }
                    if !isCurrent {
                        Button("Delete Event…", systemImage: "trash", role: .destructive) {
                            pendingDelete = row.event
                        }
                        .accessibilityIdentifier("deleteEvent")
                    }
                }
            }
        } label: {
            Label("More", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .frame(minWidth: 20, minHeight: 22)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("More actions for \(row.event.name)")
        .accessibilityIdentifier("eventMoreActions")
    }

    /// A Protected Event's reel, export or Delete originals needs it current and unlocked first.
    private func request(_ action: ProtectedAction) {
        let event = action.event
        guard event.isProtected else { perform(action); return }
        guard event.id == store.event.id else {
            protectedNotice = "Tap Use on \(event.name) first, then unlock it with its password."
            return
        }
        if store.isUnlockedAtBooth { perform(action) } else { pendingUnlock = action }
    }

    private func perform(_ action: ProtectedAction) {
        switch action {
        case .reel(let event): reelEvent = event
        case .export(let event):
            if event.isProtected { protectedExport = event } else { export(event) }
        case .deleteOriginals(let event): Task { await planOriginals(event) }
        }
    }

    /// Waits for a Session's Original Shots save still running before it plans or deletes.
    private var deleter: EverywhereDeleter {
        let flow = env.flow
        return EverywhereDeleter(store: store, printQueue: printQueue, originalsSave: { flow.originalsSave })
    }

    private func planOriginals(_ event: Event) async {
        guard originalsWork == nil else { return }
        originalsWork = OriginalsWork(eventID: event.id, phase: .planning)
        defer { originalsWork = nil }
        let plan = await deleter.planOriginals(for: event)
        if let error = plan.photosIndexError {
            originalsError = "The Photos index is unavailable, so original Shots can't be deleted until it is repaired in Status. \(error)"
        } else {
            originalsPlan = plan
        }
    }

    private func deleteOriginals(_ plan: OriginalsDeletionPlan) async {
        guard originalsWork == nil else { return }
        originalsWork = OriginalsWork(eventID: plan.event.id, phase: .deleting)
        defer { originalsWork = nil }
        do {
            if case .photosLeftBehind(let count) = try await deleter.deleteOriginals(plan) {
                originalsLeftBehind = "They were deleted from this device. \(count) cop\(count == 1 ? "y was" : "ies were") left "
                    + "in the Photos app; Status → Photos items left behind lists \(count == 1 ? "it" : "them")."
            }
        } catch {
            originalsError = error.localizedDescription
        }
        reload()
    }

    fileprivate static func originalsMessage(_ plan: OriginalsDeletionPlan) -> String {
        if let error = plan.photosIndexError {
            return "The Photos index is unavailable, so original Shots can't be deleted until it is repaired in Status. \(error)"
        }
        var lines = ["Frees \(format(plan.bytes)) on this device. Its Composites, GIFs and Guestbook Messages stay."]
        if !plan.photosAccess {
            lines.append("Photos access is off, so their copies in the Photos app stay. Delete everywhere on a photo still removes them later.")
        } else if !plan.photoIDs.isEmpty {
            lines.append("Their \(plan.photoIDs.count) \(plan.photoIDs.count == 1 ? "copy" : "copies") in the Photos app go next (iOS asks you to confirm). "
                         + "They're removed from this device first; if you cancel the iOS confirmation, only the Photos copies are left.")
        }
        lines.append("The camera's memory card still has the full-size copies. This can't be undone.")
        return lines.joined(separator: "\n\n")
    }

    private func export(_ event: Event) {
        do {
            exportURL = try store.exportArchive(forEvent: event.id)
        } catch {
            exportError = error.localizedDescription
        }
    }

    fileprivate static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Delete originals' confirmation (what it frees and what stays) and its error.
private struct OriginalsDeletionDialogs: ViewModifier {
    @Binding var plan: OriginalsDeletionPlan?
    @Binding var error: String?
    @Binding var leftBehind: String?
    let confirm: (OriginalsDeletionPlan) -> Void

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Delete \(plan?.event.name ?? "the Event")'s original Shots?", isPresented: Binding(
                get: { plan != nil }, set: { if !$0 { plan = nil } }), titleVisibility: .visible, presenting: plan) { plan in
                if plan.photosIndexError == nil {
                    Button("Delete originals", role: .destructive) { confirm(plan) }
                        .accessibilityIdentifier("confirmDeleteOriginals")
                }
            } message: { plan in
                Text(EventsView.originalsMessage(plan))
            }
            .alert("Couldn't delete originals", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(error ?? "")
            }
            .alert("Photos copies left behind", isPresented: Binding(get: { leftBehind != nil }, set: { if !$0 { leftBehind = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(leftBehind ?? "")
            }
    }
}

private struct ExportItem: Identifiable {
    let url: URL
    var id: URL { url }
}

/// UIKit's share sheet, for sharing a file that is made on demand.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
