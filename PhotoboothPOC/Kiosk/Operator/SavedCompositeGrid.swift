import SwiftUI

/// Shared browser for persisted guest and test prints.
struct SavedCompositeGrid: View {
    let composites: [Composite]
    let emptyMessage: String
    /// When set, the detail sheet offers a Reprint button that calls it.
    var reprint: ((Composite) -> Void)?

    @State private var selected: Composite?
    /// The open viewer's QR code (Get QR code, its page and any failure).
    @State private var qr = CompositeQRCodeModel()

    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 16)]

    var body: some View {
        Group {
            if composites.isEmpty {
                ContentUnavailableView(emptyMessage, systemImage: "photo.on.rectangle")
            } else {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(composites) { composite in
                        Button { selected = composite } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                SavedCompositeImage(composite: composite)
                                    .frame(height: 180)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                Text(composite.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                Text(composite.layoutName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if composite.retaken { RetakenBadge(id: "retakenTag") }
                                if composite.shareURL != nil {
                                    // Its share page is on the site: the viewer shows the QR code.
                                    Label("QR code", systemImage: "qrcode")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .accessibilityElement(children: .combine)
                                        .accessibilityIdentifier("qrCodeTag")
                                }
                                if !composite.sourceCompositeIDs.isEmpty {
                                    // A collage made after the Event from its Original Shots (`CollageBuilder`).
                                    Text(composite.sourceCompositeIDs.count > 1 ? "Made from several Sessions" : "Made from a Session's Shots")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .accessibilityIdentifier("collageCaption")
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("savedComposite")
                    }
                }
            }
        }
        .onChange(of: selected?.id) { qr = CompositeQRCodeModel() }
        .sheet(item: $selected) { composite in
            NavigationStack {
                SavedCompositeImage(composite: composite)
                    .padding(24)
                    .background(Color.black)
                    .overlay(alignment: .topLeading) {
                        if composite.retaken { RetakenBadge(id: "retakenBadge").padding(12) }
                    }
                    .navigationTitle(composite.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .navigationBarTitleDisplayMode(.inline)
                    .compositeQRCode(qr, for: composite)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            ShareLink(item: composite.fileURL)
                                .accessibilityIdentifier("shareComposite")
                        }
                        ToolbarItem(placement: .bottomBar) {
                            CompositeQRCodeButton(model: qr, composite: composite)
                        }
                        ToolbarItem(placement: .bottomBar) {
                            DeleteEverywhereButton(item: .composite(composite)) { selected = nil }
                        }
                        if let reprint {
                            ToolbarItem(placement: .primaryAction) {
                                Button("Reprint", systemImage: "printer.fill") {
                                    reprint(composite)
                                    selected = nil
                                }
                                .accessibilityIdentifier("reprint")
                            }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { selected = nil }
                        }
                    }
            }
        }
        .operatorIdleHold(selected != nil || qr.uploading)
    }
}

/// Marks a Retaken Composite: the guests chose Retake, so it was never printed or exported.
private struct RetakenBadge: View {
    let id: String

    var body: some View {
        Label("Retaken", systemImage: "arrow.counterclockwise")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.orange.opacity(0.9)))
            .foregroundStyle(.black)
            .accessibilityIdentifier(id)
    }
}

private struct SavedCompositeImage: View {
    let composite: Composite

    var body: some View {
        Group {
            if let image = composite.loadImage() {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel("Saved photo")
            } else {
                ContentUnavailableView("Photo unavailable", systemImage: "photo.badge.exclamationmark")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
