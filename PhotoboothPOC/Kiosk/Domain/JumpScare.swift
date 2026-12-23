import Foundation

/// How often an Event's Photo Sessions end in a jump scare: a scary face and a
/// sting just before the last Shot, so the photo catches the reaction. Off for every Event unless the
/// Operator picks otherwise; GIF and Guestbook Sessions never scare.
enum JumpScare: String, Codable, CaseIterable, Hashable, Sendable {
    case off
    /// Only when the Operator arms it from the Remote ("Scare the next one").
    case remoteOnly
    case oneIn12
    case oneIn8
    case oneIn4

    /// One in how many Photo Sessions scares unarmed; nil for never.
    var oneIn: Int? {
        switch self {
        case .off, .remoteOnly: return nil
        case .oneIn12: return 12
        case .oneIn8: return 8
        case .oneIn4: return 4
        }
    }

    /// Event setup's picker.
    var displayName: String {
        switch self {
        case .off: return "Off"
        case .remoteOnly: return "Remote only"
        case .oneIn12: return "1 in 12"
        case .oneIn8: return "1 in 8"
        case .oneIn4: return "1 in 4"
        }
    }

    /// Whether a Photo Session starting now scares. Armed always scares unless the setting is Off;
    /// Remote only never scares unarmed. The roll is taken only when it matters, so a seed gives the
    /// same run of Sessions.
    static func decide(_ setting: JumpScare, armed: Bool, using generator: inout some RandomNumberGenerator) -> Bool {
        guard setting != .off else { return false }
        if armed { return true }
        guard let oneIn = setting.oneIn else { return false }
        return Int.random(in: 0..<oneIn, using: &generator) == 0
    }
}
