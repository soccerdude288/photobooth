import SwiftUI

/// This Event → Name & Look: the name, the Look (and print templates to match it), the accent and the logo.
struct NameAndLookView: View {
    @Environment(EventStore.self) private var store
    @Environment(KioskRouter.self) private var router
    @FocusState private var editingName: Bool
    /// Looks whose print-template offer the Operator waved off this visit.
    @State private var dismissedPrintOffers: Set<BoothLookID> = []
    @State private var overlayMessage: String?

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Event") {
                TextField("Name", text: $store.event.name)
                    .focused($editingName)
                    .accessibilityIdentifier("eventName")
            }
            LookSection()
            if let offer = printTemplateOffer {
                Section { printTemplateOfferRow(offer) }
            }
            if let overlayMessage {
                Section { Label(overlayMessage, systemImage: "info.circle").font(.subheadline).foregroundStyle(.secondary) }
            }
            BrandingSection()
            EventSaveErrorSection()
        }
        .navigationTitle("Name & Look")
        .operatorIdleHold(editingName)
        .onChange(of: store.event.name) { _, _ in router.noteActivity() }
    }

    /// Print templates in the Event's Look, offered (never applied) when the Event uses another
    /// Look's templates or the plain ones. Nil once the Operator dismisses it or the templates match.
    private var printTemplateOffer: PrintTemplates.Switch? {
        let look = store.event.themeID
        guard !dismissedPrintOffers.contains(look) else { return nil }
        let offer = PrintTemplates.suggestedSwitch(toLook: look.rawValue, collage: store.collageLayout,
                                                   single: store.singleLayout, strip: store.stripLayout)
        return offer.isEmpty ? nil : offer
    }

    private func printTemplateOfferRow(_ offer: PrintTemplates.Switch) -> some View {
        let look = store.event.themeID
        return VStack(alignment: .leading, spacing: 10) {
            Label("Match the prints to \(look.name)?", systemImage: "printer.dotmatrix").font(.headline)
            Text("Switch to the \(look.name) print templates so the print and the screen look like the same party. Your other settings stay as they are.")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack {
                Button("Use \(look.name) prints") {
                    if let id = offer.collageID, let layout = store.layouts.layout(id: id) {
                        overlayMessage = store.use(layout, for: .collage)
                    }
                    if let id = offer.singleID, let layout = store.layouts.layout(id: id) { store.use(layout, for: .single) }
                    if let id = offer.stripID, let layout = store.layouts.layout(id: id) { store.use(layout, for: .strip) }
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(SnapSpotBrand.inkOnCoral)
                .accessibilityIdentifier("printTemplates.switch")
                Button("Not now") { dismissedPrintOffers.insert(look) }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("printTemplates.dismiss")
            }
        }
    }
}
