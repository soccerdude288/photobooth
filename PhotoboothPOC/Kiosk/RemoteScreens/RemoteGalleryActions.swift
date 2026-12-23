import SwiftUI

/// Reprint (Composites), the QR code (a Composite Review uploaded) and Delete everywhere for the item open
/// in the Remote's Gallery. The booth decides Reprint and Delete; its answer shows in `RemoteGalleryOutcomeBanner`.
struct RemoteGalleryActions: View {
    let gallery: RemoteGallery
    let item: RemoteMediaItem
    /// The item is gone at the booth (the viewer closes by itself; a Guestbook Message's sheet doesn't).
    var onDeleted: () -> Void = {}

    var body: some View {
        if item.canReprint {
            Menu {
                ForEach(1...4, id: \.self) { copies in
                    Button("\(copies) \(copies == 1 ? "copy" : "copies")") {
                        Task { await gallery.reprint(item, copies: copies) }
                    }
                }
            } label: {
                Label("Reprint", systemImage: "printer")
            }
            .disabled(gallery.isSending)
            .accessibilityIdentifier("remoteReprint")
        }
        if let url = item.shareURL {
            Spacer()
            // Pushed, like Delete everywhere below, for the same reason.
            NavigationLink {
                RemoteShareLinkView(url: url, title: RemoteGalleryView.title(item))
            } label: {
                Label("QR code", systemImage: "qrcode")
            }
            .accessibilityIdentifier("remoteQRCode")
        } else if item.canUploadForQRCode == true {
            Spacer()
            // The booth uploads it with its token; its answer opens the QR code page or shows in the banner.
            Button {
                Task { await gallery.uploadForQRCode(item) }
            } label: {
                if gallery.isSending {
                    ProgressView()
                } else {
                    Label("Get QR code", systemImage: "qrcode")
                }
            }
            .disabled(gallery.isSending)
            .accessibilityIdentifier("remoteGetQRCode")
        }
        Spacer()
        // Pushed inside the sheet's NavigationStack: a sheet presented from another sheet's toolbar
        // didn't open reliably on the iPad (`DeleteEverywhereButton`).
        NavigationLink {
            RemoteDeleteConfirmView(gallery: gallery, item: item, onDeleted: onDeleted)
        } label: {
            Label("Delete everywhere…", systemImage: "trash")
                .foregroundStyle(.red)
        }
        .disabled(gallery.isSending)
        .accessibilityIdentifier("remoteDeleteEverywhere")
    }
}

/// The phone's two-step confirm for Delete everywhere: first what goes, then a typed word. The booth
/// trusts neither: it plans the deletion itself and checks everything again.
struct RemoteDeleteConfirmView: View {
    let gallery: RemoteGallery
    let item: RemoteMediaItem
    let onDeleted: () -> Void

    /// What the Operator types to confirm.
    static let word = "DELETE"

    @State private var typing = false
    @State private var typed = ""
    @State private var refusal: String?
    @FocusState private var fieldFocused: Bool

    private var noun: String {
        switch item.kind {
        case .composite: return "photo"
        case .gif: return "GIF"
        case .message: return "Guestbook Message"
        }
    }

    private var matches: Bool {
        typed.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(Self.word) == .orderedSame
    }

    var body: some View {
        Form {
            if typing {
                typeStep
            } else {
                listStep
            }
        }
        .navigationTitle("Delete this \(noun)")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("remoteDeleteConfirm")
        .accessibilityValue(typing ? "type" : "list")
    }

    /// Step 1: everything that goes at the booth.
    @ViewBuilder
    private var listStep: some View {
        Section {
            ForEach(Self.whatGoes(item.kind), id: \.self) { line in
                Label(line, systemImage: "checkmark.circle.fill")
            }
        } header: {
            Text("Deleted everywhere at the booth")
        } footer: {
            Text("Photos copies need a tap on the iPad, so they wait in Status → Photos items left behind. This can't be undone. The camera's memory card keeps its own copy of every Shot.")
        }
        Section {
            Button("Continue") {
                typing = true
                fieldFocused = true
            }
            .accessibilityIdentifier("remoteDeleteContinue")
        }
    }

    /// Step 2: the typed word, then the booth's answer.
    @ViewBuilder
    private var typeStep: some View {
        Section {
            TextField(Self.word, text: $typed)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .focused($fieldFocused)
                .submitLabel(.done)
                .accessibilityIdentifier("remoteDeleteWord")
        } footer: {
            Text("Type \(Self.word) to delete this \(noun) everywhere.")
        }
        Section {
            Button("Delete everywhere", role: .destructive) {
                Task { await delete() }
            }
            .disabled(!matches || gallery.isSending)
            .accessibilityIdentifier("remoteDeleteNow")
            if gallery.isSending {
                ProgressView("Deleting at the booth…")
            }
        }
        if let refusal {
            Section {
                Text(refusal)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("remoteDeleteRefusal")
            }
        }
    }

    private func delete() async {
        refusal = nil
        fieldFocused = false
        let result = await gallery.deleteEverywhere(item)
        if result?.isDone == true {
            onDeleted()
        } else {
            refusal = gallery.outcome?.text ?? RemoteDashboard.outcome(of: .deleteEverywhere(mediaID: item.id), result)
        }
    }

    /// What Delete everywhere takes, as the iPad's delete page lists it.
    static func whatGoes(_ kind: RemoteMediaItem.Kind) -> [String] {
        switch kind {
        case .composite:
            return ["The photo, from the Gallery, export and Party Reel",
                    "Its Original Shots on the booth",
                    "Its Prints in the Print Queue",
                    "Collages made from its Shots",
                    "\"Email me\" requests for it",
                    "Its copies in the iPad's Photos app"]
        case .gif:
            return ["The GIF, from the Gallery, export and Party Reel",
                    "\"Email me\" requests for it",
                    "Its copy in the iPad's Photos app"]
        case .message:
            return ["The Guestbook Message, from the Gallery, export and Party Reel",
                    "Its copy in the iPad's Photos app"]
        }
    }
}

/// The booth's answer to the last Reprint or Delete everywhere. Tap to dismiss.
struct RemoteGalleryOutcomeBanner: View {
    let gallery: RemoteGallery

    var body: some View {
        if let outcome = gallery.outcome {
            Label(outcome.text, systemImage: outcome.isOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(outcome.isOK ? .green : .yellow)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .onTapGesture { gallery.clearOutcome() }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("remoteGalleryResult")
                .accessibilityValue(outcome.value)
        }
    }
}
