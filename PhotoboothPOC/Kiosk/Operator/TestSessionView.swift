import SwiftUI

/// Live → Test Session: the venue checklist, then a photo Test Session and the test photos so far.
struct TestSessionView: View {
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.verticalSizeClass) private var heightClass
    @Environment(AppEnvironment.self) private var env
    @Environment(EventStore.self) private var store
    @Environment(KioskRouter.self) private var router
    @State private var ticks = VenueTicks()
    @State private var guidedAccess = UIAccessibility.isGuidedAccessEnabled

    /// One column on a phone: compact width, or a short Pro Max whose sidebar leaves a narrow detail.
    private var stacked: Bool { widthClass == .compact || heightClass == .compact }

    private var recentTests: [Composite] {
        _ = store.contentRevision
        // A Protected Event's Test Sessions show only once unlocked at the iPad, never by a Remote's unlock.
        guard !store.event.isProtected || store.isUnlockedAtBooth else { return [] }
        return store.composites(includingTests: true).filter(\.isTest).reversed()
    }

    private var checklist: VenueChecklist {
        VenueChecklist(.init(
            health: env.deviceHealth, printingEnabled: store.event.printingEnabled,
            keepsOriginalShots: store.event.keepOriginals, offersMessage: store.event.sessionKinds.offers(.guestbook),
            printerConfigured: env.printer.isConfigured, printerProblem: (env.printer as? BoothPrinter).flatMap { $0.backend == .ipp ? $0.ipp.printProblem : nil },
            guidedAccess: guidedAccess, usesDefaultPIN: store.operatorPIN == EventStore.defaultPIN,
            lastTestSession: store.lastTestSession, remotesConnected: env.remoteServer.connected.count, ticked: ticks.items))
    }

    var body: some View {
        ScrollView {
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 20)) : AnyLayout(HStackLayout(alignment: .top, spacing: 24))
            VStack(alignment: .leading, spacing: 24) {
                layout {
                    checklistCard
                    runCard.frame(width: stacked ? nil : 260, alignment: .leading)
                }
                Text("Recent test photos")
                    .font(.title2.bold())
                SavedCompositeGrid(composites: recentTests,
                                   emptyMessage: "No test photos yet. Run a Photo Test to see its finished print here.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(stacked ? 12 : 24)
        }
        .navigationTitle("Test Session")
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.guidedAccessStatusDidChangeNotification)) { _ in
            guidedAccess = UIAccessibility.isGuidedAccessEnabled
        }
    }

    private var checklistCard: some View {
        let checklist = checklist
        return VStack(alignment: .leading, spacing: 0) {
            Text("\(checklist.readyCount) of \(checklist.total) ready")
                .font(.headline)
                .foregroundStyle(checklist.readyCount == checklist.total ? Color.green : .primary)
                .padding(16)
                .accessibilityIdentifier("venueReadyCount")
            ForEach(checklist.rows) { row in
                Divider().padding(.leading, 56)
                checklistRow(row)
            }
        }
        .background(RoundedRectangle(cornerRadius: 20).fill(Color(.secondarySystemGroupedBackground)))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func checklistRow(_ row: VenueChecklist.Row) -> some View {
        if row.item.isManual {
            Button {
                router.noteActivity()
                ticks.set(row.item, ticked: !row.isReady)
            } label: { rowLabel(row, symbol: row.isReady ? "checkmark.square.fill" : "square", trailing: nil) }
                .buttonStyle(.plain)
                .accessibilityAddTraits(row.isReady ? .isSelected : [])
                .accessibilityIdentifier("venue.\(row.item.rawValue)")
        } else if let section = row.opens {
            Button {
                router.noteActivity()
                router.operatorSection = section
            } label: { rowLabel(row, symbol: symbol(row), trailing: "chevron.right") }
                .buttonStyle(.plain)
                .accessibilityValue(row.isReady ? "Ready" : "Not ready")
                .accessibilityIdentifier("venue.\(row.item.rawValue)")
        } else {
            rowLabel(row, symbol: symbol(row), trailing: nil)
                .accessibilityElement(children: .combine)
                .accessibilityValue(row.isReady ? "Ready" : "Not ready")
                .accessibilityIdentifier("venue.\(row.item.rawValue)")
        }
    }

    private func symbol(_ row: VenueChecklist.Row) -> String {
        row.isReady ? "checkmark.circle.fill" : row.counts ? "exclamationmark.circle" : "circle.dashed"
    }

    private func rowLabel(_ row: VenueChecklist.Row, symbol: String, trailing: String?) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(row.isReady ? Color.green : row.counts && !row.item.isManual ? .yellow : .secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                Text(row.detail).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let trailing { Image(systemName: trailing).font(.footnote.bold()).foregroundStyle(.tertiary) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    private var runCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Button {
                router.startTestSession(.photo)
            } label: {
                Label("Run Photo Test", systemImage: "camera.fill")
            }
            .buttonStyle(.glassProminent)
            .tint(SnapSpotBrand.flashCoral)
            .foregroundStyle(.black)
            .controlSize(.large)
            .accessibilityIdentifier("runPhotoTest")

            Text("The finished photo appears on Review. Return here to inspect earlier test prints.")
                .foregroundStyle(.secondary)
        }
    }
}
