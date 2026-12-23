import SwiftUI

/// Operator Mode → Device & tools → QR code sharing: the share site's address and upload token, and a
/// check that they work. Each Event turns the QR code on in Printing & saving (`Event.qrCodeOnReview`).
struct QRSharingSettingsView: View {
    @Environment(KioskRouter.self) private var router
    @State private var isSetUp = QRShareServices.isSetUp
    @State private var siteDraft = ""
    @State private var tokenDraft = ""
    @State private var saveError: String?
    @State private var confirmingRemove = false
    @State private var test: TokenTest = .idle

    private enum TokenTest: Equatable {
        case idle, running, passed
        case failed(String)
    }

    var body: some View {
        Form {
            Section {
                if isSetUp {
                    LabeledContent("Site", value: QRShareServices.site?.host() ?? "")
                        .accessibilityIdentifier("qrSharing.site")
                    LabeledContent("Upload token", value: "Saved")
                        .accessibilityIdentifier("qrSharing.tokenStatus")
                    Button {
                        runTest()
                    } label: {
                        HStack {
                            Text("Test token")
                            if test == .running { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(test == .running)
                    .accessibilityIdentifier("qrSharing.testToken")
                    testResult
                    Button("Remove site and token", role: .destructive) { confirmingRemove = true }
                        .accessibilityIdentifier("qrSharing.removeToken")
                } else {
                    TextField("photos.example.com", text: $siteDraft)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityLabel("Share site address")
                        .accessibilityIdentifier("qrSharing.siteField")
                    SecureField("Paste the upload token", text: $tokenDraft)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .accessibilityIdentifier("qrSharing.tokenField")
                    Button("Save", action: save)
                        .disabled(isBlank(siteDraft) || isBlank(tokenDraft))
                        .accessibilityIdentifier("qrSharing.saveToken")
                    if let saveError { Text(saveError).foregroundStyle(.red) }
                }
            } header: {
                Text("Share site")
            } footer: {
                Text("Your own server for the photos; none is built in. The token is kept in this device's Keychain only: never in an Event, an export or a log.")
            }

            Section {
                Label("Turn on Show a QR code on Review in each Event's Printing & saving. Review uploads the photo there and shows the QR code once it's up; guests scan it to open and download the photo.",
                      systemImage: "qrcode")
                Label("Needs internet. On the travel router alone, or if an upload fails, Review shows no QR code and carries on as usual. Protected Events never upload.",
                      systemImage: "wifi")
                    .accessibilityIdentifier("qrSharing.onlineNote")
            } header: {
                Text("How it works")
            }
        }
        .navigationTitle("QR code sharing")
        .confirmationDialog("Remove the share site and its token from this device?", isPresented: $confirmingRemove, titleVisibility: .visible) {
            Button("Remove site and token", role: .destructive) {
                QRShareServices.token.remove()
                ShareSite.remove()
                isSetUp = false
                test = .idle
            }
            .accessibilityIdentifier("qrSharing.confirmRemoveToken")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.QRSharing")
    }

    @ViewBuilder
    private var testResult: some View {
        switch test {
        case .idle, .running: EmptyView()
        case .passed:
            Label("The site accepts this token.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityIdentifier("qrSharing.testResult")
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .accessibilityIdentifier("qrSharing.testResult")
        }
    }

    private func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func save() {
        router.noteActivity()
        guard !isBlank(siteDraft), !isBlank(tokenDraft) else { return }
        guard ShareSite.save(siteDraft) else {
            saveError = "That isn't an https address."
            return
        }
        guard QRShareServices.token.save(tokenDraft) else {
            saveError = "The token couldn't be saved to the Keychain. Try again."
            return
        }
        saveError = nil
        siteDraft = ""
        tokenDraft = ""
        isSetUp = QRShareServices.isSetUp
        test = .idle
    }

    private func runTest() {
        router.noteActivity()
        test = .running
        Task {
            do {
                try await QRShareServices.uploader.checkToken()
                test = .passed
            } catch let error as PhotoUploadError {
                test = .failed(error.operatorMessage)
            } catch {
                test = .failed(PhotoUploadError.unreachable.operatorMessage)
            }
        }
    }
}
