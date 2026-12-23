import PhotosUI
import SwiftUI

/// Event look: the Looks, then the accent and the host logo.
struct ThemeSection: View {
    var body: some View {
        LookSection()
        BrandingSection()
    }
}

/// A picker of whole Looks, each drawn as its start screen.
struct LookSection: View {
    @Environment(EventStore.self) private var store

    var body: some View {
        Section("Look") {
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    ForEach(BoothLookID.allCases) { id in
                        lookCard(id)
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func lookCard(_ id: BoothLookID) -> some View {
        let look = BoothLook.resolve(id: id, customAccent: store.event.customAccent)
        let selected = store.event.themeID == id
        return Button { store.event.themeID = id } label: {
            VStack(alignment: .leading, spacing: 8) {
                LookPosterPreview(look: look, eventName: store.event.name.isEmpty ? "Your party" : store.event.name,
                                  logo: store.logoImage(for: .start, look: look), width: 300)
                    .overlay {
                        RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 4)
                    }
                HStack {
                    Text(id.name).font(.headline)
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                }
                Text(id.tagline).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 300, alignment: .leading)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("theme.\(id.rawValue)")
        .accessibilityLabel(id.name)
    }
}

/// The Look's accent and the host logo.
struct BrandingSection: View {
    @Environment(EventStore.self) private var store
    @State private var photoItem: PhotosPickerItem?
    @State private var pickingFile = false
    @State private var logoError = false

    private let accents = ["#FF4D6D", "#7B5CFF", "#FAF8F5", "#C4C9B0", "#D4C5A4", "#C8AE9D"]

    var body: some View {
        Section("Branding") {
            ColorPicker("Custom accent", selection: Binding(
                get: { ThemeAccent.color(store.event.customAccent ?? "") ?? BoothLook.resolve(id: store.event.themeID).accent },
                set: { store.event.customAccent = ThemeAccent.hex($0) }
            ), supportsOpacity: false)
            HStack {
                Text("Quick colours")
                Spacer()
                ForEach(accents, id: \.self) { hex in
                    Button { store.event.customAccent = hex } label: {
                        Circle().fill(ThemeAccent.color(hex) ?? .white)
                            .frame(width: 32, height: 32)
                            .overlay { Circle().strokeBorder(.white, lineWidth: store.event.customAccent == hex ? 3 : 0) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Accent \(hex)")
                }
                Button("Reset") { store.event.customAccent = nil }
                    .disabled(store.event.customAccent == nil)
            }
            logoRow
            if store.logoURL != nil { logoLabRow }
            logoExamples
        }
        .alert("That image couldn't be used", isPresented: $logoError) { Button("OK") {} }
    }

    private var logoExamples: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Logo starting points").font(.headline)
            TextField("Logo text (optional)", text: Binding(
                get: { store.event.customLogoText ?? "" },
                set: { store.event.customLogoText = $0.isEmpty ? nil : $0 }
            ))
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .accessibilityIdentifier("customLogoText")
            Text("Leave blank to use the Event name or its initials. Custom text is used for every design, including monograms. Tap a design to apply changes.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(HostLogoExample.allCases) { example in
                        let image = example.image(eventName: store.event.name, customText: store.event.customLogoText, ink: UIColor(store.event.look.ink))
                        Button {
                            if let data = image.pngData() { setLogo(from: data) }
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                Image(uiImage: image).resizable().scaledToFit()
                                    .frame(width: 200, height: 70).padding(16)
                                    .background(store.event.look.ground, in: RoundedRectangle(cornerRadius: 8))
                                Text(example.rawValue).font(.caption).foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Use \(example.rawValue) logo")
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(.vertical, 8)
    }

    /// Opens the Logo lab: how the logo reads in each place, and a version for each.
    private var logoLabRow: some View {
        NavigationLink(value: OperatorRoute.logoLab) {
            VStack(alignment: .leading, spacing: 2) {
                Label("Logo lab", systemImage: "wand.and.stars")
                Text(logoLabSubtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("logoLabLink")
    }

    private var logoLabSubtitle: String {
        let variants = store.event.logoVariants
        if variants == .original { return "See how the logo reads in each place, and pick a version for each" }
        let own = LogoPlace.allCases.filter(variants.isOverridden).count
        let base = "Default: \(LogoLabWording.name(variants.defaultTreatment))"
        return own == 0 ? base : base + ", \(own) \(own == 1 ? "place has its" : "places have their") own version"
    }

    private var logoRow: some View {
        HStack(spacing: 14) {
            Text("Logo")
            Spacer()
            if let image = store.originalLogoImage() {
                Image(uiImage: image).resizable().scaledToFit().frame(height: 52)
                    .padding(6).background(Color.black, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("logoPreview")
                Button("Remove", role: .destructive) { store.removeLogo() }
                    .accessibilityIdentifier("removeLogo")
            }
            PhotosPicker(selection: $photoItem, matching: .images) { Text(store.logoURL == nil ? "Choose from Photos" : "Replace") }
                .accessibilityIdentifier("logoFromPhotos")
            Button("From Files") { pickingFile = true }
                .accessibilityIdentifier("logoFromFiles")
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) { setLogo(from: data) } else { logoError = true }
                photoItem = nil
            }
        }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.png, .jpeg]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) { setLogo(from: data) } else { logoError = true }
        }
    }

    private func setLogo(from data: Data) {
        guard let png = HostLogoImport.pngData(from: data), (try? store.setLogo(pngData: png)) != nil else { logoError = true; return }
    }
}
