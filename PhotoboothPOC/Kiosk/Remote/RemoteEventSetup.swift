import Foundation

// Event setup from the Remote: the party knobs of Event setup, read with
// `RemoteMediaQuery.eventSetup` and saved with `RemoteCommand.updateEventSetup`. Overlay import, the
// Layout builder, print-template offers, the accent and logo, Original Shots and the camera profile
// stay at the iPad.

/// The settings a Remote may change, as the booth has them.
struct RemoteEventSetup: Codable, Hashable, Sendable {
    var name: String
    var primarySession: SessionPreset
    var extraSessions: [SessionPreset]
    /// The Layout Collage Sessions use, resolved (a deleted Layout reads as the built-in fallback).
    var collageLayoutID: String
    var singleLayoutID: String
    /// The Layout Photo strip Sessions use, resolved like the others.
    var stripLayoutID: String
    /// Empty: cycling is off.
    var layoutCycleIDs: [String]
    var smartCrop: Bool
    /// A Photo strip's right-hand strip prints in black and white (`Event.oneStripBlackAndWhite`).
    var oneStripBlackAndWhite: Bool
    var guestLayoutSwitch: Bool
    var lookID: BoothLookID
    var printingEnabled: Bool
    /// Print only when a guest taps Print on Review.
    var printsOnRequest: Bool
    var allowRetake: Bool
    var reviewSeconds: Int
    var copiesPerSession: Int
    var saveToPhotos: Bool
    /// Review shows a QR code for the Composite once it is uploaded (`Event.qrCodeOnReview`).
    var qrCodeOnReview: Bool
    var firstShotCountdown: Int
    var betweenShotsCountdown: Int
    var countdownSounds: Bool
    var poseHints: Bool
    var nonstopReviewSeconds: Int
    var nonstopCheckInEvery: Int
    var jumpScare: JumpScare
    /// Nil follows the Event's name ("Leave a message for …").
    var customGuestbookPrompt: String?
    var playbackSound: Bool
    var showRecentOnStart: Bool
    var showcaseWhenIdle: Bool

    /// What Event setup's steppers and pickers allow; the booth refuses anything else.
    static let copiesRange = 1...4
    static let countdownRange = 1...10
    static let reviewSecondsChoices = Event.reviewSecondsChoices
    static let nonstopReviewChoices = [0, 1, 3, 5, 10]
    static let nonstopCheckInChoices = [0, 5, 10, 20, 50]
    static let maxNameLength = 80
    static let maxPromptLength = 200

    /// Every Preset the Attract Screen would offer, primary first.
    var offered: [SessionPreset] { [primarySession] + extraSessions }
}

/// One Layout a Remote can pick, without its drawing.
struct RemoteLayoutChoice: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var shotCount: Int
    var slotCount: Int
    var isPortrait: Bool
    /// The Layout picker's tab ("Classic", a Look's name, "My Layouts").
    var group: String
    /// The Event's Overlay fits this Layout's canvas, so choosing it as the Collage Layout keeps the
    /// Overlay. False for every Layout when the Event has no Overlay.
    var keepsOverlay: Bool

    var detail: String {
        "\(shotCount) \(shotCount == 1 ? "Shot" : "Shots"), \(isPortrait ? "portrait" : "landscape")"
    }
}

/// What the Remote's Event setup screen opens with.
struct RemoteEventSetupForm: Codable, Hashable, Sendable {
    var eventID: UUID
    var setup: RemoteEventSetup
    /// A Protected Event never saves to Photos, shows recent photos or uploads for a QR code (`Event.enforceProtection`).
    var isProtected: Bool
    var hasOverlay: Bool
    /// Every Layout in the library, in picker order.
    var layouts: [RemoteLayoutChoice]

    var collageLayouts: [RemoteLayoutChoice] { layouts.filter { $0.slotCount > 1 && !Layout.printsAsStrips(id: $0.id) } }
    var singleLayouts: [RemoteLayoutChoice] { layouts.filter { $0.slotCount == 1 } }
    var stripLayouts: [RemoteLayoutChoice] { layouts.filter { Layout.printsAsStrips(id: $0.id) } }
}

/// A Save from the Remote: the setup it started from and the one it wants. The booth applies only
/// the settings that differ, so a change made elsewhere since (another Remote) to a setting this
/// Remote left alone survives.
struct RemoteEventSetupChange: Codable, Hashable, Sendable {
    var eventID: UUID
    var base: RemoteEventSetup
    var edited: RemoteEventSetup

    /// Names of the settings that differ, for the booth's log.
    var changedSettings: [String] {
        let pairs: [(String, Bool)] = [
            ("name", base.name != edited.name),
            ("startButton", base.primarySession != edited.primarySession),
            ("alsoOffer", base.extraSessions != edited.extraSessions),
            ("collageLayout", base.collageLayoutID != edited.collageLayoutID),
            ("singleLayout", base.singleLayoutID != edited.singleLayoutID),
            ("stripLayout", base.stripLayoutID != edited.stripLayoutID),
            ("layoutCycle", base.layoutCycleIDs != edited.layoutCycleIDs),
            ("smartCrop", base.smartCrop != edited.smartCrop),
            ("oneStripBlackAndWhite", base.oneStripBlackAndWhite != edited.oneStripBlackAndWhite),
            ("guestLayoutSwitch", base.guestLayoutSwitch != edited.guestLayoutSwitch),
            ("look", base.lookID != edited.lookID),
            ("printing", base.printingEnabled != edited.printingEnabled),
            ("printsOnRequest", base.printsOnRequest != edited.printsOnRequest),
            ("retake", base.allowRetake != edited.allowRetake),
            ("reviewSeconds", base.reviewSeconds != edited.reviewSeconds),
            ("copies", base.copiesPerSession != edited.copiesPerSession),
            ("saveToPhotos", base.saveToPhotos != edited.saveToPhotos),
            ("qrCodeOnReview", base.qrCodeOnReview != edited.qrCodeOnReview),
            ("firstShot", base.firstShotCountdown != edited.firstShotCountdown),
            ("betweenShots", base.betweenShotsCountdown != edited.betweenShotsCountdown),
            ("countdownSounds", base.countdownSounds != edited.countdownSounds),
            ("poseHints", base.poseHints != edited.poseHints),
            ("nonstopPreview", base.nonstopReviewSeconds != edited.nonstopReviewSeconds),
            ("nonstopCheckIn", base.nonstopCheckInEvery != edited.nonstopCheckInEvery),
            ("jumpScare", base.jumpScare != edited.jumpScare),
            ("guestbookPrompt", base.customGuestbookPrompt != edited.customGuestbookPrompt),
            ("playbackSound", base.playbackSound != edited.playbackSound),
            ("showRecent", base.showRecentOnStart != edited.showRecentOnStart),
            ("showcase", base.showcaseWhenIdle != edited.showcaseWhenIdle),
        ]
        return pairs.filter(\.1).map(\.0)
    }
}

// MARK: - The booth's side

extension EventStore {
    /// The current Event's Remote-editable settings.
    var remoteEventSetup: RemoteEventSetup {
        let event = event
        return RemoteEventSetup(
            name: event.name, primarySession: event.primarySession, extraSessions: event.extraSessions,
            collageLayoutID: collageLayout.id, singleLayoutID: singleLayout.id, stripLayoutID: stripLayout.id, layoutCycleIDs: event.layoutCycleIDs,
            smartCrop: event.smartCrop, oneStripBlackAndWhite: event.oneStripBlackAndWhite,
            guestLayoutSwitch: event.guestLayoutSwitch, lookID: event.themeID,
            printingEnabled: event.printingEnabled, printsOnRequest: event.printsOnRequest, allowRetake: event.allowRetake, reviewSeconds: event.reviewSeconds, copiesPerSession: event.copiesPerSession,
            saveToPhotos: event.saveToPhotos, qrCodeOnReview: event.qrCodeOnReview, firstShotCountdown: event.firstShotCountdown,
            betweenShotsCountdown: event.betweenShotsCountdown, countdownSounds: event.countdownSounds,
            poseHints: event.poseHints, nonstopReviewSeconds: event.nonstopReviewSeconds,
            nonstopCheckInEvery: event.nonstopCheckInEvery, jumpScare: event.jumpScare,
            customGuestbookPrompt: event.customGuestbookPrompt, playbackSound: event.playbackSound,
            showRecentOnStart: event.showRecentOnStart, showcaseWhenIdle: event.showcaseWhenIdle)
    }

    /// The Remote's Event setup screen: the settings and the Layouts to pick from.
    var remoteEventSetupForm: RemoteEventSetupForm {
        let overlaySize = event.overlayFileName == nil ? nil : overlayPixelSize
        let all = layouts.all
        var groups: [String: String] = [:]
        for tab in LayoutPickerTabs.tabs(for: all) {
            for layout in tab.layouts where groups[layout.id] == nil { groups[layout.id] = tab.title }
        }
        let choices = all.map { layout in
            RemoteLayoutChoice(id: layout.id, name: layout.name, shotCount: layout.shotCount, slotCount: layout.slotCount,
                               isPortrait: layout.isPortrait, group: groups[layout.id] ?? "Layouts",
                               keepsOverlay: overlaySize == layout.canvasSize)
        }
        return RemoteEventSetupForm(eventID: event.id, setup: remoteEventSetup, isProtected: event.isProtected,
                                    hasOverlay: event.overlayFileName != nil, layouts: choices)
    }

    /// Why `change` can't be saved; nil when it can. Checks every changed setting before any is saved.
    func refusal(for change: RemoteEventSetupChange) -> RemoteRefusal? {
        guard change.eventID == event.id else { return .eventChanged }
        let base = change.base, edited = change.edited
        if edited.name != base.name {
            let name = edited.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { return .badSetting("Give the Event a name") }
            if name.count > RemoteEventSetup.maxNameLength { return .badSetting("That name is too long") }
        }
        if edited.customGuestbookPrompt != base.customGuestbookPrompt,
           (edited.customGuestbookPrompt?.count ?? 0) > RemoteEventSetup.maxPromptLength {
            return .badSetting("That Guestbook prompt is too long")
        }
        if edited.collageLayoutID != base.collageLayoutID {
            guard let layout = layouts.layout(id: edited.collageLayoutID), layout.slotCount > 1 else { return .layoutMissing }
        }
        if edited.singleLayoutID != base.singleLayoutID {
            guard let layout = layouts.layout(id: edited.singleLayoutID), layout.slotCount == 1 else { return .layoutMissing }
        }
        if edited.stripLayoutID != base.stripLayoutID {
            guard let layout = layouts.layout(id: edited.stripLayoutID), layout.printsAsStrips else { return .layoutMissing }
        }
        if edited.layoutCycleIDs != base.layoutCycleIDs, edited.layoutCycleIDs.contains(where: { layouts.layout(id: $0) == nil }) {
            return .layoutMissing
        }
        if edited.copiesPerSession != base.copiesPerSession, !RemoteEventSetup.copiesRange.contains(edited.copiesPerSession) {
            return .badCopies
        }
        if edited.firstShotCountdown != base.firstShotCountdown || edited.betweenShotsCountdown != base.betweenShotsCountdown,
           !RemoteEventSetup.countdownRange.contains(edited.firstShotCountdown)
            || !RemoteEventSetup.countdownRange.contains(edited.betweenShotsCountdown) {
            return .badSetting("Countdowns are 1 to 10 seconds")
        }
        if edited.reviewSeconds != base.reviewSeconds,
           !RemoteEventSetup.reviewSecondsChoices.contains(edited.reviewSeconds) {
            return .badSetting("Pick one of the Review times")
        }
        if edited.nonstopReviewSeconds != base.nonstopReviewSeconds,
           !RemoteEventSetup.nonstopReviewChoices.contains(edited.nonstopReviewSeconds) {
            return .badSetting("Pick one of the Nonstop preview times")
        }
        if edited.nonstopCheckInEvery != base.nonstopCheckInEvery,
           !RemoteEventSetup.nonstopCheckInChoices.contains(edited.nonstopCheckInEvery) {
            return .badSetting("Pick one of the \"Still going?\" choices")
        }
        return nil
    }

    /// Saves the settings `change` changed, as Event setup at the iPad would, in one write.
    /// Returns true when a new Collage Layout removed an Overlay that no longer fits.
    /// The caller checks `refusal(for:)` first.
    @discardableResult
    func apply(_ change: RemoteEventSetupChange) -> Bool {
        let base = change.base, edited = change.edited
        var removedOverlay = false
        // First, as at the iPad: it may remove the Overlay, which writes the Event.
        if edited.collageLayoutID != base.collageLayoutID, let layout = layouts.layout(id: edited.collageLayoutID) {
            removedOverlay = changeLayout(to: layout)
        }
        var event = event
        if edited.name != base.name { event.name = edited.name.trimmingCharacters(in: .whitespacesAndNewlines) }
        if edited.primarySession != base.primarySession {
            event.primarySession = edited.primarySession
            event.extraSessions.removeAll { $0 == edited.primarySession }
        }
        if edited.extraSessions != base.extraSessions {
            let chosen = Set(edited.extraSessions)
            event.extraSessions = SessionPreset.allCases.filter { chosen.contains($0) && $0 != event.primarySession }
        }
        if edited.singleLayoutID != base.singleLayoutID { event.singleLayoutID = edited.singleLayoutID }
        if edited.stripLayoutID != base.stripLayoutID { event.stripLayoutID = edited.stripLayoutID }
        if edited.layoutCycleIDs != base.layoutCycleIDs { event.layoutCycleIDs = edited.layoutCycleIDs }
        if edited.smartCrop != base.smartCrop { event.smartCrop = edited.smartCrop }
        if edited.oneStripBlackAndWhite != base.oneStripBlackAndWhite { event.oneStripBlackAndWhite = edited.oneStripBlackAndWhite }
        if edited.guestLayoutSwitch != base.guestLayoutSwitch { event.guestLayoutSwitch = edited.guestLayoutSwitch }
        if edited.lookID != base.lookID { event.themeID = edited.lookID }
        if edited.printingEnabled != base.printingEnabled { event.printingEnabled = edited.printingEnabled }
        if edited.printsOnRequest != base.printsOnRequest { event.printsOnRequest = edited.printsOnRequest }
        if edited.allowRetake != base.allowRetake { event.allowRetake = edited.allowRetake }
        if edited.reviewSeconds != base.reviewSeconds { event.reviewSeconds = edited.reviewSeconds }
        if edited.copiesPerSession != base.copiesPerSession { event.copiesPerSession = edited.copiesPerSession }
        if edited.saveToPhotos != base.saveToPhotos { event.saveToPhotos = edited.saveToPhotos }
        if edited.qrCodeOnReview != base.qrCodeOnReview { event.qrCodeOnReview = edited.qrCodeOnReview }
        if edited.firstShotCountdown != base.firstShotCountdown { event.firstShotCountdown = edited.firstShotCountdown }
        if edited.betweenShotsCountdown != base.betweenShotsCountdown { event.betweenShotsCountdown = edited.betweenShotsCountdown }
        if edited.countdownSounds != base.countdownSounds { event.countdownSounds = edited.countdownSounds }
        if edited.poseHints != base.poseHints { event.poseHints = edited.poseHints }
        if edited.nonstopReviewSeconds != base.nonstopReviewSeconds { event.nonstopReviewSeconds = edited.nonstopReviewSeconds }
        if edited.nonstopCheckInEvery != base.nonstopCheckInEvery { event.nonstopCheckInEvery = edited.nonstopCheckInEvery }
        if edited.jumpScare != base.jumpScare { event.jumpScare = edited.jumpScare }
        if edited.customGuestbookPrompt != base.customGuestbookPrompt {
            // As at the iPad: blank follows the Event's name again.
            let prompt = edited.customGuestbookPrompt ?? ""
            event.customGuestbookPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : prompt
        }
        if edited.playbackSound != base.playbackSound { event.playbackSound = edited.playbackSound }
        if edited.showRecentOnStart != base.showRecentOnStart { event.showRecentOnStart = edited.showRecentOnStart }
        if edited.showcaseWhenIdle != base.showcaseWhenIdle { event.showcaseWhenIdle = edited.showcaseWhenIdle }
        // Assigning saves it; a Protected Event's settings stay within its rules.
        self.event = event
        return removedOverlay
    }
}

// MARK: - The Remote's side

extension RemoteEventSetup {
    /// Makes `preset` the start button, dropping it from the extras (`EventStore.setPrimarySession`).
    mutating func setPrimary(_ preset: SessionPreset) {
        primarySession = preset
        extraSessions.removeAll { $0 == preset }
    }

    /// Adds or removes an extra Preset in `SessionPreset.allCases` order (`EventStore.setExtraSession`).
    mutating func setExtra(_ preset: SessionPreset, offered: Bool) {
        var chosen = Set(extraSessions)
        if offered { chosen.insert(preset) } else { chosen.remove(preset) }
        extraSessions = SessionPreset.allCases.filter { chosen.contains($0) && $0 != primarySession }
    }

    /// On ticks the Collage Layout first, as at the iPad; off empties the cycle.
    mutating func setCycling(_ on: Bool) {
        layoutCycleIDs = on ? [collageLayoutID] : []
    }

    /// Ticks or unticks one Layout. The last tick stays: the toggle is what turns cycling off.
    mutating func setCycle(_ id: String, ticked: Bool) {
        var ids = layoutCycleIDs.filter { $0 != id }
        if ticked { ids.append(id) }
        guard !ids.isEmpty else { return }
        layoutCycleIDs = ids
    }
}
