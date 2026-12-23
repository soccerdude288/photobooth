import AVFoundation

/// Whether a Guestbook Message's file has anything on its audio track.
enum MessageSound: Equatable, Sendable {
    /// The loudest sample, in dBFS.
    case heard(peakDecibels: Double)
    /// Digital silence (or near it) for the whole file: the microphone delivered nothing.
    case silent
    /// The file has no audio track at all.
    case noTrack
    /// Couldn't tell (unreadable file, a test's fake file).
    case unknown

    /// A message the guest will play back without sound.
    var isSilent: Bool { self == .silent || self == .noTrack }

    var logDescription: String {
        switch self {
        case .heard(let peak): String(format: "sound (peak %.0f dB)", peak)
        case .silent: "NO SOUND (silent audio track)"
        case .noTrack: "NO SOUND (no audio track)"
        case .unknown: "sound unknown"
        }
    }
}

/// The microphone side of Guestbook recording. On 2026-10-14 every Message
/// recorded digital silence: the shared audio session had lost the microphone between recordings and nothing
/// took it back (the log showed −120 dB throughout, and a Playback's `setActive(true)` brought sound back).
/// `HDMICapture` sets the session up once, when the Capture Card attaches, without mixing, so another app's
/// audio (music on the booth iPad) interrupts it. So every recording first claims the session again, mixing
/// with others, and every finished file is checked for sound.
struct GuestbookAudio: Sendable {
    /// Claims the audio session for recording just before it starts; returns a line for the log (nil: nothing done).
    var claim: @MainActor @Sendable () -> String?
    /// Reads a finished file's audio track.
    var check: @Sendable (URL) async -> MessageSound

    /// Tests and previews: leaves the audio session alone, and can't tell.
    static let none = GuestbookAudio(claim: { nil }, check: { _ in .unknown })

    static let live = GuestbookAudio(claim: { claimSession() }, check: { await soundOf($0) })

    /// Below this the microphone delivered nothing: a quiet room reads about −60 dB on the iPad's
    /// microphone, and a dead input is exact zeros (the capture log's −120 dB).
    static let silenceDecibels = -80.0

    /// `.playAndRecord` / `.videoRecording` as `HDMICapture` sets it, plus mixing with others so music playing
    /// on the iPad can't interrupt the microphone (and the booth doesn't stop the music), and the speaker for
    /// countdown sounds. The input is the iPad microphone unless `-preferHDMIAudio` (as `HDMICapture`).
    @MainActor
    static func claimSession() -> String {
        let session = AVAudioSession.sharedInstance()
        var problems: [String] = []
        do {
            try session.setCategory(.playAndRecord, mode: .videoRecording, options: [.mixWithOthers, .defaultToSpeaker])
        } catch { problems.append("category: \(error.localizedDescription)") }
        do { try session.setActive(true) } catch { problems.append("activate: \(error.localizedDescription)") }
        let inputs = session.availableInputs ?? []
        let preferHDMI = ProcessInfo.processInfo.arguments.contains("-preferHDMIAudio")
        let wanted = preferHDMI ? inputs.first { $0.portType == .usbAudio } : inputs.first { $0.portType == .builtInMic }
        if let wanted, session.preferredInput?.uid != wanted.uid {
            do { try session.setPreferredInput(wanted) } catch { problems.append("input: \(error.localizedDescription)") }
        }
        var line = "microphone claimed: \(sessionSummary(session))"
        if !problems.isEmpty { line += "; FAILED \(problems.joined(separator: ", "))" }
        return line
    }

    /// Category, options, the input actually in use and whether another app is playing.
    static func sessionSummary(_ session: AVAudioSession) -> String {
        let input = session.currentRoute.inputs.map { "\($0.portName) (\($0.portType.rawValue))" }.joined(separator: ", ")
        return "\(session.category.rawValue)/\(session.mode.rawValue) options \(session.categoryOptions.rawValue), "
            + "input \(input.isEmpty ? "none" : input), other audio playing \(session.isOtherAudioPlaying ? "yes" : "no")"
    }

    /// The peak of the file's first audio track, decoded to 16-bit PCM.
    static func soundOf(_ url: URL) async -> MessageSound {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return .unknown }
        guard let track = tracks.first else {
            // A file AVFoundation can't read reports no tracks of any kind.
            let video = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            return video.isEmpty ? .unknown : .noTrack
        }
        guard let reader = try? AVAssetReader(asset: asset) else { return .unknown }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { return .unknown }
        reader.add(output)
        guard reader.startReading() else { return .unknown }
        var peak: Int32 = 0
        var samples = 0
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                              dataPointerOut: &pointer) == kCMBlockBufferNoErr, let pointer else { continue }
            pointer.withMemoryRebound(to: Int16.self, capacity: length / 2) { values in
                for index in 0..<(length / 2) { peak = max(peak, abs(Int32(values[index]))) }
            }
            samples += length / 2
        }
        guard reader.status == .completed, samples > 0 else { return reader.status == .completed ? .silent : .unknown }
        let decibels = peak == 0 ? -120 : 20 * log10(Double(peak) / Double(Int16.max))
        return decibels < silenceDecibels ? .silent : .heard(peakDecibels: decibels)
    }
}

/// Logs what happens to the shared audio session (interruptions, route changes, media services resets), so a
/// silent Message can be traced to its cause in the booth's log. Nothing logged this before 2026-10-17.
@MainActor
final class AudioSessionLog {
    private var observers: [NSObjectProtocol] = []

    init(log: @escaping @MainActor (String) -> Void) {
        let center = NotificationCenter.default
        let names = [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification,
                     AVAudioSession.mediaServicesWereLostNotification, AVAudioSession.mediaServicesWereResetNotification]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                let line = Self.describe(note.name, userInfo: note.userInfo ?? [:])
                let summary = GuestbookAudio.sessionSummary(.sharedInstance())
                MainActor.assumeIsolated { log("audio session \(line); now \(summary)") }
            })
        }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    nonisolated static func describe(_ name: Notification.Name, userInfo: [AnyHashable: Any]) -> String {
        switch name {
        case AVAudioSession.interruptionNotification:
            let type = (userInfo[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            switch type {
            case .began:
                let reason = (userInfo[AVAudioSessionInterruptionReasonKey] as? UInt)
                    .flatMap(AVAudioSession.InterruptionReason.init).map { "\($0.rawValue)" } ?? "?"
                return "interrupted (reason \(reason))"
            case .ended:
                let resume = (userInfo[AVAudioSessionInterruptionOptionKey] as? UInt)
                    .map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
                return "interruption ended (should resume \(resume ? "yes" : "no"))"
            default: return "interruption (unknown type)"
            }
        case AVAudioSession.routeChangeNotification:
            let reason = (userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            return "route changed (\(reason.map(routeReason) ?? "?"))"
        case AVAudioSession.mediaServicesWereLostNotification: return "MEDIA SERVICES LOST"
        case AVAudioSession.mediaServicesWereResetNotification: return "MEDIA SERVICES RESET"
        default: return name.rawValue
        }
    }

    nonisolated private static func routeReason(_ reason: AVAudioSession.RouteChangeReason) -> String {
        switch reason {
        case .newDeviceAvailable: "new device"
        case .oldDeviceUnavailable: "device gone"
        case .categoryChange: "category change"
        case .override: "override"
        case .wakeFromSleep: "wake from sleep"
        case .noSuitableRouteForCategory: "no suitable route"
        case .routeConfigurationChange: "configuration change"
        default: "reason \(reason.rawValue)"
        }
    }
}
