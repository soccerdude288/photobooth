import SwiftUI

/// The Remote's Scare the next one: arms a jump scare for the booth's next Photo
/// Session, or shows that one is armed with a Disarm button. Only shown when the Event has the scare on.
struct RemoteScareSection: View {
    let row: RemoteDashboard.ScareRow
    let busy: Bool
    let send: (RemoteCommand) -> Void

    var body: some View {
        Section {
            if row.armed {
                Label("Armed — the next photo Session gets a scare", systemImage: "bolt.heart.fill")
                    .font(.headline)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("remoteScareArmed")
                Button("Disarm", role: .destructive) { send(.disarmScare) }
                    .disabled(busy || row.blocker == RemoteDashboard.notConnected)
                    .accessibilityIdentifier("remoteDisarmScare")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Button { send(.armScare) } label: {
                        Label("Scare the next one", systemImage: "theatermasks.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(row.blocker != nil || busy)
                    .accessibilityIdentifier("remoteArmScare")
                    if let blocker = row.blocker {
                        Text(blocker).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Jump scare")
        } footer: {
            Text("The booth plays it just before the last photo of its next photo Session. Nothing changes at the booth until then.")
        }
    }
}
