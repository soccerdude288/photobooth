import Foundation

/// What to check at the venue before guests arrive (Test Session page). Rows the app can read tick
/// themselves; the rest are ticked by hand and last until the next booth day (`VenueTicks`).
struct VenueChecklist: Equatable {
    enum Item: String, CaseIterable, Sendable {
        case mainCamera, captureCard, printer, guidedAccess, operatorPIN, testSession, remote
        case hdmiInfoOff, afPriority, paperLoaded

        /// The app can't read these, so the Operator ticks them.
        var isManual: Bool {
            switch self {
            case .hdmiInfoOff, .afPriority, .paperLoaded: return true
            default: return false
            }
        }
    }

    struct Row: Equatable, Identifiable {
        let item: Item
        let title: String
        let isReady: Bool
        /// What to do, or the reading behind the tick.
        let detail: String
        /// The page that fixes it, for a row that has one.
        var opens: OperatorSection?
        /// Counted in "n of m ready".
        var counts = true

        var id: Item { item }
    }

    struct Input {
        var health: DeviceHealth
        var printingEnabled: Bool
        var keepsOriginalShots: Bool
        var offersMessage: Bool
        var printerConfigured: Bool
        var printerProblem: String?
        var guidedAccess: Bool
        var usesDefaultPIN: Bool
        var lastTestSession: Date?
        var remotesConnected: Int
        var ticked: Set<Item>
        var now = Date()
    }

    let rows: [Row]

    var readyCount: Int { rows.filter { $0.counts && $0.isReady }.count }
    var total: Int { rows.filter(\.counts).count }

    init(_ input: Input) {
        let health = input.health
        let reasons = StatusRules.attributed(for: health, printingEnabled: input.printingEnabled,
                                             keepsOriginalShots: input.keepsOriginalShots, offersMessage: input.offersMessage)
        func problem(_ device: StatusDevice) -> String? { reasons.first { $0.device == device }?.reason.message }
        func manual(_ item: Item, _ title: String, _ detail: String) -> Row {
            Row(item: item, title: title, isReady: input.ticked.contains(item), detail: detail)
        }
        var rows: [Row] = []

        let cameraProblem = problem(.mainCamera)
        rows.append(Row(item: .mainCamera, title: "Main Camera", isReady: cameraProblem == nil && health.camera == .connected,
                        detail: cameraProblem ?? DeviceSummary.mainCamera(health), opens: .camera))
        if health.supportsCaptureCard {
            rows.append(Row(item: .captureCard, title: "Capture Card", isReady: health.captureCardConnected,
                            detail: DeviceSummary.captureCard(health), opens: .camera))
            rows.append(manual(.hdmiInfoOff, "HDMI Info Display is Off", "In the camera's HDMI Settings"))
        }
        rows.append(manual(.afPriority, "AF-S priority is Release or Balanced", "In the camera's AF menu"))
        if input.printingEnabled {
            let ready = input.printerConfigured && input.printerProblem == nil && problem(.printer) == nil
            rows.append(Row(item: .printer, title: "Printer", isReady: ready,
                            detail: !input.printerConfigured ? "No printer is set" : problem(.printer) ?? input.printerProblem
                                ?? DeviceSummary.printer(health, printing: true),
                            opens: .printer))
            rows.append(manual(.paperLoaded, "Paper and ink are loaded", "Load them, then tap Paper reloaded in Status"))
        }
        rows.append(Row(item: .operatorPIN, title: "Operator PIN", isReady: !input.usesDefaultPIN,
                        detail: input.usesDefaultPIN ? "Still 1234, which guests can guess" : "Changed from 1234", opens: .device))
        rows.append(Row(item: .guidedAccess, title: "Guided Access", isReady: input.guidedAccess,
                        detail: input.guidedAccess ? "On" : "Off. Turn it on in Settings → Accessibility → Guided Access, then triple-click the top button in the booth"))
        let tested = input.lastTestSession.map { $0 >= EventLog.startOfBoothDay(input.now) } ?? false
        rows.append(Row(item: .testSession, title: "Test Session", isReady: tested,
                        detail: tested ? "Run today for this Event" : "Not run today for this Event"))
        rows.append(Row(item: .remote, title: "Remote", isReady: input.remotesConnected > 0,
                        detail: input.remotesConnected == 0 ? "Optional: no phone is connected now"
                            : "\(input.remotesConnected) connected", opens: .remote, counts: false))
        self.rows = rows
    }
}

/// The checklist's hand ticks, kept until the next booth day.
struct VenueTicks: Equatable {
    static let key = "venueChecklistTicks"
    private static let dayKey = "day", itemsKey = "items"

    private let defaults: UserDefaults
    private(set) var items: Set<VenueChecklist.Item>

    init(defaults: UserDefaults = KioskLaunch.storage.defaults, now: Date = Date()) {
        self.defaults = defaults
        let saved = defaults.dictionary(forKey: Self.key)
        if saved?[Self.dayKey] as? Date == EventLog.startOfBoothDay(now) {
            items = Set((saved?[Self.itemsKey] as? [String] ?? []).compactMap(VenueChecklist.Item.init))
        } else {
            items = []
        }
    }

    mutating func set(_ item: VenueChecklist.Item, ticked: Bool, now: Date = Date()) {
        if ticked { items.insert(item) } else { items.remove(item) }
        defaults.set([Self.dayKey: EventLog.startOfBoothDay(now), Self.itemsKey: items.map(\.rawValue).sorted()] as [String: Any],
                     forKey: Self.key)
    }
}
