import Foundation
import Testing
@testable import PhotoboothPOC

/// A Layout with one slot per entry of `shots` (the Shot each slot shows).
private func layout(_ id: String, shots: [Int], portrait: Bool = false) -> Layout {
    let rect = LayoutRect(x: 0, y: 0, width: 0.5, height: 0.5)
    return Layout(id: id, name: id, isPortrait: portrait, slots: shots.map { LayoutSlot(rect: rect, shot: $0) })
}

private func ids(_ layouts: [Layout]) -> [String] { layouts.map(\.id) }

struct GuestLayoutChoicesTests {
    private let current = layout("current", shots: [0, 1, 2])

    @Test func currentComesFirst() {
        let all = [layout("a", shots: [0, 1, 2]), current, layout("b", shots: [0, 1, 2])]
        #expect(ids(GuestLayoutChoices.options(current: current, all: all, excluded: [])) == ["current", "a", "b"])
    }

    @Test func filtersByShotCountAndOrientation() {
        let all = [
            current,
            layout("twoShots", shots: [0, 1]),
            layout("fourShots", shots: [0, 1, 2, 3]),
            layout("portrait", shots: [0, 1, 2], portrait: true),
            layout("same", shots: [2, 1, 0]),
        ]
        #expect(ids(GuestLayoutChoices.options(current: current, all: all, excluded: [])) == ["current", "same"])
    }

    @Test func countsShotsNotSlots() {
        // A Layout may repeat each Shot, so six slots still take three Shots.
        let all = [current, layout("sixSlots", shots: [0, 1, 2, 0, 1, 2]), layout("threeSlotsTwoShots", shots: [0, 1, 1])]
        #expect(ids(GuestLayoutChoices.options(current: current, all: all, excluded: [])) == ["current", "sixSlots"])
    }

    @Test func aStripSwitchesOnlyToAnotherStrip() {
        // stripPair and wideBorderStrips are the Layouts the printer cuts (`PrintSheetKind`).
        let strip = layout("stripPair", shots: [0, 1, 2, 0, 1, 2], portrait: true)
        let all = [strip, layout("portrait", shots: [0, 1, 2], portrait: true), layout("wideBorderStrips", shots: [0, 1, 2, 0, 1, 2], portrait: true)]
        #expect(ids(GuestLayoutChoices.options(current: strip, all: all, excluded: [])) == ["stripPair", "wideBorderStrips"])
        #expect(ids(GuestLayoutChoices.options(current: all[1], all: all, excluded: [])) == ["portrait"])
    }

    @Test func skipsExcludedAndDuplicateIDs() {
        let all = [current, layout("a", shots: [0, 1, 2]), layout("a", shots: [0, 1, 2]), current,
                   layout("b", shots: [0, 1, 2]), layout("c", shots: [0, 1, 2])]
        #expect(ids(GuestLayoutChoices.options(current: current, all: all, excluded: ["b"])) == ["current", "a", "c"])
        #expect(ids(GuestLayoutChoices.qualifying(current: current, all: all)) == ["a", "b", "c"])
    }

    @Test func excludingCurrentStillShowsItFirst() {
        let all = [current, layout("a", shots: [0, 1, 2])]
        #expect(ids(GuestLayoutChoices.options(current: current, all: all, excluded: ["current"])) == ["current", "a"])
    }

    @Test func capsAtThree() {
        let all = [current] + (1...5).map { layout("l\($0)", shots: [0, 1, 2]) }
        let options = GuestLayoutChoices.options(current: current, all: all, excluded: [])
        #expect(ids(options) == ["current", "l1", "l2"])
        #expect(options.count == GuestLayoutChoices.maxOptions)
    }

    @Test func returnsJustCurrentWhenNothingQualifies() {
        let all = [current, layout("two", shots: [0, 1]), layout("portrait", shots: [0, 1, 2], portrait: true)]
        #expect(ids(GuestLayoutChoices.options(current: current, all: all, excluded: [])) == ["current"])
        #expect(GuestLayoutChoices.qualifying(current: current, all: all).isEmpty)
        let excludedAll = [current, layout("a", shots: [0, 1, 2])]
        #expect(ids(GuestLayoutChoices.options(current: current, all: excludedAll, excluded: ["a"])) == ["current"])
    }

    @Test func currentMissingFromLibraryStillComesFirst() {
        // A deleted Layout resolves to a fallback the library may not list under that id.
        let all = [layout("a", shots: [0, 1, 2])]
        #expect(ids(GuestLayoutChoices.options(current: current, all: all, excluded: [])) == ["current", "a"])
    }

    @Test func keepsLibraryOrder() {
        let all = [layout("z", shots: [0, 1, 2]), layout("m", shots: [0, 1, 2]), current, layout("a", shots: [0, 1, 2])]
        #expect(ids(GuestLayoutChoices.options(current: current, all: all, excluded: ["z"])) == ["current", "m", "a"])
    }

    @Test func singleLayoutsChooseAmongOneShotLayouts() {
        let single = layout("single", shots: [0])
        let all = [current, single, layout("polaroid", shots: [0]), layout("portraitSingle", shots: [0], portrait: true)]
        #expect(ids(GuestLayoutChoices.options(current: single, all: all, excluded: [])) == ["single", "polaroid"])
    }
}

struct EventGuestLayoutSwitchTests {
    @Test func oldEventsDecodeWithTheSwitchOffAndNothingExcluded() throws {
        let json = #"{"name": "Old event", "layoutID": "heroAndTwo", "allowRetake": true}"#
        let event = try JSONDecoder().decode(Event.self, from: Data(json.utf8))
        #expect(event.guestLayoutSwitch == false)
        #expect(event.guestLayoutExcludedIDs.isEmpty)
        #expect(Event(name: "New").guestLayoutSwitch == false)
        #expect(Event(name: "New").guestLayoutExcludedIDs.isEmpty)
    }

    @Test func newFieldsRoundTrip() throws {
        var event = Event(name: "Jess")
        event.guestLayoutSwitch = true
        event.guestLayoutExcludedIDs = ["twoUp", "mine-123"]
        let decoded = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(decoded.guestLayoutSwitch == true)
        #expect(decoded.guestLayoutExcludedIDs == ["twoUp", "mine-123"])
        #expect(decoded == event)
    }
}
