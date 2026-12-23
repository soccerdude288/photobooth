import SwiftUI

/// This Event → Printing & saving: what comes out of the printer and what is kept.
struct PrintingAndSavingView: View {
    @Environment(EventStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Printing") {
                Toggle("Print Photo Sessions", isOn: $store.event.printingEnabled)
                    .accessibilityIdentifier("printingEnabled")
                if store.event.printingEnabled {
                    Toggle("Print only when a guest taps Print", isOn: $store.event.printsOnRequest)
                        .accessibilityIdentifier("printsOnRequest")
                    Stepper(value: $store.event.copiesPerSession, in: 1...4) {
                        LabeledContent("Copies per Session", value: "\(store.event.copiesPerSession)")
                    }
                    .accessibilityIdentifier("copiesPerSession")
                }
                Toggle("SnapSpot watermark on prints", isOn: $store.event.showBrandWatermark)
                    .accessibilityIdentifier("showBrandWatermark")
            }

            if store.event.isProtected {
                Section {
                    Label("Protected with a password", systemImage: "lock.fill")
                        .accessibilityIdentifier("protectedEventNote")
                } footer: {
                    Text("Photos, GIFs and Guestbook Messages are encrypted on this device and never saved to the Photos app or uploaded. The start screen doesn't show recent photos, Review shows no QR code, and guests can't leave an email address.")
                }
            } else {
                Section {
                    Toggle("Save to Photos", isOn: $store.event.saveToPhotos)
                        .accessibilityIdentifier("saveToPhotos")
                } header: {
                    Text("Photos app")
                } footer: {
                    Text("Photos, GIFs and Guestbook Messages also go to the SnapSpot Booth album in the Photos app. Test Sessions never do.")
                }
                QRCodeOnReviewSection()
            }

            OriginalsSection()
            EventSaveErrorSection()
        }
        .guestPreview(.print)
        .navigationTitle("Printing & saving")
    }
}

/// Printing & saving → QR code: Review uploads the Composite and shows a QR code once it's up
/// (`Event.qrCodeOnReview`). Not on a Protected Event.
private struct QRCodeOnReviewSection: View {
    @Environment(EventStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            Toggle("Show a QR code on Review", isOn: $store.event.qrCodeOnReview)
                .accessibilityIdentifier("qrCodeOnReview")
            if store.event.qrCodeOnReview, !QRShareServices.isSetUp {
                NavigationLink(value: OperatorRoute.qrSharing) {
                    Label("Set up QR code sharing", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                .accessibilityIdentifier("qrCodeNotSetUp")
            }
        } header: {
            Text("QR code")
        } footer: {
            Text("Review uploads each photo to \(QRShareServices.site?.host() ?? "your share site") and shows a QR code guests scan to download it. Needs internet: if the upload fails, Review shows no QR code. Test Sessions upload too.")
        }
    }
}
