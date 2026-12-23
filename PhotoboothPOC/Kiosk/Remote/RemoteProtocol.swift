import Foundation

// The messages between a booth and a Remote (the Operator's phone). Both ends are this app, so the
// types are shared; every message travels in a `RemoteEnvelope` that carries the protocol version.

enum RemoteProtocol {
    /// Bump when a message changes shape. A mismatch ends in "Update the app on both devices".
    /// 2: Finish Session (`RemoteCommand.finishSession`, `BoothSnapshot.finishAction`).
    /// 3: Gallery requests (`RemoteToBooth.media`, `BoothToRemote.media`).
    /// 4: Reprint and Delete everywhere (`RemoteCommand.reprint`, `.deleteEverywhere`, `RemoteResult.deleted`).
    /// 5: Unlock a Protected Event from the Remote (`RemoteCommand.unlockEvent`).
    /// 6: Scare the next one (`RemoteCommand.armScare`, `.disarmScare`, `BoothSnapshot.scareArmed`).
    ///    Still 6 with Presets newer than v6 (Nonstop...): they travel only in optional fields a v6 phone
    ///    ignores (`BoothSnapshot.allOfferedPresets`, `Now.newPreset`), and an unknown Preset decodes
    ///    instead of failing. So a new Preset doesn't need a bump.
    /// 7: Event setup from the Remote (`RemoteMediaQuery.eventSetup`, `RemoteCommand.updateEventSetup`,
    ///    `BoothSnapshot.setupBlocker`).
    /// 8: Live view on the Remote (`RemoteMediaQuery.liveFrame`, `RemoteCommand.takePhoto`).
    /// 9: A queued Print's large preview and cancelling several Prints at once
    ///    (`RemoteMediaQuery.printPreview`, `RemoteCommand.cancelPrints`).
    /// 10: Photo strip Preset in Event setup (`RemoteEventSetup.stripLayoutID`; a v9 phone can't decode a
    ///     setup whose Presets include `.strip`).
    /// 11: One strip in black & white in Event setup (`RemoteEventSetup.oneStripBlackAndWhite`; a v10 phone's
    ///     setup lacks it, so a Save would fail to decode at the booth).
    /// 12: QR code on Review in Event setup (`RemoteEventSetup.qrCodeOnReview`; a v11 phone's setup lacks it).
    /// 13: Get QR code from the Remote's Gallery (`RemoteCommand.uploadForQRCode`, `RemoteResult.shareLink`,
    ///     `RemoteMediaItem.canUploadForQRCode`; a v12 booth can't decode the command).
    /// 14: Review duration in Event setup (`RemoteEventSetup.reviewSeconds`; a v13 phone's setup lacks it).
    static let version = RemoteProtocolVersion.current
}

/// A Protected Event's password on its way to the booth. It travels only inside
/// the TLS-PSK connection and prints as a mask, so a log line, a snapshot or a debug dump of a command
/// never shows it. Neither end keeps it after the request.
struct RemotePassword: Codable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
                       CustomReflectable {
    /// Read only to derive the Event's key (`EventStore.unlock(password:for:)`).
    let revealed: String

    init(_ password: String) { revealed = password }

    init(from decoder: Decoder) throws {
        revealed = try decoder.singleValueContainer().decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(revealed)
    }

    var description: String { "••••" }
    var debugDescription: String { "••••" }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

// MARK: - Remote → booth

/// What a Remote asks the booth to do. The booth's `RemoteHost` decides whether it's safe.
enum RemoteCommand: Codable, Hashable, Sendable {
    case startSession(SessionPreset)
    case startTestSession(SessionKind)
    case pauseQueue
    case resumeQueue
    case retryPrint(Print.ID)
    case cancelPrint(Print.ID)
    /// Cancels the chosen Prints. One already printing, or held by an interrupted deletion, stays.
    case cancelPrints([Print.ID])
    case clearQueue
    /// Ends the guest Session the way a guest would; the booth decides how from its screen (`RemoteFinish`).
    case finishSession
    /// Queues a Gallery Composite again, like Reprint in the iPad Gallery. `copies` is 1...4, as Event setup allows.
    case reprint(mediaID: UUID, copies: Int)
    /// Deletes a Gallery item everywhere through the deletion journal. The phone's two-step
    /// confirm came first; the booth re-checks everything and plans the deletion itself.
    case deleteEverywhere(mediaID: UUID)
    /// Unlocks the current Protected Event for this connection's Gallery. The booth
    /// derives the key as Operator Mode does, counts wrong passwords per Event, and relocks after 15
    /// minutes without Gallery use or when this connection ends.
    case unlockEvent(password: RemotePassword)
    /// Arms a jump scare for the booth's next Photo Session. It only sets a flag: the
    /// booth decides when the scare runs, inside that Session's last countdown. Refused when the Event
    /// has the scare Off.
    case armScare
    case disarmScare
    /// Saves the settings the Remote changed in Event setup. Refused unless the
    /// booth is idle on its guest screens, as Start Session is (`BoothSnapshot.setupBlocker`).
    case updateEventSetup(RemoteEventSetupChange)
    /// Takes a photo from the Remote's live view: a Single Session with a short first
    /// countdown (`RemoteLive.takePhotoCountdown`), saved and printed like any Single. Refused as Start
    /// Session is.
    case takePhoto
    /// Uploads a Gallery Composite to the share site for its QR code. The booth
    /// uploads with its own token and answers `RemoteResult.shareLink`; the phone sends nothing there.
    case uploadForQRCode(mediaID: UUID)

    /// One line for the booth's log. Never the password.
    var logDescription: String {
        switch self {
        case .startSession(let preset): return "startSession(\(preset.rawValue))"
        case .startTestSession(let kind): return "startTestSession(\(kind.rawValue))"
        case .pauseQueue: return "pauseQueue"
        case .resumeQueue: return "resumeQueue"
        case .retryPrint(let id): return "retryPrint(\(id.uuidString.prefix(8)))"
        case .cancelPrint(let id): return "cancelPrint(\(id.uuidString.prefix(8)))"
        case .cancelPrints(let ids): return "cancelPrints(\(ids.count))"
        case .clearQueue: return "clearQueue"
        case .finishSession: return "finishSession"
        case .reprint(let id, let copies): return "reprint(\(id.uuidString.prefix(8)), \(copies) \(copies == 1 ? "copy" : "copies"))"
        case .deleteEverywhere(let id): return "deleteEverywhere(\(id.uuidString.prefix(8)))"
        case .unlockEvent: return "unlockEvent"
        case .armScare: return "armScare"
        case .disarmScare: return "disarmScare"
        case .updateEventSetup(let change): return "updateEventSetup(\(change.changedSettings.joined(separator: ", ")))"
        case .takePhoto: return "takePhoto"
        case .uploadForQRCode(let id): return "uploadForQRCode(\(id.uuidString.prefix(8)))"
        }
    }
}

struct RemoteRequest: Codable, Hashable, Sendable {
    var id: UUID
    var command: RemoteCommand

    init(id: UUID = UUID(), command: RemoteCommand) {
        self.id = id
        self.command = command
    }
}

/// Sent once when a Remote connects, so the booth can list who is connected.
struct RemoteHello: Codable, Hashable, Sendable {
    var deviceName: String
    var appVersion: String
}

enum RemoteToBooth: Codable, Hashable, Sendable {
    case hello(RemoteHello)
    case command(RemoteRequest)
    /// A Gallery request. It only reads, so it never mixes with state-changing commands.
    case media(RemoteMediaRequest)
}

/// What a Remote's Gallery asks the booth for. Each answers with one `RemoteMediaResult`; none
/// changes booth state, so they're answered during a Session too.
/// Later Gallery reads are new cases here; reprint, delete and unlock are commands.
enum RemoteMediaQuery: Codable, Hashable, Sendable {
    /// One page of the Event's Composites, GIFs and Guestbook Messages, newest first. Pages start at 0.
    case listMedia(page: Int, pageSize: Int)
    /// A JPEG of about `RemoteMediaThumbnail.longEdge` px; a Guestbook Message's is a poster frame.
    case thumbnail(id: UUID)
    /// `length` bytes of a Composite's or GIF's full-size file from `offset`, at most
    /// `RemoteMediaChunk.maxLength`. The Remote asks for one chunk at a time (`RemoteClient.download`).
    case fetchMedia(id: UUID, offset: Int, length: Int)
    /// The current Event's settings a Remote may change, and the Layouts to pick from.
    /// Answered at any time, a locked Protected Event too: settings aren't guest content.
    case eventSetup
    /// One frame of a live feed, while the Remote's Live screen is open. The booth
    /// paces the feed (`RemoteLiveFrame.nextAfterMilliseconds`) and slows it during a Session.
    case liveFrame(RemoteLiveFeed)
    /// A queued Print's Composite, about `RemotePrintPreview.longEdge` px, answered as `.thumbnail`.
    /// Only a Composite still in the Print Queue is looked up.
    case printPreview(id: UUID)

    /// One line for the booth's log.
    var logDescription: String {
        switch self {
        case .listMedia(let page, let pageSize): return "listMedia(page \(page), \(pageSize) per page)"
        case .thumbnail(let id): return "thumbnail(\(id.uuidString.prefix(8)))"
        case .fetchMedia(let id, let offset, let length): return "fetchMedia(\(id.uuidString.prefix(8)), \(length) bytes at \(offset))"
        case .eventSetup: return "eventSetup"
        case .liveFrame(let feed): return "liveFrame(\(feed.rawValue))"
        case .printPreview(let id): return "printPreview(\(id.uuidString.prefix(8)))"
        }
    }
}

struct RemoteMediaRequest: Codable, Hashable, Sendable {
    var id: UUID
    var query: RemoteMediaQuery

    init(id: UUID = UUID(), query: RemoteMediaQuery) {
        self.id = id
        self.query = query
    }
}

// MARK: - Booth → Remote

/// Why the booth refused a command. `code` is for the Remote's logic, `message` is shown to the
/// Operator as is, so a phone running an older app can still explain a refusal it doesn't know.
struct RemoteRefusal: Codable, Hashable, Sendable {
    enum Code: String, Codable, Sendable {
        case sessionInProgress, operatorModeOpen, pinPadOpen, settingUp, noCamera
        case presetNotOffered, guestbookUnavailable, didNotStart
        case printNotFound, printPrinting, printNotFailed, printHeld
        case noSession, testSessionRunning
        /// Gallery reads (`RemoteMediaResult.refused`).
        case noFullSize, outOfRange
        /// Reprint and Delete everywhere.
        case eventLocked, itemNotFound, notReprintable, badCopies, printingOff, deletionInProgress, itemPrinting
        case photosIndexNeedsRepair, deleteFailed
        /// Unlocking from the Remote.
        case wrongPassword, tooManyTries, notProtected, unlockBusy, unlockInterrupted
        /// Scare the next one.
        case scareOff
        /// A Start Session for a Preset this booth's build doesn't know (a newer Remote's).
        case unknownPreset
        /// Event setup from the Remote.
        case eventChanged, layoutMissing, badSetting
        /// Get QR code from the Remote's Gallery.
        case notUploadable, uploadUnavailable, uploadFailed
    }

    var code: String
    var message: String

    init(_ code: Code, _ message: String) {
        self.code = code.rawValue
        self.message = message
    }

    var kind: Code? { Code(rawValue: code) }

    static let sessionInProgress = RemoteRefusal(.sessionInProgress, "A Session is in progress")
    static let operatorModeOpen = RemoteRefusal(.operatorModeOpen, "Operator Mode is open at the booth")
    static let pinPadOpen = RemoteRefusal(.pinPadOpen, "Someone is entering the PIN at the booth")
    static let settingUp = RemoteRefusal(.settingUp, "The setup guide is open at the booth")
    static let noCamera = RemoteRefusal(.noCamera, "No camera is available")
    static let presetNotOffered = RemoteRefusal(.presetNotOffered, "This Event doesn't offer that Session")
    static let guestbookUnavailable = RemoteRefusal(.guestbookUnavailable, "Messages can't be recorded right now")
    static let didNotStart = RemoteRefusal(.didNotStart, "The booth couldn't start the Session")
    static let printNotFound = RemoteRefusal(.printNotFound, "That Print is no longer in the queue")
    static let printPrinting = RemoteRefusal(.printPrinting, "That Print is already printing")
    static let printNotFailed = RemoteRefusal(.printNotFailed, "That Print hasn't failed")
    static let printHeld = RemoteRefusal(.printHeld, "That Print is held by a deletion; restart the booth app")
    static let noSession = RemoteRefusal(.noSession, "No guest Session is running")
    static let testSessionRunning = RemoteRefusal(.testSessionRunning, "A Test Session is running")
    static let noFullSize = RemoteRefusal(.noFullSize, "Get this one at the iPad")
    static let outOfRange = RemoteRefusal(.outOfRange, "That part of the file doesn't exist")
    /// Collages are only found while a Protected Event is unlocked, so nothing is deleted or reprinted while it's locked.
    static let eventLocked = RemoteRefusal(.eventLocked, "This Event is locked at the booth")
    static let itemNotFound = RemoteRefusal(.itemNotFound, "That item is no longer in the Gallery")
    static let notReprintable = RemoteRefusal(.notReprintable, "Only photos can be reprinted")
    static let badCopies = RemoteRefusal(.badCopies, "Choose 1 to 4 copies")
    static let printingOff = RemoteRefusal(.printingOff, "Printing is off for this Event")
    static let deletionInProgress = RemoteRefusal(.deletionInProgress, "This item's deletion is already in progress")
    static let itemPrinting = RemoteRefusal(.itemPrinting, "A copy is printing right now. Try again once it's out")
    static let photosIndexNeedsRepair = RemoteRefusal(.photosIndexNeedsRepair,
                                                      "The booth's Photos index needs repair in Status. Nothing was removed")
    static let itemChanged = RemoteRefusal(.deleteFailed, "The item changed at the booth. Nothing was removed; try again")
    static let deleteUnfinished = RemoteRefusal(.deleteFailed,
                                                "Only partly removed at the booth. Relaunch the booth app to finish the deletion")
    static let notProtected = RemoteRefusal(.notProtected, "This Event isn't protected")
    static let unlockBusy = RemoteRefusal(.unlockBusy, "The booth is already unlocking this Event")
    static let unlockInterrupted = RemoteRefusal(.unlockInterrupted, "The Event changed at the booth while unlocking. Try again")
    static let scareOff = RemoteRefusal(.scareOff, "The jump scare is off for this Event")
    static let unknownPreset = RemoteRefusal(.unknownPreset, "The booth's app doesn't know that Session. Update the app on both devices")
    static let eventChanged = RemoteRefusal(.eventChanged, "The booth switched to another Event. Reload to see its setup")
    static let noPhotoSessions = RemoteRefusal(.presetNotOffered, "This Event doesn't offer photo Sessions")
    static let notUploadable = RemoteRefusal(.notUploadable, "Only photos get a QR code")
    /// The booth's own reason: no token, a Protected Event, the site unreachable or refusing the token.
    static func uploadUnavailable(_ message: String) -> RemoteRefusal { RemoteRefusal(.uploadUnavailable, message) }
    static func uploadFailed(_ message: String) -> RemoteRefusal { RemoteRefusal(.uploadFailed, message) }
    static let layoutMissing = RemoteRefusal(.layoutMissing, "That Layout is no longer on the booth. Reload and pick another")

    /// A setting outside what Event setup allows.
    static func badSetting(_ message: String) -> RemoteRefusal { RemoteRefusal(.badSetting, message) }

    /// A wrong password, with how many tries are left before the lockout.
    static func wrongPassword(triesLeft: Int) -> RemoteRefusal {
        RemoteRefusal(.wrongPassword, "That password doesn't open this Event. "
                      + (triesLeft == 1 ? "1 more try before a 10-minute wait" : "\(triesLeft) tries left"))
    }

    /// Too many wrong passwords: the booth won't try any for a while.
    static func tooManyTries(minutesLeft: Int) -> RemoteRefusal {
        RemoteRefusal(.tooManyTries, "Too many wrong passwords. Try again in \(minutesLeft) minute\(minutesLeft == 1 ? "" : "s")")
    }
}

enum RemoteResult: Codable, Hashable, Sendable {
    case ok
    case refused(RemoteRefusal)
    /// Delete everywhere finished at the booth. Photos copies never go from a Remote (iOS would ask
    /// at the booth, in front of Guests): this many wait in Photos items left behind on the iPad.
    case deleted(photosCopiesLeft: Int)
    /// Get QR code: the Composite's share page, now kept with it at the booth.
    case shareLink(URL)

    /// The booth did what was asked.
    var isDone: Bool {
        if case .refused = self { return false }
        return true
    }
}

/// What Finish Session does on the booth's current screen: what the guest's own Done or Start over
/// would do there.
enum RemoteFinish: String, Codable, Sendable {
    /// Review or GIF review: the guest's Done. A Photo Session's Composite is saved and its Print queued.
    case done
    /// Share is open on Review: it closes, then Done.
    case closeShareThenDone
    /// Recording or playing back a Guestbook Message: the guest's Done. The Message is kept.
    case keepMessage
    /// Any screen before Review: Start over. Nothing is saved or printed.
    case cancel
    /// Thank you: straight back to the Attract Screen.
    case skipThankYou
}

struct RemoteReply: Codable, Hashable, Sendable {
    var requestID: UUID
    var result: RemoteResult
}

/// Everything a Remote shows about the booth. Sent on connect, on change and as a heartbeat.
struct BoothSnapshot: Codable, Hashable, Sendable {
    enum RouterMode: String, Codable, Sendable {
        /// Guest screens.
        case guest
        /// The PIN pad is open at the booth.
        case pinPad
        /// Operator Mode is open at the booth.
        case operatorMode
        /// First-time setup (or the replayed guide) is open at the booth.
        case setup
    }

    /// What the guest screens are doing.
    struct Now: Codable, Hashable, Sendable {
        /// `GuestScreen.name` ("attract", "countdown", "hangOn", "breather"...).
        var screen: String
        var session: SessionKind?
        var preset: SessionPreset?
        var isTest: Bool
        /// 1-based Shot being counted down or just taken; 0 when idle.
        var shot: Int
        /// 1-based item of a chain of Sessions (Nonstop's photo n); nil outside a chain.
        var chainItem: Int? = nil
        /// The Session's Preset when a v6 phone wouldn't know it (Nonstop): `preset` then carries its
        /// stand-in (`SessionPreset.v6StandIn`). Read `shownPreset`.
        var newPreset: SessionPreset? = nil

        /// The Session's Preset, as this phone's build knows it.
        var shownPreset: SessionPreset? { newPreset ?? preset }
    }

    struct PrintRow: Codable, Hashable, Sendable, Identifiable {
        var id: Print.ID
        var status: Print.Status
        var copies: Int
        /// 1-based place in line; nil once finished.
        var position: Int?
        /// About how long until it has printed, in seconds.
        var estimatedWaitSeconds: Int?
        /// When the Session that made it ran.
        var sessionAt: Date
        /// The Layout's name ("Photo strip"...).
        var label: String
        var isTest: Bool
        /// The printer accepted a sheet and the booth is waiting to hear how it went.
        var sentToPrinter: Bool
        var canRetry: Bool
        var canCancel: Bool
        /// The Composite it prints, whose thumbnail the Remote asks for (`RemoteMediaQuery.thumbnail`).
        /// Optional, so a v6 phone ignores it and a phone talking to an older booth gets nil: no bump.
        var compositeID: UUID? = nil
    }

    struct Queue: Codable, Hashable, Sendable {
        var isPaused: Bool
        /// Prints not yet done, in queue order.
        var prints: [PrintRow]
    }

    var boothName: String
    var appVersion: String
    var eventName: String
    /// Presets a Guest could start right now, primary first, leaving out those a v6 phone wouldn't know
    /// (`allOfferedPresets` has every one). One this phone's build doesn't know is dropped. Read `offered`.
    @KnownPresets var offeredPresets: [SessionPreset]
    /// Sessions started at this Event (test Sessions aren't counted).
    var sessionCount: Int
    var printingEnabled: Bool

    var health: DeviceHealth
    var level: StatusLevel
    /// The most urgent reason for `level`; nil when green.
    var reason: String?
    var mode: RouterMode
    var now: Now
    var queue: Queue
    /// Why Start Session / Test Session would be refused right now; nil when the booth would accept.
    var sessionBlocker: RemoteRefusal?
    /// What Finish Session would do right now; nil when it would be refused (`finishBlocker`).
    var finishAction: RemoteFinish? = nil
    /// Why Finish Session would be refused right now; nil when the booth would accept.
    var finishBlocker: RemoteRefusal? = nil
    /// A jump scare is armed for the next Photo Session. Nil from a booth before protocol 6.
    var scareArmed: Bool? = nil
    /// Why Scare the next one would be refused right now (the Event has the scare Off); nil when the
    /// booth would accept.
    var scareBlocker: RemoteRefusal? = nil
    /// Every Preset a Guest could start right now, newer ones (Nonstop) included; nil from a booth that
    /// offers none newer than v6. A v6 phone ignores it.
    var allOfferedPresets: KnownPresets? = nil
    /// The Event prints a Photo Session only when a guest taps Print on Review, so Finish (as Done)
    /// doesn't print. Nil from an older booth, and an older phone ignores it: no bump.
    var printsOnRequest: Bool? = nil
    /// Why Save in the Remote's Event setup would be refused right now; nil when the booth would accept.
    var setupBlocker: RemoteRefusal? = nil

    /// The Presets the Remote offers to start, primary first.
    var offered: [SessionPreset] { allOfferedPresets?.wrappedValue ?? offeredPresets }
}

/// One Gallery item as the Remote lists it.
struct RemoteMediaItem: Codable, Hashable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable {
        case composite, gif, message
    }

    var id: UUID
    var kind: Kind
    /// When the Session made it (a Guestbook Message's recording time).
    var createdAt: Date
    /// The Layout's name, for a Composite.
    var layoutName: String?
    /// Composites and GIFs only in v1: a Guestbook Message reads "Get this one at the iPad".
    var canFetchFullSize: Bool
    /// Composites, as in the iPad Gallery.
    var canReprint: Bool
    /// A Composite's share page, when Review uploaded it for a QR code (`Composite.shareURL`). Nil from
    /// an older booth, and an older phone ignores it: no bump.
    var shareURL: URL? = nil
    /// A Composite without a link, at a booth that can upload it (a token saved, not a Protected Event):
    /// the viewer offers Get QR code. Nil from an older booth.
    var canUploadForQRCode: Bool? = nil
}

/// One page of the Gallery, newest first.
struct RemoteMediaPage: Codable, Hashable, Sendable {
    var page: Int
    var pageSize: Int
    var items: [RemoteMediaItem]
    /// Every item in the Gallery, so the Remote knows how many pages there are.
    var total: Int
}

enum RemoteMediaThumbnail {
    /// Pixels on the thumbnail's long edge.
    static let longEdge = 300
    /// A thumbnail is re-encoded smaller until it fits; far below `RemoteChannel.maxFrameLength`.
    static let maxBytes = 120_000
}

/// A queued Print's large preview on the Remote: big enough to check faces, one frame on the wire.
enum RemotePrintPreview {
    static let longEdge = 1600
    /// Well under `RemoteChannel.maxFrameLength` once base64 adds a third.
    static let maxBytes = 1_500_000
}

/// One slice of an item's full-size file. A Composite (1–3 MB) or GIF crosses the frame cap in
/// several, since base64 inside the JSON adds a third.
struct RemoteMediaChunk: Codable, Hashable, Sendable {
    /// The most raw bytes in one chunk: about 1.4 MB once base64-encoded, far under
    /// `RemoteChannel.maxFrameLength` (4 MB). The booth sends less when asked for more.
    static let maxLength = 1 << 20

    /// The whole file's size in bytes.
    var total: Int
    /// Where `data` starts in the file.
    var offset: Int
    var data: Data
    /// `image/jpeg` for a Composite, `image/gif` for a GIF.
    var contentType: String
}

enum RemoteMediaResult: Codable, Hashable, Sendable {
    case page(RemoteMediaPage)
    /// JPEG bytes.
    case thumbnail(Data)
    /// A slice of an item's full-size file (`RemoteMediaQuery.fetchMedia`).
    case chunk(RemoteMediaChunk)
    /// The Event is protected and locked at the booth: nothing is listed or sent.
    case locked
    /// No such item in the Gallery (deleted, a Test Session, or its file can't be read).
    case notFound
    /// The booth won't send this: `noFullSize` for a Guestbook Message, `outOfRange` for a slice
    /// past the end of the file. Its message is shown as is.
    case refused(RemoteRefusal)
    /// `RemoteMediaQuery.eventSetup`'s answer.
    case eventSetup(RemoteEventSetupForm)
    /// `RemoteMediaQuery.liveFrame`'s answer.
    case liveFrame(RemoteLiveFrame)
}

struct RemoteMediaReply: Codable, Hashable, Sendable {
    var requestID: UUID
    var result: RemoteMediaResult
}

enum BoothToRemote: Codable, Hashable, Sendable {
    case snapshot(BoothSnapshot)
    case reply(RemoteReply)
    case media(RemoteMediaReply)
}

// MARK: - Coding

/// Every message on the wire: `{"v": <version>, "body": ...}`.
struct RemoteEnvelope<Body: Codable>: Codable {
    var v: Int
    var body: Body
}

enum RemoteDecoded<Body> {
    case message(Body)
    /// The other device runs a different protocol version: "Update the app on both devices".
    case unsupportedVersion(Int)
    /// Not a message this app understands.
    case malformed
}

enum RemoteWire {
    private struct Header: Decodable { var v: Int }

    static func encode<Body: Codable>(_ body: Body) throws -> Data {
        try JSONEncoder().encode(RemoteEnvelope(v: RemoteProtocol.version, body: body))
    }

    /// Reads the version first, so a message from another version is reported, never misread.
    /// `version` is this device's (tests play an older device).
    static func decode<Body: Codable>(_ type: Body.Type, from data: Data,
                                      version: Int = RemoteProtocol.version) -> RemoteDecoded<Body> {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else { return .malformed }
        guard header.v == version else { return .unsupportedVersion(header.v) }
        guard let envelope = try? decoder.decode(RemoteEnvelope<Body>.self, from: data) else { return .malformed }
        return .message(envelope.body)
    }
}

// MARK: - Presets this build doesn't know

extension BoothSnapshot.Now {
    /// A Session of a Preset (or kind) this phone's build doesn't know reads as nil rather than failing
    /// the whole snapshot. Encoding is the synthesized one.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        screen = try c.decode(String.self, forKey: .screen)
        session = (try? c.decodeIfPresent(SessionKind.self, forKey: .session)) ?? nil
        preset = (try? c.decodeIfPresent(SessionPreset.self, forKey: .preset)) ?? nil
        isTest = try c.decode(Bool.self, forKey: .isTest)
        shot = try c.decode(Int.self, forKey: .shot)
        chainItem = (try? c.decodeIfPresent(Int.self, forKey: .chainItem)) ?? nil
        newPreset = (try? c.decodeIfPresent(SessionPreset.self, forKey: .newPreset)) ?? nil
    }
}

// MARK: - Presets newer than v6

extension SessionPreset {
    /// The Presets protocol 6 started with. A v6 phone throws on any other, so the booth sends
    /// only these in the fields it decodes, and the newer ones alongside.
    static let v6Wire: Set<SessionPreset> = [.collage, .single, .stopMotion, .boomerang, .message]

    /// What a v6 phone is told a Session of this Preset is: itself, or the nearest it knows (a Nonstop
    /// item is a Single), nil when there is none (it then shows the Session kind).
    var v6StandIn: SessionPreset? {
        if Self.v6Wire.contains(self) { return self }
        switch self {
        case .nonstop: return .single
        case .strip: return .collage
        default: return nil
        }
    }
}

extension BoothSnapshot {
    /// Puts `presets` on the snapshot so a v6 phone decodes it: those it knows in `offeredPresets`,
    /// every one in `allOfferedPresets` when any is newer.
    mutating func offer(_ presets: [SessionPreset]) {
        offeredPresets = presets.filter { SessionPreset.v6Wire.contains($0) }
        allOfferedPresets = presets.count == offeredPresets.count ? nil : KnownPresets(wrappedValue: presets)
    }
}

extension BoothSnapshot.Now {
    /// The Session's Preset, so a v6 phone decodes it: a newer one goes in `newPreset` and its stand-in
    /// in `preset`.
    mutating func setPreset(_ preset: SessionPreset?) {
        guard let preset, !SessionPreset.v6Wire.contains(preset) else {
            self.preset = preset
            newPreset = nil
            return
        }
        self.preset = preset.v6StandIn
        newPreset = preset
    }
}

extension RemoteWire {
    /// A Start Session this build can't read because it names a Preset it doesn't know (a newer
    /// Remote's): its request id and the Preset's raw value, so the booth can refuse it
    /// (`RemoteRefusal.unknownPreset`) instead of leaving the Remote without an answer. Nil for
    /// anything else, including a message from another protocol version.
    static func unknownPresetStart(in data: Data) -> (requestID: UUID, preset: String)? {
        // The synthesized shape: {"v":7,"body":{"command":{"_0":{"id":…,"command":{"startSession":{"_0":"…"}}}}}}
        struct Start: Decodable { var _0: String }
        struct Command: Decodable { var startSession: Start }
        struct Request: Decodable { var id: UUID; var command: Command }
        struct Wrapped: Decodable { var _0: Request }
        struct Body: Decodable { var command: Wrapped }
        guard let envelope = try? JSONDecoder().decode(RemoteEnvelope<BodyBox<Body>>.self, from: data),
              envelope.v == RemoteProtocol.version else { return nil }
        let request = envelope.body.value.command._0
        guard SessionPreset(rawValue: request.command.startSession._0) == nil else { return nil }
        return (request.id, request.command.startSession._0)
    }

    /// Lets `RemoteEnvelope` (which needs `Codable`) carry a decode-only body.
    private struct BodyBox<Value: Decodable>: Codable {
        var value: Value
        init(from decoder: Decoder) throws { value = try Value(from: decoder) }
        func encode(to encoder: Encoder) throws {}
    }
}
