import AVKit
import SwiftUI

/// All Events' rescued outputs, including temporary copies and damaged inventory.
struct RecoveryView: View {
    @Environment(EventStore.self) private var store
    @State private var selected: MediaRecovery.Record?
    @State private var notice: String?
    @State private var refresh = 0

    private var inventory: MediaRecovery.Inventory {
        _ = refresh
        return store.recoveryInventory()
    }

    var body: some View {
        let snapshot = inventory
        List {
            Section {
                Text("Rescued captures are kept outside the Gallery. Reimport copies an item into its original Event without printing or saving it to Photos. Rescue copies remain available for existing Print Queue jobs.")
                    .foregroundStyle(.secondary)
            }
            if let notice { Section { Text(notice).accessibilityIdentifier("recoveryNotice") } }
            if !snapshot.issues.isEmpty {
                Section("Recovery inventory incomplete") {
                    ForEach(snapshot.issues, id: \.self) { issue in
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("recoveryInventoryIssue")
                    }
                }
            }
            if snapshot.records.isEmpty && snapshot.issues.isEmpty {
                ContentUnavailableView("No rescued captures", systemImage: "externaldrive.badge.checkmark")
            }
            ForEach(snapshot.records) { record in
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(record.payload?.kind ?? (record.sealedFolder != nil ? "Protected capture" : "Unidentified capture")).font(.headline)
                        Text(record.eventName ?? "Unknown Event")
                        Text("Event ID: \(record.eventID.uuidString)").font(.caption).textSelection(.enabled)
                        if let date = record.capturedAt {
                            Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                        }
                        if record.payload?.isTest == true {
                            Label("Test Session — excluded from Gallery and Event export", systemImage: "testtube.2")
                        }
                        if record.isTemporary {
                            Label("Temporary copy — export or reimport soon; iPadOS can remove it", systemImage: "clock.badge.exclamationmark")
                                .foregroundStyle(.orange)
                        }
                        Text(record.reason).font(.caption).foregroundStyle(.secondary)
                        if let issue = record.issue { Text(issue).foregroundStyle(.orange) }
                        if record.isImported { Label("Already reimported", systemImage: "checkmark.circle") }
                    }
                    if let url = record.fileURL {
                        HStack {
                            Button("Preview", systemImage: "eye") { selected = record }
                                .accessibilityIdentifier("previewRecovery")
                            Spacer()
                            ShareLink(item: url)
                        }
                        .buttonStyle(.borderless)
                    }
                    Button(record.isImported ? "Verify reimport" : "Reimport into original Event", systemImage: "square.and.arrow.down") {
                        do {
                            try store.reimportRecovery(record)
                            notice = "Reimported into \(record.eventName ?? "the original Event"). The rescue source has been kept."
                        } catch { notice = error.localizedDescription }
                        refresh += 1
                    }
                    .disabled(!record.canImport)
                    .accessibilityIdentifier("reimportRecovery")
                }
            }
        }
        .navigationTitle("Recovery")
        .compactBackToBooth()
        .accessibilityIdentifier("screen.Recovery")
        .toolbar { Button("Refresh", systemImage: "arrow.clockwise") { refresh += 1 } }
        .sheet(item: $selected) { record in
            RecoveryPreview(record: record) { selected = nil }
        }
        .operatorIdleHold(selected != nil)
    }
}

private struct RecoveryPreview: View {
    let record: MediaRecovery.Record
    let done: () -> Void
    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            Group {
                if let url = record.fileURL {
                    switch url.pathExtension.lowercased() {
                    case "gif": AnimatedGif(url: url, maxPixel: 1600)
                    case "mov", "mp4":
                        VideoPlayer(player: player)
                            .onAppear {
                                AudioRoute.useSpeaker()
                                let video = AVPlayer(url: url)
                                player = video
                                video.play()
                            }
                            .onDisappear { player?.pause() }
                    default:
                        if let image = UIImage(contentsOfFile: url.path) {
                            Image(uiImage: image).resizable().scaledToFit()
                        } else { ContentUnavailableView("Preview unavailable", systemImage: "photo.badge.exclamationmark") }
                    }
                } else { ContentUnavailableView("File unavailable", systemImage: "externaldrive.badge.exclamationmark") }
            }
            .background(Color.black)
            .navigationTitle(record.payload?.kind ?? (record.sealedFolder != nil ? "Protected capture" : "Rescued capture"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if let url = record.fileURL { ShareLink(item: url) }
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done", action: done) }
            }
        }
    }
}
