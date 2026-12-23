import SwiftUI
import UIKit

/// Review's QR code (`Event.qrCodeOnReview`): uploads the Composite on screen in the background and,
/// only once the upload succeeds, shows a QR code for its share page. Nothing shows while it uploads,
/// if it fails (offline, the travel router, a refused token) or when the Event doesn't offer it, so
/// Review never waits on the network. A Layout switch hides it and uploads the new Composite.
struct ReviewQRCodeView: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(\.guestMetrics) private var m

    /// The QR code's side, in points.
    var side: CGFloat

    @State private var ready: Ready?

    private struct Ready: Equatable {
        let source: ObjectIdentifier
        let url: URL
        let image: UIImage
    }

    private var image: UIImage? { flow.compositeImage ?? flow.lastShotImage }

    /// The Composite to upload, or nil when Review shouldn't show a QR code right now.
    private var source: ObjectIdentifier? {
        guard QRShareServices.offers(flow), !flow.isSwitchingLayout, let image else { return nil }
        return ObjectIdentifier(image)
    }

    var body: some View {
        // A ZStack, not a Group: an empty Group has no view to run `.task` on, so nothing would upload.
        ZStack {
            if let ready, ready.source == source {
                card(ready)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .animation(.easeOut(duration: 0.3), value: ready?.source == source)
        .task(id: source) { await load() }
    }

    private func card(_ ready: Ready) -> some View {
        HStack(spacing: m.pick(20, compact: 12)) {
            Image(uiImage: ready.image)
                .interpolation(.none)
                .resizable()
                .frame(width: side, height: side)
                .padding(m.pick(10, compact: 6))
                .background(.white, in: RoundedRectangle(cornerRadius: m.scaled(14)))
                .overlay { RoundedRectangle(cornerRadius: m.scaled(14)).strokeBorder(theme.accent.opacity(0.6), lineWidth: 1.5) }
                .accessibilityLabel("QR code for your photo")
                .accessibilityValue(ready.url.absoluteString)
                .accessibilityIdentifier("reviewQRCode")
            VStack(alignment: .leading, spacing: m.pick(6, compact: 2)) {
                Text("Send it to your phone")
                    .font(theme.display(m.isCompact ? 26 : 32))
                    .tracking(theme.displayTracking(for: m.isCompact ? 26 : 32))
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                Text("Scan in one tap")
                    .font(theme.body(m.isCompact ? 20 : 24))
                    .foregroundStyle(theme.ink.opacity(0.76))
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reviewQRCodeCard")
    }

    private func load() async {
        guard let source, let image else { return }
        // The saved Composite this image is: `currentComposite` changes with `compositeImage`.
        let compositeID = flow.currentComposite?.id
        let box = UncheckedBox(image)
        let jpeg = await Task.detached(priority: .userInitiated) { box.value.jpegData(compressionQuality: 0.9) }.value
        guard let jpeg, !Task.isCancelled else { return }
        do {
            let upload = try await QRShareServices.uploader.upload(jpeg: jpeg)
            guard !Task.isCancelled else { return }
            guard let qr = QRCodeImage.make(for: upload.url) else {
                flow.log("QR: couldn't draw the QR code")
                return
            }
            flow.log("QR: uploaded the Composite")
            if let compositeID { flow.noteShareURL(upload.url, for: compositeID) }
            ready = Ready(source: source, url: upload.url, image: qr)
        } catch {
            // Never shown to guests: Review simply has no QR code.
            if !Task.isCancelled { flow.log("QR: upload failed (\(error))") }
        }
    }
}
