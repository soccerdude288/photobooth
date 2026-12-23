import Foundation

/// Which Layouts a guest may switch to on Review when the Event turns `guestLayoutSwitch` on.
///
/// A Layout qualifies when it takes the same Shots in the same canvas orientation as the Layout the
/// Session uses: same Shot count so no Shots are taken or lost, same orientation so the Event's
/// Overlay (sized to the Layout's canvas) still fits. A photo strip switches only to another photo strip,
/// and anything else never to one, so the print is still what the guest chose on the Attract Screen.
enum GuestLayoutChoices {
    /// The most thumbnails Review shows, counting the Session's own Layout.
    static let maxOptions = 3

    /// Every Layout in `all` a guest could switch to from `current`, in library order, without
    /// `current` itself or repeated ids. Event setup lists these as its checklist.
    static func qualifying(current: Layout, all: [Layout]) -> [Layout] {
        var seen: Set<String> = [current.id]
        return all.filter { layout in
            guard layout.shotCount == current.shotCount, layout.isPortrait == current.isPortrait,
                  layout.printsAsStrips == current.printsAsStrips else { return false }
            return seen.insert(layout.id).inserted
        }
    }

    /// The row Review shows: `current` first, then the first qualifying Layouts not in `excluded`,
    /// up to `maxOptions` in total. Just `[current]` means Review shows no row.
    static func options(current: Layout, all: [Layout], excluded: Set<String>) -> [Layout] {
        let others = qualifying(current: current, all: all).filter { !excluded.contains($0.id) }
        return [current] + others.prefix(maxOptions - 1)
    }
}
