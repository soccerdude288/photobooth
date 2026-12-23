import SwiftUI

// What the five "This Event" pages of Operator Mode share. Each is a `Form` editing `store.event`;
// assigning it saves it.

/// Which settings show for the Presets an Event offers, on the booth and on the Remote. Hiding never
/// clears them. The Collage Layout has no rule: the Overlay is sized to it, so it always shows.
struct EventSettingsVisibility: Equatable {
    let offered: [SessionPreset]

    var stripLayout: Bool { offered.contains(.strip) }
    /// Nonstop takes back-to-back Singles.
    var singleLayout: Bool { offered.contains(.single) || offered.contains(.nonstop) }
    /// Only Collage Sessions cycle.
    var layoutCycle: Bool { offered.contains(.collage) }
    var nonstop: Bool { offered.contains(.nonstop) }
    var message: Bool { offered.contains(.message) }
}

extension Event {
    /// Every Preset on the start screen, the Start button's first.
    var offeredPresets: [SessionPreset] { [primarySession] + extraSessions }
    var settingsVisibility: EventSettingsVisibility { EventSettingsVisibility(offered: offeredPresets) }
}

/// Says why a group of settings isn't on the page.
struct HiddenSettingsNote: View {
    let text: String

    var body: some View {
        Section {} footer: { Text(text) }
    }
}

/// The store's last save error, at the end of every Event page.
struct EventSaveErrorSection: View {
    @Environment(EventStore.self) private var store

    var body: some View {
        if let error = store.lastError {
            Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
        }
    }
}

// MARK: - Presets that need a word

extension SessionPreset {
    /// A line under the Preset in Event setup, for one that behaves unlike its name suggests.
    var setupNote: String? {
        switch self {
        case .nonstop: return "Back-to-back single photos. Never printed."
        default: return nil
        }
    }
}
