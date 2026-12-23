import SwiftUI

/// The app in Remote role: the booth picker (paired booths, found or not on this Wi-Fi), "Pair a
/// booth", this phone's name and "Use as booth". Choosing a booth opens its link.
struct RemoteRootView: View {
    @Environment(RemoteModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var pairing = false
    @State private var confirmingBooth = false

    var body: some View {
        let showingBooth = Binding<Bool>(get: { model.link != nil }, set: { if !$0 { model.close() } })
        NavigationStack {
            List {
                if model.discovery.state == .localNetworkDenied {
                    Section {
                        Label(BoothLink.Problem.localNetworkDenied.title, systemImage: "wifi.exclamationmark")
                            .foregroundStyle(.yellow)
                    } footer: {
                        Text(BoothLink.Problem.localNetworkDenied.detail)
                    }
                }
                boothsSection
                deviceSection
                Section {
                    Button("Use as booth") { confirmingBooth = true }
                        .accessibilityIdentifier("useAsBooth")
                } footer: {
                    Text("This device becomes the photo booth again.")
                }
            }
            .accessibilityIdentifier("remoteBoothList")
            .navigationTitle("Remote")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) {
                        SnapSpotLogo(variant: .horizontalDark, height: 22, enforcesClearSpace: false)
                        Text("REMOTE")
                            .snapSpotEyebrow(size: 10, color: SnapSpotBrand.electricViolet)
                    }
                }
            }
            .navigationDestination(isPresented: showingBooth) { RemoteBoothView() }
        }
        .tint(SnapSpotBrand.flashCoral)
        .sheet(isPresented: $pairing) { PairBoothView() }
        .confirmationDialog("Use this device as the booth?", isPresented: $confirmingBooth, titleVisibility: .visible) {
            Button("Use as booth") { model.onUseAsBooth() }
                .accessibilityIdentifier("confirmUseAsBooth")
        } message: {
            Text("It opens the guest screens. Paired booths are kept for when you switch back.")
        }
        .preferredColorScheme(.dark)
        .onAppear {
            // The booth kept the screen awake; a Remote list may sleep (the dashboard keeps it awake).
            if !KioskLaunch.isHostingUnitTests { UIApplication.shared.isIdleTimerDisabled = false }
            OrientationPolicy.update(operatorMode: true)
            model.setActive(scenePhase == .active)
        }
        .onChange(of: scenePhase) { _, phase in
            model.setActive(phase == .active)
            if phase == .active { OrientationPolicy.update(operatorMode: true) }
        }
    }

    private var boothsSection: some View {
        Section {
            if model.pairings.pairings.isEmpty {
                Text("No booths yet")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("noPairedBooths")
            }
            ForEach(model.pairings.pairings) { booth in
                Button { model.open(booth.boothID) } label: {
                    let found = model.isFound(booth.boothID)
                    HStack {
                        Label(booth.name, systemImage: "camera")
                        Spacer()
                        Label(found ? "On this Wi-Fi" : "Not found", systemImage: found ? "checkmark.circle.fill" : "wifi.slash")
                            .foregroundStyle(found ? .green : .secondary)
                    }
                }
                .tint(.primary)
                .accessibilityIdentifier("pairedBooth")
                .swipeActions {
                    Button("Forget", role: .destructive) { model.forget(booth.boothID) }
                }
            }
            Button { pairing = true } label: {
                Label("Pair a booth", systemImage: "qrcode.viewfinder")
            }
            .accessibilityIdentifier("pairABooth")
        } header: {
            Text("Booths")
        } footer: {
            Text("On the booth, open Operator Mode → Remote and scan its code. Both devices must be on the booth's Wi-Fi.")
        }
    }

    private var deviceSection: some View {
        @Bindable var model = model
        return Section {
            TextField("This phone's name", text: $model.deviceName)
                .submitLabel(.done)
                .accessibilityIdentifier("remoteDeviceName")
        } header: {
            Text("This phone")
        } footer: {
            Text("What the booth calls this phone in its list of Remotes.")
        }
    }
}

/// One paired booth: its dashboard once the booth has been heard from, until then how the link is doing.
struct RemoteBoothView: View {
    @Environment(RemoteModel.self) private var model
    @State private var inspectingGallery = false
    @State private var showingGallery = false
    @State private var showingSetup = false
    @State private var showingLive = false

    var body: some View {
        if let link = model.link {
            if let snapshot = link.snapshot {
                RemoteDashboardView(snapshot: snapshot, phase: link.phase, lastMessageAt: link.lastMessageAt,
                                    perform: { await link.send($0) },
                                    thumbnail: { [source = model.gallerySource(for: link)] in
                                        await source.request(.thumbnail(id: $0))
                                    },
                                    preview: { [source = model.gallerySource(for: link)] in
                                        await source.request(.printPreview(id: $0))
                                    })
                    .toolbar {
                        if model.demoEnvironment != nil {
                            Button("Demo Gallery") { inspectingGallery = true }
                                .accessibilityIdentifier("remoteDemoGallery")
                                // What the Remote left on this phone's disk (UI tests check it's nothing).
                                .accessibilityValue("\(RemoteDownload.filesOnDisk()) downloads on this phone")
                        }
                        Button { showingLive = true } label: {
                            Label("Live", systemImage: "video")
                        }
                        .accessibilityIdentifier("remoteOpenLive")
                        Button { showingSetup = true } label: {
                            Label("Event setup", systemImage: "slider.horizontal.3")
                        }
                        .accessibilityIdentifier("remoteOpenEventSetup")
                        Button { showingGallery = true } label: {
                            Label("Gallery", systemImage: "photo.on.rectangle.angled")
                        }
                        .accessibilityIdentifier("remoteOpenGallery")
                    }
                    .navigationDestination(isPresented: $showingLive) {
                        RemoteLiveView(source: model.gallerySource(for: link), snapshot: link.snapshot,
                                       connected: link.phase == .connected)
                    }
                    .navigationDestination(isPresented: $showingSetup) {
                        RemoteEventSetupView(source: model.gallerySource(for: link),
                                             blocker: link.phase == .connected ? link.snapshot?.setupBlocker?.message
                                                 : RemoteDashboard.notConnected)
                    }
                    .navigationDestination(isPresented: $showingGallery) {
                        RemoteGalleryView(link: link, source: model.gallerySource(for: link),
                                          pageSize: KioskLaunch.remoteGalleryPageSize ?? 30,
                                          opensFirstItem: model.previewOpensViewer)
                    }
                    .onAppear {
                        if model.previewOpensLive { showingLive = true }
                        else if model.previewOpensSetup { showingSetup = true }
                        else if model.previewGallery != nil { showingGallery = true }
                    }
                    .sheet(isPresented: $inspectingGallery) {
                        if let env = model.demoEnvironment {
                            NavigationStack {
                                GalleryView()
                                    .toolbar {
                                        ToolbarItem(placement: .confirmationAction) {
                                            Button("Done") { inspectingGallery = false }
                                                .accessibilityIdentifier("closeDemoGallery")
                                        }
                                    }
                            }
                            .environment(env)
                            .environment(env.store)
                            .environment(env.router)
                        }
                    }
            } else {
                List {
                    Section {
                        LinkStatusRow(phase: link.phase)
                    } footer: {
                        if case .waiting(let problem) = link.phase { Text(problem.detail) }
                    }
                }
                .navigationTitle(link.pairing.name)
            }
        }
    }
}

private struct LinkStatusRow: View {
    let phase: BoothLink.Phase

    var body: some View {
        Group {
            switch phase {
            case .idle, .connecting:
                Label("Connecting…", systemImage: "antenna.radiowaves.left.and.right")
            case .connected:
                Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .waiting(let problem):
                Label(problem.title, systemImage: problem.isFinal ? "exclamationmark.triangle.fill" : "wifi.exclamationmark")
                    .foregroundStyle(problem.isFinal ? .red : .yellow)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("remoteLinkState")
        .accessibilityValue(Self.value(phase))
    }

    /// A stable value for UI tests.
    private static func value(_ phase: BoothLink.Phase) -> String {
        switch phase {
        case .idle: return "idle"
        case .connecting: return "connecting"
        case .connected: return "connected"
        case .waiting(let problem): return "\(problem)"
        }
    }
}
