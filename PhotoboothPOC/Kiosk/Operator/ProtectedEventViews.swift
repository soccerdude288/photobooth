import SwiftUI
import UIKit

/// New or duplicated Event: a name, optionally a password (typed twice). A Protected Event then
/// shows its one-time recovery key, which the Operator must confirm they've saved before closing.
struct NewEventSheet: View {
    @Environment(EventStore.self) private var store
    @Environment(KioskRouter.self) private var router
    let source: Event?
    var onClose: () -> Void

    static let minimumPasswordLength = 8

    @State private var name: String
    @State private var protect: Bool
    @State private var password = ""
    @State private var confirmation = ""
    @State private var creating = false
    @State private var error: String?
    @State private var recoveryKey: String?
    @State private var savedRecoveryKey = false

    init(duplicating source: Event? = nil, onClose: @escaping () -> Void) {
        self.source = source
        self.onClose = onClose
        _name = State(initialValue: source.map(Self.defaultDuplicateName(for:)) ?? "")
        _protect = State(initialValue: source?.isProtected ?? false)
    }

    static func defaultDuplicateName(for source: Event) -> String {
        let base = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? "Event copy" : "\(base) copy"
    }

    var body: some View {
        NavigationStack {
            Form {
                if let recoveryKey { recoveryStep(recoveryKey) } else { details }
            }
            .navigationTitle(recoveryKey == nil ? (source == nil ? "New Event" : "Duplicate Event") : "Recovery key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if recoveryKey == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", action: onClose).disabled(creating)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(source == nil ? "Start" : "Duplicate", action: create)
                            .disabled(!canCreate || creating)
                            .accessibilityIdentifier("createEvent")
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: onClose)
                            .disabled(!savedRecoveryKey)
                            .accessibilityIdentifier("recoveryKeyDone")
                    }
                }
            }
        }
        .interactiveDismissDisabled(creating || recoveryKey != nil)
        .onChange(of: name) { _, _ in router.noteActivity() }
        .onChange(of: password) { _, _ in router.noteActivity() }
        .onChange(of: confirmation) { _, _ in router.noteActivity() }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canCreate: Bool {
        guard !trimmedName.isEmpty else { return false }
        guard protect else { return true }
        return password.count >= Self.minimumPasswordLength && password == confirmation
    }

    @ViewBuilder
    private var details: some View {
        Section {
            TextField("Name", text: $name)
                .accessibilityIdentifier("newEventName")
        } footer: {
            if let source {
                Text("Copies \(source.name)'s settings, Look, Layouts, Overlay and logo without its Gallery. The booth switches to this Event.")
            } else {
                Text("The booth switches to this Event with default settings.")
            }
        }
        Section {
            Toggle("Protect with a password", isOn: $protect)
                .accessibilityIdentifier("protectEvent")
            if protect {
                SecureField("Password (at least \(Self.minimumPasswordLength) characters)", text: $password)
                    .textContentType(.newPassword)
                    .accessibilityIdentifier("eventPassword")
                SecureField("Type it again", text: $confirmation)
                    .textContentType(.newPassword)
                    .accessibilityIdentifier("eventPasswordConfirm")
                if !confirmation.isEmpty, password != confirmation {
                    Label("The passwords don't match.", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                }
            }
        } footer: {
            if protect {
                Text((source?.isProtected == true ? "Sets a new password and recovery key for the copy. " : "")
                     + "Photos, GIFs and Guestbook Messages are encrypted on this device and never saved to the Photos app. "
                     + "You'll need the password to view, reprint or export them. If you lose both the password and the "
                     + "recovery key shown next, nobody can open them. Protection can't be added or removed later.")
            } else if source?.isProtected == true {
                Text("The copy won't be protected with a password. Its settings stay as they were; you can turn on Save to Photos, recent photos or Review QR codes afterwards.")
            }
        }
        if creating {
            Section { ProgressView("Protecting the Event…") }
        }
        if let error {
            Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
        }
    }

    @ViewBuilder
    private func recoveryStep(_ key: String) -> some View {
        Section {
            Text(key)
                .font(.system(.title2, design: .monospaced).weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .accessibilityIdentifier("recoveryKey")
            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = key }
            ShareLink(item: key) { Label("Share…", systemImage: "square.and.arrow.up") }
        } header: {
            Text("\(trimmedName) is protected")
        } footer: {
            Text("This key opens the Event if the password is forgotten. It is shown only now and isn't kept on this device. "
                 + "Store it somewhere safe and away from the booth.")
        }
        Section {
            Toggle("I've saved the recovery key", isOn: $savedRecoveryKey)
                .accessibilityIdentifier("recoveryKeySaved")
        }
    }

    private func create() {
        guard canCreate else { return }
        if !protect {
            if let source {
                do {
                    try store.duplicateEvent(id: source.id, named: trimmedName)
                    onClose()
                } catch {
                    self.error = "Couldn't duplicate the Event: \(error.localizedDescription)"
                }
            } else {
                store.startNewEvent(named: trimmedName)
                onClose()
            }
            return
        }
        creating = true
        error = nil
        router.beginIdleHold()
        let sourceID = source?.id
        Task {
            defer { creating = false; router.endIdleHold() }
            do {
                if let sourceID {
                    recoveryKey = try await store.duplicateProtectedEvent(id: sourceID, named: trimmedName, password: password).recoveryKey
                } else {
                    recoveryKey = try await store.startProtectedEvent(named: trimmedName, password: password)
                }
                password = ""
                confirmation = ""
            } catch {
                self.error = sourceID == nil
                    ? "Couldn't protect the Event: \(error.localizedDescription)"
                    : "Couldn't duplicate the Event: \(error.localizedDescription)"
            }
        }
    }
}

/// Shows `content` once the current Event is unlocked at the iPad (or isn't protected); until then, a
/// password prompt. A Remote's unlock doesn't count here. Leaving Operator Mode locks the
/// Event again.
struct ProtectedContentGate<Content: View>: View {
    @Environment(EventStore.self) private var store
    @ViewBuilder var content: () -> Content

    var body: some View {
        if store.vaultState != .unprotected, !store.isUnlockedAtBooth {
            UnlockEventForm()
        } else {
            content()
        }
    }
}

/// Unlocks the current Protected Event with its password or recovery key.
struct UnlockEventForm: View {
    @Environment(EventStore.self) private var store
    @Environment(KioskRouter.self) private var router

    @State private var secret = ""
    @State private var useRecoveryKey = false
    @State private var unlocking = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                if useRecoveryKey {
                    TextField("Recovery key", text: $secret)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                        .accessibilityIdentifier("unlockRecoveryKey")
                } else {
                    SecureField("Password", text: $secret)
                        .textContentType(.password)
                        .onSubmit(unlock)
                        .accessibilityIdentifier("unlockPassword")
                }
                Button(action: unlock) {
                    if let progress = store.unlockProgress {
                        ProgressView(value: progress) { Text("Opening photos…") }
                    } else if unlocking {
                        ProgressView()
                    } else {
                        Text("Unlock")
                    }
                }
                .disabled(secret.isEmpty || unlocking)
                .accessibilityIdentifier("unlockEvent")
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("unlockError")
                }
            } header: {
                Label("\(store.event.name) is protected", systemImage: "lock.fill")
            } footer: {
                Text("Enter the Event's password to see, reprint or export its photos. Going back to the booth locks it again.")
            }
            Section {
                Toggle("Use the recovery key instead", isOn: $useRecoveryKey)
                    .accessibilityIdentifier("useRecoveryKey")
            }
            if store.isUnlockedOnlyByRemote {
                // A Remote's unlock opens nothing here; the iPad can still end it.
                Section {
                    Button("Lock it now", role: .destructive) { store.lock() }
                        .accessibilityIdentifier("lockRemoteUnlock")
                } header: {
                    Label("Unlocked from a Remote", systemImage: "iphone")
                } footer: {
                    Text("A paired phone unlocked this Event for its Gallery. It locks after 15 minutes without Gallery use or when the phone disconnects. Locking it here ends it now.")
                }
            }
        }
        .onChange(of: secret) { _, _ in router.noteActivity(); error = nil }
        .onChange(of: useRecoveryKey) { _, _ in secret = "" }
    }

    private func unlock() {
        guard !secret.isEmpty, !unlocking else { return }
        unlocking = true
        let entered = secret
        // Decrypting a big Event takes a while with nobody touching the screen.
        router.beginIdleHold()
        Task {
            defer { unlocking = false; router.endIdleHold() }
            do {
                if useRecoveryKey { try await store.unlock(recoveryKey: entered) } else { try await store.unlock(password: entered) }
                secret = ""
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Export for an unlocked Protected Event: a password for this zip (typed twice), then the share
/// sheet. The zip is removed once the share sheet closes.
struct ProtectedExportSheet: View {
    @Environment(EventStore.self) private var store
    @Environment(KioskRouter.self) private var router
    let event: Event
    var onClose: () -> Void

    @State private var password = ""
    @State private var confirmation = ""
    @State private var exporting = false
    @State private var error: String?
    @State private var zipURL: URL?

    private var canExport: Bool {
        password.count >= NewEventSheet.minimumPasswordLength && password == confirmation && !exporting
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Zip password (at least \(NewEventSheet.minimumPasswordLength) characters)", text: $password)
                        .textContentType(.newPassword)
                        .accessibilityIdentifier("zipPassword")
                    SecureField("Type it again", text: $confirmation)
                        .textContentType(.newPassword)
                        .accessibilityIdentifier("zipPasswordConfirm")
                    if !confirmation.isEmpty, password != confirmation {
                        Label("The passwords don't match.", systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    }
                } footer: {
                    Text("The photos, GIFs and Guestbook Messages go into an AES-256 encrypted zip that opens with this password. "
                         + "It can differ from the Event password, so you can give it to the host. "
                         + "Open it with 7-Zip, Keka, WinZip or Windows; the Mac's built-in Archive Utility can't.")
                }
                if exporting { Section { ProgressView("Encrypting…") } }
                if let error { Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) } }
            }
            .navigationTitle("Export \(event.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onClose).disabled(exporting) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export", action: export).disabled(!canExport).accessibilityIdentifier("exportZip")
                }
            }
        }
        .interactiveDismissDisabled(exporting)
        .onChange(of: password) { _, _ in router.noteActivity() }
        .onChange(of: confirmation) { _, _ in router.noteActivity() }
        .sheet(item: Binding(get: { zipURL.map(ZipItem.init) }, set: { if $0 == nil { finishSharing() } })) { item in
            ShareSheet(items: [item.url]).presentationDetents([.medium, .large])
        }
    }

    private func export() {
        guard canExport else { return }
        exporting = true
        error = nil
        router.beginIdleHold()
        let secret = password
        Task {
            defer { exporting = false; router.endIdleHold() }
            do {
                zipURL = try await store.exportProtectedArchive(password: secret)
                password = ""
                confirmation = ""
            } catch {
                self.error = "Couldn't export: \(error.localizedDescription)"
            }
        }
    }

    private func finishSharing() {
        if let zipURL { try? FileManager.default.removeItem(at: zipURL) }
        zipURL = nil
        onClose()
    }

    private struct ZipItem: Identifiable {
        let url: URL
        var id: URL { url }
    }
}
