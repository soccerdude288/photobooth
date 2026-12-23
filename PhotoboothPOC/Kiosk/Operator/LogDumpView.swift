import SwiftUI

/// Diagnostics → Send logs: posts the booth's logs to `scripts/log-server.py` on a Mac on the
/// same network. Servers found over Bonjour are listed; an address can be typed instead.
struct LogDumpView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var dump = LogDump()
    @AppStorage(LogDump.addressKey) private var address = ""
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if dump.servers.isEmpty {
                        Label("Looking for a log server…", systemImage: "antenna.radiowaves.left.and.right")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(dump.servers) { server in
                        Button {
                            Task { await dump.send(to: server.endpoint, from: env) }
                        } label: {
                            Label(server.name, systemImage: "desktopcomputer")
                        }
                        .disabled(dump.state == .sending)
                        .accessibilityIdentifier("logServer")
                    }
                } header: {
                    Text("On this network")
                } footer: {
                    Text("On the Mac, run scripts/log-server.py from this project. Tap it here to send.")
                }

                Section("Or type an address") {
                    TextField("mac-name.local:8765", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .focused($typing)
                        .submitLabel(.send)
                        .onSubmit(sendToAddress)
                    Button("Send to this address", action: sendToAddress)
                        .disabled(LogDump.endpoint(forAddress: address) == nil || dump.state == .sending)
                }

                Section {
                    status
                } footer: {
                    Text("Sends the camera log (every guest screen change, camera and printer event), the Event log, and this device's state. No photos or videos.")
                }
            }
            .navigationTitle("Send logs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .operatorIdleHold(typing || dump.state == .sending)
        .onAppear { dump.browse() }
        .onDisappear { dump.stopBrowsing() }
    }

    @ViewBuilder
    private var status: some View {
        switch dump.state {
        case .idle:
            Text("Not sent yet").foregroundStyle(.secondary)
        case .sending:
            HStack { ProgressView(); Text("Sending…") }
        case .sent(let detail):
            Label(detail, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                .accessibilityIdentifier("logDumpSent")
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    private func sendToAddress() {
        guard let endpoint = LogDump.endpoint(forAddress: address) else { return }
        typing = false
        Task { await dump.send(to: endpoint, from: env) }
    }
}
