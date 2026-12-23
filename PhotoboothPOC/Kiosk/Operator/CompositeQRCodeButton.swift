import SwiftUI

/// The Gallery viewer's QR code: **QR code** opens the Composite's share page
/// when it has one; **Get QR code** uploads it first (`CompositeShareUpload`) when the booth has a token
/// and the Event isn't Protected. Nothing shows otherwise.
@MainActor
@Observable
final class CompositeQRCodeModel {
    /// The link Get QR code got (the viewer's `Composite` is the grid's copy, taken before it).
    var uploaded: URL?
    var uploading = false
    var showing = false
    var failure: CompositeShareUpload.Failure?

    func url(for composite: Composite) -> URL? { uploaded ?? composite.shareURL }

    func upload(_ composite: Composite, store: EventStore) {
        guard !uploading else { return }
        uploading = true
        Task {
            defer { uploading = false }
            do {
                let kept = try await CompositeShareUpload(store: store).upload(composite)
                uploaded = kept.shareURL
                showing = true
            } catch {
                failure = (error as? CompositeShareUpload.Failure) ?? .upload(.badResponse)
            }
        }
    }
}

/// The viewer's toolbar button. Its page and failure alert hang on the viewer (`compositeQRCode`):
/// an alert attached inside a toolbar item didn't present on the iPhone.
struct CompositeQRCodeButton: View {
    @Environment(EventStore.self) private var store

    let model: CompositeQRCodeModel
    let composite: Composite

    var body: some View {
        if model.url(for: composite) != nil {
            Button("QR code", systemImage: "qrcode") { model.showing = true }
                .accessibilityIdentifier("galleryQRCode")
        } else if CompositeShareUpload(store: store).isOffered {
            if model.uploading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Uploading…")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("galleryQRUploading")
            } else {
                Button("Get QR code", systemImage: "qrcode") { model.upload(composite, store: store) }
                    .accessibilityIdentifier("getQRCode")
            }
        }
    }
}

extension View {
    /// The QR code page (pushed) and the failure alert for `CompositeQRCodeButton`.
    func compositeQRCode(_ model: CompositeQRCodeModel, for composite: Composite) -> some View {
        @Bindable var model = model
        return navigationDestination(isPresented: $model.showing) {
            if let url = model.url(for: composite) {
                RemoteShareLinkView(url: url, title: composite.createdAt.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .alert("Couldn't get a QR code", isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.failure?.operatorMessage ?? "")
        }
    }
}
