import SwiftUI

/// Operator Mode: a NavigationSplitView whose sidebar is grouped by what a change affects: Live, This
/// Event and This booth (`OperatorGroup`), under a card naming the Event (which opens Events), with
/// "Back to booth" at the bottom. Each page's screen lives in its own file; this shell only routes.
struct OperatorModeView: View {
    @Environment(KioskRouter.self) private var router
    @Environment(EventStore.self) private var store
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var lastShown = OperatorSection.status
    /// The pages pushed over the current one; choosing another page in the sidebar clears them.
    @State private var path = OperatorRoute.previewPath

    /// The section on screen. A regular-width split view always shows one, so its landing is Status;
    /// a collapsed one lands on the section list.
    private var section: OperatorSection? {
        router.operatorSection ?? (widthClass == .compact ? nil : .status)
    }

    var body: some View {
        // Read here, not only inside the bindings, so a new selection updates the split view.
        let section = section
        // A page popping in the detail clears the list's selection. A regular-width split view always
        // shows a page, so it stays on the one the pop came back to.
        let selection = Binding<OperatorSection?>(get: { section }, set: { new in
            if new != nil || widthClass == .compact { show(new) }
        })
        // Collapsed, the column follows the selection: the list until a section is chosen, and
        // the system Back button clears the selection.
        let compactColumn = Binding<NavigationSplitViewColumn>(
            get: { section == nil ? .sidebar : .detail },
            // Set on a regular width too, when a page pushed in the detail pops: not a way back to the list there.
            set: { if $0 == .sidebar, widthClass == .compact { show(nil) } }
        )
        NavigationSplitView(preferredCompactColumn: compactColumn) {
            List(selection: selection) {
                Section { eventCard.tag(OperatorSection.events) }
                ForEach(OperatorGroup.allCases) { group in
                    Section {
                        ForEach(group.sections) { section in
                            Label(section.title, systemImage: section.systemImage)
                                .accessibilityIdentifier("operatorSection.\(section.rawValue)")
                                .tag(section)
                        }
                    } header: {
                        // Tight, so the booth iPad shows every page without scrolling.
                        Text(group.title)
                            .snapSpotEyebrow(size: 11, color: SnapSpotBrand.inkSecondary)
                            .padding(.vertical, -6)
                    }
                }
            }
            .listSectionSpacing(0)
            .environment(\.defaultMinListRowHeight, 40)
            .environment(\.defaultMinListHeaderHeight, 20)
            .contentMargins(.top, 0, for: .scrollContent)
            .navigationTitle("Operator")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    SnapSpotLogo(variant: .horizontalDark, height: 26, enforcesClearSpace: false)
                }
            }
            .safeAreaInset(edge: .bottom) {
                // Collapsed with a section open, the detail toolbar has the exit instead.
                if section == nil || widthClass != .compact {
                    Button {
                        router.exitOperatorMode()
                    } label: {
                        Label("Back to booth", systemImage: "arrow.uturn.backward")
                            .font(SnapSpotBrand.bodyRelative(16, relativeTo: .headline, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .tint(SnapSpotBrand.flashCoral)
                    .foregroundStyle(SnapSpotBrand.inkOnCoral)
                    .padding(.horizontal)
                    .padding(.top, 2)
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("backToBooth")
                }
            }
        } detail: {
            // A nested page popping on compact width can clear the split selection before the split
            // view changes columns: keep the last page as the root during that change.
            NavigationStack(path: $path) {
                destination(for: section ?? lastShown).compactBackToBooth()
                    .operatorDestinations()
            }
            .onAppear { if let section { lastShown = section } }
            .onChange(of: section) { _, section in
                // Only when there's something to clear: a write during a collapsed split view's push can cancel it.
                if !path.isEmpty { path = [] }
                if let section { lastShown = section }
            }
        }
        .tint(SnapSpotBrand.flashCoral)
        .operatorIdleWarning()
        .gesture(TouchActivity { router.noteActivity() })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.OperatorMode")
    }

    /// Names the Event every "This Event" page edits; opens Events.
    private var eventCard: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(store.event.name.isEmpty ? "Untitled Event" : store.event.name)
                        .font(SnapSpotBrand.displayRelative(17, relativeTo: .headline, weight: .semibold))
                        .lineLimit(1)
                    if store.event.isProtected { Image(systemName: "lock.fill").font(.caption) }
                }
                Text("Events, export and clean-up").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down").font(.footnote.bold()).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Events. Current Event: \(store.event.name)\(store.event.isProtected ? ", protected" : "")")
        .accessibilityIdentifier("operatorSection.events")
    }

    private func show(_ section: OperatorSection?) {
        router.noteActivity()
        if section != router.operatorSection { router.operatorSection = section }
    }

    @ViewBuilder
    private func destination(for section: OperatorSection) -> some View {
        switch section {
        case .status: StatusDashboardView()
        case .gallery: GalleryView()
        case .testSession: TestSessionView()
        case .startScreen: StartScreenView()
        case .nameAndLook: NameAndLookView()
        case .layouts: LayoutsView()
        case .session: SessionSettingsView()
        case .printing: PrintingAndSavingView()
        case .camera: CameraView()
        case .printer: PrinterSettingsView()
        case .remote: RemotePageView()
        case .device: DeviceToolsView()
        case .events: EventsView()
        }
    }
}

extension View {
    /// Back to booth in the toolbar on compact width, where the sidebar's button is out of sight.
    /// For each section's root and any page pushed inside it.
    func compactBackToBooth() -> some View { modifier(CompactBackToBooth()) }
}

private struct CompactBackToBooth: ViewModifier {
    @Environment(KioskRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var widthClass

    func body(content: Content) -> some View {
        content.toolbar {
            // Pages shared with first-time setup (Printer settings) have no booth to go back to there.
            if widthClass == .compact, router.mode == .operatorMode {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Back to booth") { router.exitOperatorMode() }
                        .accessibilityIdentifier("backToBooth")
                }
                // Its own pill, not grouped with the page's actions that follow (Events' New Event…).
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
        }
    }
}
