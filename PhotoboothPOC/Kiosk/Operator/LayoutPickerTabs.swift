import Foundation

/// One tab of an Event setup Layout picker.
struct LayoutPickerTab: Identifiable, Hashable {
    let id: String
    let title: String
    let layouts: [Layout]
}

/// Groups the Layouts a picker lists into tabs: one per Look with designed print templates, Classic
/// for the plain built-ins, and Mine for the Operator's own saved Layouts (a copy of a designed
/// template included). Every Layout lands in exactly one tab, and empty tabs are left out.
enum LayoutPickerTabs {
    static let classicID = "classic"
    static let mineID = "mine"

    static func lookTabID(_ lookID: String) -> String { "look.\(lookID)" }

    static func tabs(for layouts: [Layout]) -> [LayoutPickerTab] {
        let own = layouts.filter { !$0.isBuiltIn }
        let builtIn = layouts.filter(\.isBuiltIn)
        var designed = Dictionary(grouping: builtIn.filter { $0.design != nil }) { $0.design?.lookID ?? "" }

        // The Looks in the order they're offered, then any Look id the app doesn't know, by id.
        let knownLooks = BoothLookID.allCases.map(\.rawValue)
        let lookIDs = knownLooks + designed.keys.filter { !knownLooks.contains($0) }.sorted()
        var tabs: [LayoutPickerTab] = lookIDs.compactMap { lookID in
            guard let group = designed.removeValue(forKey: lookID), !group.isEmpty else { return nil }
            let title = BoothLookID(rawValue: lookID)?.name ?? lookID
            return LayoutPickerTab(id: lookTabID(lookID), title: title, layouts: group)
        }
        let classic = builtIn.filter { $0.design == nil }
        if !classic.isEmpty { tabs.append(LayoutPickerTab(id: classicID, title: "Classic", layouts: classic)) }
        if !own.isEmpty { tabs.append(LayoutPickerTab(id: mineID, title: "Mine", layouts: own)) }
        return tabs
    }

    /// The tab a picker opens on: the one holding the selected Layout, else the Event's Look, else the first.
    static func initialTabID(in tabs: [LayoutPickerTab], selectedLayoutID: String, lookID: String) -> String? {
        if let held = tabs.first(where: { $0.layouts.contains { $0.id == selectedLayoutID } }) { return held.id }
        if let look = tabs.first(where: { $0.id == lookTabID(lookID) }) { return look.id }
        return tabs.first?.id
    }
}
