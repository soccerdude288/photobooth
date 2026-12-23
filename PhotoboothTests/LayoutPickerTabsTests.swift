import Foundation
import Testing
@testable import PhotoboothPOC

@Suite("Layout picker tabs")
struct LayoutPickerTabsTests {
    private var plain: [Layout] { BuiltInLayouts.all.filter { $0.design == nil } }

    private func mine(_ id: String, from base: Layout = BuiltInLayouts.heroAndTwo) -> Layout {
        var layout = base.copy(named: id)
        layout.id = id
        return layout
    }

    @Test func everyLayoutLandsInExactlyOneTab() {
        let layouts = BuiltInLayouts.all + [mine("a"), mine("b", from: PrintTemplates.all[0])]
        let tabs = LayoutPickerTabs.tabs(for: layouts)
        let placed = tabs.flatMap(\.layouts).map(\.id)
        #expect(placed.count == layouts.count)
        #expect(Set(placed) == Set(layouts.map(\.id)))
    }

    @Test func designedTemplatesGroupByLookAndAreNamedByIt() {
        let tabs = LayoutPickerTabs.tabs(for: PrintTemplates.all)
        #expect(tabs.map(\.id) == BoothLookID.allCases.map { "look.\($0.rawValue)" })
        for tab in tabs {
            #expect(!tab.layouts.isEmpty)
            #expect(tab.layouts.allSatisfy { "look.\($0.design?.lookID ?? "")" == tab.id })
        }
        #expect(tabs.first { $0.id == "look.neonParty" }?.title == "Neon Party")
    }

    @Test func plainBuiltInsGoToClassic() {
        let tabs = LayoutPickerTabs.tabs(for: BuiltInLayouts.all)
        let classic = tabs.first { $0.id == LayoutPickerTabs.classicID }
        #expect(classic?.title == "Classic")
        #expect(Set(classic?.layouts.map(\.id) ?? []) == Set(plain.map(\.id)))
    }

    @Test func savedAndDuplicatedLayoutsGoToMineEvenWhenCopiedFromADesign() {
        let own = mine("plain")
        let fromDesign = mine("fromDesign", from: PrintTemplates.all[0])
        #expect(fromDesign.design != nil)
        let tabs = LayoutPickerTabs.tabs(for: BuiltInLayouts.all + [own, fromDesign])
        let mineTab = tabs.first { $0.id == LayoutPickerTabs.mineID }
        #expect(mineTab?.title == "Mine")
        #expect(mineTab?.layouts.map(\.id) == ["plain", "fromDesign"])
        #expect(tabs.last?.id == LayoutPickerTabs.mineID)
    }

    @Test func emptyTabsAreHidden() {
        let tabs = LayoutPickerTabs.tabs(for: plain)
        #expect(tabs.map(\.id) == [LayoutPickerTabs.classicID])
        #expect(LayoutPickerTabs.tabs(for: []).isEmpty)
    }

    @Test func opensOnTheTabHoldingTheSelectionElseTheEventsLook() {
        let layouts = BuiltInLayouts.all + [mine("a")]
        let tabs = LayoutPickerTabs.tabs(for: layouts)
        // The selected Layout is in another tab than the Look's: the selection wins.
        #expect(LayoutPickerTabs.initialTabID(in: tabs, selectedLayoutID: "a", lookID: "neonParty") == LayoutPickerTabs.mineID)
        let neonCollage = PrintTemplates.defaultCollageID(forLook: "neonParty")
        #expect(LayoutPickerTabs.initialTabID(in: tabs, selectedLayoutID: neonCollage, lookID: "neonParty") == "look.neonParty")
        // A selection that isn't listed falls back to the Event's Look, then the first tab.
        #expect(LayoutPickerTabs.initialTabID(in: tabs, selectedLayoutID: "gone", lookID: "blackTie") == "look.blackTie")
        #expect(LayoutPickerTabs.initialTabID(in: tabs, selectedLayoutID: "gone", lookID: "nope") == tabs.first?.id)
        #expect(LayoutPickerTabs.initialTabID(in: [], selectedLayoutID: "gone", lookID: "nope") == nil)
    }
}
