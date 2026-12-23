import SwiftUI

/// The Remote's password prompt for a locked Protected Event. The booth checks the
/// password exactly as Operator Mode does and unlocks this connection's Gallery only; its answer is a
/// wrong password (with the tries left), the lockout, or the Gallery listing. The password lives only
/// in this sheet's field until it's sent, and is cleared as it goes.
struct RemoteUnlockSheet: View {
    let gallery: RemoteGallery
    let eventName: String?
    let done: () -> Void

    @State private var password = ""
    @State private var refusal: String?
    @State private var lockedOut = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // No password content type: the phone shouldn't offer to save it.
                    SecureField("Event password", text: $password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused)
                        .onSubmit(unlock)
                        .disabled(gallery.isUnlocking || lockedOut)
                        .accessibilityIdentifier("remoteUnlockPassword")
                    Button(action: unlock) {
                        if gallery.isUnlocking {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("Unlocking at the booth…")
                            }
                        } else {
                            Text("Unlock")
                        }
                    }
                    .disabled(password.isEmpty || gallery.isUnlocking || lockedOut)
                    .accessibilityIdentifier("remoteUnlockSubmit")
                    if let refusal {
                        Label(refusal, systemImage: lockedOut ? "lock.slash" : "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("remoteUnlockError")
                            .accessibilityValue(lockedOut ? "lockedOut" : "wrongPassword")
                    }
                } header: {
                    Label("\(eventName ?? "This Event") is protected", systemImage: "lock.fill")
                } footer: {
                    Text("""
                    The booth checks the password and unlocks the Gallery on this phone only. It locks again after \
                    15 minutes without Gallery use, when this phone disconnects, or when it's locked at the iPad. \
                    After 5 wrong passwords the booth waits 10 minutes. Nothing is saved on this phone.
                    """)
                }
            }
            .navigationTitle("Unlock")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: close)
                        .disabled(gallery.isUnlocking)
                        .accessibilityIdentifier("remoteUnlockCancel")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("remoteUnlockSheet")
        .interactiveDismissDisabled(gallery.isUnlocking)
        .onAppear { focused = true }
        .onDisappear { password = "" }
    }

    private func close() {
        password = ""
        done()
    }

    private func unlock() {
        guard !password.isEmpty, !gallery.isUnlocking, !lockedOut else { return }
        let entered = password
        password = ""
        refusal = nil
        Task {
            switch await gallery.unlock(password: entered) {
            case .refused(let answer)?:
                lockedOut = answer.kind == .tooManyTries
                refusal = answer.message
                if !lockedOut { focused = true }
            case nil where gallery.phase == .locked:
                refusal = "No answer from the booth. Check the dashboard, then try again."
            default:
                done()
            }
        }
    }
}
