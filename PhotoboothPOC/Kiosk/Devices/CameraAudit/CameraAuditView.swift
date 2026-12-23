import SwiftUI

/// The `-cameraAudit` screen: status and the running log while `CameraAuditSession` works.
struct CameraAuditView: View {
    @State private var session = CameraAuditSession()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Camera settings audit").font(.title2.bold())
            Text(session.status).accessibilityIdentifier("cameraAuditStatus")
            if let url = session.reportURL {
                Text("Report: Documents/camera-audit/\(url.lastPathComponent)")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ScrollView {
                Text(session.log.joined(separator: "\n"))
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding()
        .task { await session.start() }
    }
}
