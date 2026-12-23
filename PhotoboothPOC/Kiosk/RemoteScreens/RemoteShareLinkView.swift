import SwiftUI
import UIKit

/// The Remote's Gallery → QR code: a Composite's share page, as Review showed it.
/// The Operator holds the phone up for a guest to scan, or sends the link (Messages, AirDrop, Copy).
/// Only the address: no request goes to the share site from here.
struct RemoteShareLinkView: View {
    let url: URL
    let title: String

    @State private var qr: UIImage?
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Group {
                    if let qr {
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: 360, maxHeight: 360)
                .aspectRatio(1, contentMode: .fit)
                .padding(16)
                .background(.white, in: RoundedRectangle(cornerRadius: 20))
                .accessibilityElement()
                .accessibilityLabel("QR code for this photo")
                .accessibilityValue(url.absoluteString)
                .accessibilityIdentifier("remoteShareQR")

                Text("Scan with a phone's camera to open the photo and download it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Text(url.absoluteString)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("remoteShareURL")

                HStack(spacing: 12) {
                    ShareLink(item: url) {
                        Label("Share link", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("remoteShareLink")
                    Button {
                        UIPasteboard.general.url = url
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy link", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("remoteCopyLink")
                }
                .controlSize(.large)
                .frame(maxWidth: 420)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("QR code")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("remoteShareLinkPage")
        .task(id: url) { qr = QRCodeImage.make(for: url, pixels: 900) }
    }
}
