import Foundation

/// One party the booth is set up for, such as "Jess's 30th". Persisted as JSON by `EventStore`.
///
/// Decoding tolerates missing keys (each falls back to its default), so slices can add fields
/// without breaking Events saved by an earlier build.
struct Event: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var createdAt: Date
    /// The big one-tap start button on the Attract Screen.
    var primarySession: SessionPreset
    /// The smaller "Or try" options beside it, in order. Never contains `primarySession`.
    var extraSessions: [SessionPreset]
    /// Id of the Layout Collage Sessions use: a built-in (`BuiltInLayouts`) or one in the `LayoutStore`.
    var layoutID: String
    /// Id of the 1-slot Layout Single Sessions use.
    var singleLayoutID: String
    /// Id of the Layout Photo strip Sessions use: one the printer cuts into two 2×6 strips (`Layout.printsAsStrips`).
    var stripLayoutID: String
    /// File name of the Overlay PNG inside the Event's folder (`EventStore.overlayURL`), or nil
    /// for no Overlay. The PNG is exactly the Collage Layout's canvas size.
    var overlayFileName: String?
    var copiesPerSession: Int
    /// Review offers a Retake (once per Session) before anything is printed.
    var allowRetake: Bool
    /// How long Photo and GIF Review stays up before moving on by itself, in seconds.
    var reviewSeconds: Int
    /// Printing is an Event opt-in; old Events decode with it off.
    var printingEnabled: Bool
    /// With printing on, a Photo Session prints only when a guest taps Print on Review (which also
    /// ends Review). Done, auto-advance and walk-off don't print. Old Events decode with it off.
    var printsOnRequest: Bool
    /// Seconds counted down before the first Shot.
    var firstShotCountdown: Int
    /// Seconds counted down before each later Shot.
    var betweenShotsCountdown: Int
    var countdownSounds: Bool
    /// Nonstop: how long each photo shows before the next countdown starts by itself, in seconds.
    /// 0 skips the review (the next countdown follows the Shot at once).
    var nonstopReviewSeconds: Int
    /// Nonstop: ask "Still going?" after this many photos with no touch. 0 never asks.
    var nonstopCheckInEvery: Int
    /// Show a looping stick-figure pose (or dance) hint during the countdowns. Off unless the Operator turns it on.
    var poseHints: Bool
    /// Operator-entered guestbook prompt; nil means the default (see `guestbookPrompt`).
    var customGuestbookPrompt: String?
    /// Play the Guestbook Message's sound on Playback (muted by default).
    var playbackSound: Bool
    /// Also save each Composite to the Photos library.
    var saveToPhotos: Bool
    /// Keep an Original Shot of every Shot in an accepted Photo Session, at `originalsSize`.
    var keepOriginals: Bool
    var originalsSize: OriginalsSize
    var themeID: BoothLookID
    /// Optional #RRGGBB override for theme accents.
    var customAccent: String?
    /// Text for generated logos; nil or blank uses the Event name (initials for a monogram).
    var customLogoText: String?
    var cameraProfile: CameraProfile
    /// Reapply `cameraProfile` every time the Main Camera (re)connects.
    var reapplyCameraProfileOnReconnect: Bool
    /// Attract Screen shows a "Recently at the booth" card of the Event's latest Composites and GIFs.
    var showRecentOnStart: Bool
    /// After a minute with no touch, the Attract Screen shows those items full-screen.
    var showcaseWhenIdle: Bool
    /// A Protected Event: guest content is sealed with the Event's `vault.json`. Chosen
    /// at creation and never changed. Implies no Photos, no Attract Recents and no email capture.
    var isProtected: Bool
    /// Review offers the Session's Layout and up to two others with the same Shot count and
    /// orientation (`GuestLayoutChoices`). Off unless the Operator turns it on.
    var guestLayoutSwitch: Bool
    /// Layouts the Operator unticked for `guestLayoutSwitch`. Excluded rather than included, so a
    /// Layout added later is offered without revisiting setup.
    var guestLayoutExcludedIDs: [String]
    /// How often a Photo Session ends in a jump scare (`JumpScare`). Off unless the Operator picks otherwise.
    var jumpScare: JumpScare = .off
    /// Layouts the Event's Collage Sessions take turns with, shuffled (`LayoutCycle`). Empty, or just
    /// one, means cycling is off and Collage Sessions use `layoutID`. `layoutID` stays the Layout the
    /// Overlay is sized for.
    var layoutCycleIDs: [String] = []
    /// Where the cycle is: the shuffled order and how far through it, so a relaunch carries on.
    var layoutCycleRound = ShuffledRound<String>()
    /// Smart crop: each Shot's crop pans to keep what matters in frame (`SmartCrop`) instead of
    /// centring. On for new Events; an Event saved before it decodes off, so its collages don't change.
    var smartCrop: Bool = true
    /// How each place draws the host logo (`LogoVariants`): a default treatment plus per-place
    /// overrides. An Event saved before it decodes as all-original.
    var logoVariants: LogoVariants = .original
    /// A Photo strip prints its right-hand strip in black and white and its left in colour, so the two
    /// strips the printer cuts apart differ (`CompositeRecipe`). Off for new and old Events.
    var oneStripBlackAndWhite: Bool = false
    /// Review uploads the Photo Session's Composite to the share site (`ReviewQRCode`) and, once the
    /// upload succeeds, shows a QR code guests scan to download it. Never on a Protected Event. Off
    /// for new and old Events.
    var qrCodeOnReview: Bool = false
    /// Adds the minimal SnapSpot S viewfinder mark on prints and composites when no host logo is set.
    /// Defaults on for new SnapSpot Look Events; old Events decode off so white-label Events stay unchanged.
    var showBrandWatermark: Bool = false

    init(
        id: UUID = UUID(),
        name: String,
        createdAt: Date = Date(),
        sessionKinds: SessionsOffered = .all,
        layoutPreset: LayoutPreset = .heroAndTwo,
        singleLayoutID: String = BuiltInLayouts.defaultSingleID,
        stripLayoutID: String = BuiltInLayouts.defaultStripID,
        overlayFileName: String? = nil,
        copiesPerSession: Int = 1,
        allowRetake: Bool = true,
        reviewSeconds: Int = Event.defaultReviewSeconds,
        printingEnabled: Bool = false,
        printsOnRequest: Bool = false,
        firstShotCountdown: Int = 5,
        betweenShotsCountdown: Int = 3,
        countdownSounds: Bool = true,
        nonstopReviewSeconds: Int = Event.defaultNonstopReviewSeconds,
        nonstopCheckInEvery: Int = Event.defaultNonstopCheckInEvery,
        poseHints: Bool = false,
        customGuestbookPrompt: String? = nil,
        playbackSound: Bool = false,
        saveToPhotos: Bool = true,
        keepOriginals: Bool = true,
        originalsSize: OriginalsSize = .large,
        themeID: BoothLookID = .snapSpot,
        customAccent: String? = nil,
        customLogoText: String? = nil,
        cameraProfile: CameraProfile = CameraProfile(),
        reapplyCameraProfileOnReconnect: Bool = true,
        showRecentOnStart: Bool = true,
        showcaseWhenIdle: Bool = true,
        isProtected: Bool = false,
        guestLayoutSwitch: Bool = false,
        guestLayoutExcludedIDs: [String] = [],
        showBrandWatermark: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        (primarySession, extraSessions) = SessionPreset.presets(for: sessionKinds)
        self.layoutID = layoutPreset.rawValue
        self.singleLayoutID = singleLayoutID
        self.stripLayoutID = stripLayoutID
        self.overlayFileName = overlayFileName
        self.copiesPerSession = copiesPerSession
        self.allowRetake = allowRetake
        self.reviewSeconds = reviewSeconds
        self.printingEnabled = printingEnabled
        self.printsOnRequest = printsOnRequest
        self.firstShotCountdown = firstShotCountdown
        self.betweenShotsCountdown = betweenShotsCountdown
        self.countdownSounds = countdownSounds
        self.nonstopReviewSeconds = nonstopReviewSeconds
        self.nonstopCheckInEvery = nonstopCheckInEvery
        self.poseHints = poseHints
        self.customGuestbookPrompt = customGuestbookPrompt
        self.playbackSound = playbackSound
        self.saveToPhotos = saveToPhotos
        self.keepOriginals = keepOriginals
        self.originalsSize = originalsSize
        self.themeID = themeID
        self.customAccent = customAccent
        self.customLogoText = customLogoText
        self.cameraProfile = cameraProfile
        self.reapplyCameraProfileOnReconnect = reapplyCameraProfileOnReconnect
        self.showRecentOnStart = showRecentOnStart
        self.showcaseWhenIdle = showcaseWhenIdle
        self.isProtected = isProtected
        self.guestLayoutSwitch = guestLayoutSwitch
        self.guestLayoutExcludedIDs = guestLayoutExcludedIDs
        self.showBrandWatermark = showBrandWatermark ?? (themeID == .snapSpot)
        enforceProtection()
    }

    static let defaultReviewSeconds = 30
    static let reviewSecondsChoices = [5, 10, 15, 20, 30, 45, 60]
    static let defaultNonstopReviewSeconds = 3
    static let defaultNonstopCheckInEvery = 10

    /// A Protected Event never puts guest content in Photos, on the Attract Screen or on the share site.
    mutating func enforceProtection() {
        guard isProtected else { return }
        saveToPhotos = false
        showRecentOnStart = false
        showcaseWhenIdle = false
        qrCodeOnReview = false
    }

    /// Which Session kinds the Attract Screen offers, derived from the presets. Setting it
    /// rebuilds the presets (a legacy shortcut for tests and old callers).
    var sessionKinds: SessionsOffered {
        get {
            let all = [primarySession] + extraSessions
            return SessionsOffered(photo: all.contains { $0.kind == .photo },
                                   gif: all.contains { $0.kind == .gif },
                                   guestbook: all.contains { $0.kind == .guestbook })
        }
        set { (primarySession, extraSessions) = SessionPreset.presets(for: newValue) }
    }

    /// The original four Layouts by their old name; other Layouts read as Hero and two.
    var layoutPreset: LayoutPreset {
        get { LayoutPreset(rawValue: layoutID) ?? .heroAndTwo }
        set { layoutID = newValue.rawValue }
    }

    /// The prompt on Get ready, e.g. "Leave a message for Jess's Party". Setting it to the
    /// default or an empty string clears the custom prompt, so it follows later renames.
    var guestbookPrompt: String {
        get { customGuestbookPrompt ?? Self.defaultGuestbookPrompt(for: name) }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            customGuestbookPrompt = trimmed.isEmpty || trimmed == Self.defaultGuestbookPrompt(for: name) ? nil : newValue
        }
    }

    static func defaultGuestbookPrompt(for name: String) -> String { "Leave a message for \(name)" }

    // MARK: Codable (missing keys fall back to defaults)

    enum CodingKeys: String, CodingKey {
        case id, name, createdAt, primarySession, extraSessions, layoutID, singleLayoutID, stripLayoutID, overlayFileName, copiesPerSession, allowRetake, reviewSeconds, printingEnabled, printsOnRequest
        case firstShotCountdown, betweenShotsCountdown, countdownSounds, nonstopReviewSeconds, nonstopCheckInEvery, poseHints, customGuestbookPrompt
        case playbackSound, saveToPhotos, keepOriginals, originalsSize, themeID, customAccent, customLogoText, cameraProfile, reapplyCameraProfileOnReconnect
        case showRecentOnStart, showcaseWhenIdle, isProtected
        case guestLayoutSwitch, guestLayoutExcludedIDs
        case jumpScare
        case layoutCycleIDs, layoutCycleRound
        case smartCrop
        case logoVariants
        case oneStripBlackAndWhite
        case qrCodeOnReview
        case showBrandWatermark
    }

    private enum LegacyKeys: String, CodingKey { case layoutPreset, sessionKinds }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Event(name: "")
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Party"
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        // Events saved before presets stored `sessionKinds`; "both" predates GIF Sessions, so those
        // Events get every kind, GIF included.
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let kinds = try legacy.decodeIfPresent(SessionsOffered.self, forKey: .sessionKinds) ?? .all
        let (legacyPrimary, legacyExtras) = SessionPreset.presets(for: kinds == .both ? .all : kinds)
        // A Preset a newer build saved is dropped: an unknown primary falls back
        // to the legacy one (Collage), and only the unknown extras go, not the whole list.
        let primary = (try? c.decodeIfPresent(SessionPreset.self, forKey: .primarySession)) ?? nil
        primarySession = primary ?? legacyPrimary
        let extras = (try? c.decodeIfPresent([String].self, forKey: .extraSessions))?.map(SessionPreset.known)
        extraSessions = SessionPreset.normalizedExtras(extras ?? (primary == nil ? legacyExtras : defaults.extraSessions),
                                                       primary: primarySession)
        // Events saved before the Layout library stored the preset name under `layoutPreset`.
        layoutID = try c.decodeIfPresent(String.self, forKey: .layoutID)
            ?? decoder.container(keyedBy: LegacyKeys.self).decodeIfPresent(String.self, forKey: .layoutPreset)
            ?? defaults.layoutID
        singleLayoutID = try c.decodeIfPresent(String.self, forKey: .singleLayoutID) ?? defaults.singleLayoutID
        if let strip = try c.decodeIfPresent(String.self, forKey: .stripLayoutID) {
            stripLayoutID = strip
        } else if Layout.printsAsStrips(id: layoutID) {
            // Saved before Photo strip was its own Preset, with a strip Layout as its Collage Layout: those
            // Sessions were photo strips, so they become the Photo strip Preset with that Layout. The Collage
            // Layout stays as it was, so the Overlay keeps fitting.
            stripLayoutID = layoutID
            if primarySession == .collage { primarySession = .strip }
            extraSessions = extraSessions.map { $0 == .collage ? .strip : $0 }
        } else {
            stripLayoutID = defaults.stripLayoutID
        }
        overlayFileName = try c.decodeIfPresent(String.self, forKey: .overlayFileName)
        copiesPerSession = try c.decodeIfPresent(Int.self, forKey: .copiesPerSession) ?? defaults.copiesPerSession
        allowRetake = try c.decodeIfPresent(Bool.self, forKey: .allowRetake) ?? defaults.allowRetake
        reviewSeconds = max(1, try c.decodeIfPresent(Int.self, forKey: .reviewSeconds) ?? defaults.reviewSeconds)
        printingEnabled = try c.decodeIfPresent(Bool.self, forKey: .printingEnabled) ?? false
        printsOnRequest = try c.decodeIfPresent(Bool.self, forKey: .printsOnRequest) ?? false
        firstShotCountdown = try c.decodeIfPresent(Int.self, forKey: .firstShotCountdown) ?? defaults.firstShotCountdown
        betweenShotsCountdown = try c.decodeIfPresent(Int.self, forKey: .betweenShotsCountdown) ?? defaults.betweenShotsCountdown
        countdownSounds = try c.decodeIfPresent(Bool.self, forKey: .countdownSounds) ?? defaults.countdownSounds
        nonstopReviewSeconds = max(0, try c.decodeIfPresent(Int.self, forKey: .nonstopReviewSeconds) ?? defaults.nonstopReviewSeconds)
        nonstopCheckInEvery = max(0, try c.decodeIfPresent(Int.self, forKey: .nonstopCheckInEvery) ?? defaults.nonstopCheckInEvery)
        poseHints = try c.decodeIfPresent(Bool.self, forKey: .poseHints) ?? defaults.poseHints
        customGuestbookPrompt = try c.decodeIfPresent(String.self, forKey: .customGuestbookPrompt)
        playbackSound = try c.decodeIfPresent(Bool.self, forKey: .playbackSound) ?? defaults.playbackSound
        saveToPhotos = try c.decodeIfPresent(Bool.self, forKey: .saveToPhotos) ?? defaults.saveToPhotos
        keepOriginals = try c.decodeIfPresent(Bool.self, forKey: .keepOriginals) ?? defaults.keepOriginals
        originalsSize = (try? c.decodeIfPresent(OriginalsSize.self, forKey: .originalsSize)) ?? defaults.originalsSize
        themeID = (try? c.decodeIfPresent(BoothLookID.self, forKey: .themeID)) ?? defaults.themeID
        customAccent = (try? c.decodeIfPresent(String.self, forKey: .customAccent))
            .flatMap { ThemeAccent.color($0) == nil ? nil : $0 }
        customLogoText = try c.decodeIfPresent(String.self, forKey: .customLogoText)
        cameraProfile = try c.decodeIfPresent(CameraProfile.self, forKey: .cameraProfile) ?? defaults.cameraProfile
        reapplyCameraProfileOnReconnect = try c.decodeIfPresent(Bool.self, forKey: .reapplyCameraProfileOnReconnect)
            ?? defaults.reapplyCameraProfileOnReconnect
        showRecentOnStart = try c.decodeIfPresent(Bool.self, forKey: .showRecentOnStart) ?? defaults.showRecentOnStart
        showcaseWhenIdle = try c.decodeIfPresent(Bool.self, forKey: .showcaseWhenIdle) ?? defaults.showcaseWhenIdle
        isProtected = try c.decodeIfPresent(Bool.self, forKey: .isProtected) ?? false
        guestLayoutSwitch = try c.decodeIfPresent(Bool.self, forKey: .guestLayoutSwitch) ?? false
        guestLayoutExcludedIDs = try c.decodeIfPresent([String].self, forKey: .guestLayoutExcludedIDs) ?? []
        jumpScare = (try? c.decodeIfPresent(JumpScare.self, forKey: .jumpScare)) ?? .off
        layoutCycleIDs = (try? c.decodeIfPresent([String].self, forKey: .layoutCycleIDs)) ?? []
        layoutCycleRound = (try? c.decodeIfPresent(ShuffledRound<String>.self, forKey: .layoutCycleRound)) ?? ShuffledRound()
        smartCrop = try c.decodeIfPresent(Bool.self, forKey: .smartCrop) ?? false
        logoVariants = (try? c.decodeIfPresent(LogoVariants.self, forKey: .logoVariants)) ?? .original
        oneStripBlackAndWhite = try c.decodeIfPresent(Bool.self, forKey: .oneStripBlackAndWhite) ?? false
        qrCodeOnReview = try c.decodeIfPresent(Bool.self, forKey: .qrCodeOnReview) ?? false
        showBrandWatermark = try c.decodeIfPresent(Bool.self, forKey: .showBrandWatermark) ?? false
        enforceProtection()
    }
}

/// The kind of one Session.
enum SessionKind: String, Codable, Hashable, Sendable, CaseIterable {
    case photo
    case gif
    case guestbook
}

/// What a start button on the Attract Screen begins: one tap, straight to the countdown.
enum SessionPreset: String, Codable, CaseIterable, Sendable {
    /// Three Shots on a sheet the printer cuts into two identical 2×6 strips (`Event.stripLayoutID`).
    case strip
    case collage, single, stopMotion, boomerang, message
    /// Back-to-back Singles until the guests tap Done (nonstop-singles). Never printed.
    case nonstop

    var kind: SessionKind {
        switch self {
        case .strip, .collage, .single, .nonstop: return .photo
        case .stopMotion, .boomerang: return .gif
        case .message: return .guestbook
        }
    }

    /// Operator-facing name, for Event setup.
    var displayName: String {
        switch self {
        case .strip: return "Photo strip"
        case .collage: return "Collage"
        case .single: return "Single photo"
        case .stopMotion: return "Stop-motion GIF"
        case .boomerang: return "Boomerang GIF"
        case .message: return "Message"
        case .nonstop: return "Nonstop singles"
        }
    }

    /// Presets equivalent to a legacy "Sessions offered" choice.
    static func presets(for kinds: SessionsOffered) -> (primary: SessionPreset, extras: [SessionPreset]) {
        // "both" predates GIF Sessions; those Events get every kind.
        let kinds = kinds == .both ? .all : kinds
        var offered: [SessionPreset] = []
        if kinds.offers(.photo) { offered.append(.collage) }
        if kinds.offers(.gif) { offered.append(.boomerang) }
        if kinds.offers(.guestbook) { offered.append(.message) }
        let primary = offered.first ?? .collage
        return (primary, Array(offered.dropFirst()))
    }

    /// Drops duplicates and the primary from `extras`, keeping order.
    static func normalizedExtras(_ extras: [SessionPreset], primary: SessionPreset) -> [SessionPreset] {
        var seen: Set<SessionPreset> = [primary]
        return extras.filter { seen.insert($0).inserted }
    }
}

/// Which Session kinds an Event offers. Legacy raw values remain decodable.
enum SessionsOffered: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case photo
    case gif
    case guestbook
    /// Legacy (saved before GIF Sessions existed): decoded as `.all` by `Event`.
    case both
    case photoAndGuestbook
    case photoAndGif
    case gifAndGuestbook
    case all

    var id: Self { self }

    func offers(_ kind: SessionKind) -> Bool {
        switch self {
        case .both, .photoAndGuestbook: return kind == .photo || kind == .guestbook
        case .photo: return kind == .photo
        case .gif: return kind == .gif
        case .guestbook: return kind == .guestbook
        case .photoAndGif: return kind == .photo || kind == .gif
        case .gifAndGuestbook: return kind == .gif || kind == .guestbook
        case .all: return true
        }
    }

    var displayName: String {
        switch self {
        case .photo: return "Photo"
        case .gif: return "GIF"
        case .guestbook: return "Guestbook"
        case .both, .photoAndGuestbook: return "Photo and Guestbook"
        case .photoAndGif: return "Photo and GIF"
        case .gifAndGuestbook: return "GIF and Guestbook"
        case .all: return "All"
        }
    }

    init(photo: Bool, gif: Bool, guestbook: Bool) {
        switch (photo, gif, guestbook) {
        case (true, true, true): self = .all
        case (true, true, false): self = .photoAndGif
        case (true, false, true): self = .photoAndGuestbook
        case (false, true, true): self = .gifAndGuestbook
        case (true, false, false): self = .photo
        case (false, true, false): self = .gif
        case (false, false, true): self = .guestbook
        case (false, false, false): self = .photo
        }
    }
}

// MARK: - Presets this build doesn't know

extension SessionPreset {
    /// The Presets among `rawValues` this build knows, in order. A newer build's Preset is dropped, so
    /// one new Preset never fails a whole Event or Remote message.
    static func known(_ rawValues: [String]) -> [SessionPreset] {
        rawValues.compactMap(SessionPreset.init(rawValue:))
    }
}

/// A list of Presets that decodes leniently (`SessionPreset.known`) and encodes as a plain list.
@propertyWrapper
struct KnownPresets: Codable, Hashable, Sendable {
    var wrappedValue: [SessionPreset]

    init(wrappedValue: [SessionPreset]) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        wrappedValue = SessionPreset.known(try decoder.singleValueContainer().decode([String].self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

// MARK: - Nonstop

extension SessionPreset {
    /// A Session of this Preset is never printed, even at an Event that prints: no Print is queued and
    /// the printer isn't asked.
    var neverPrints: Bool { self == .nonstop }
}
