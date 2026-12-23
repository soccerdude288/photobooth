import AVFoundation
import SwiftUI

/// Playback: replays `flow.currentGuestbookMessage` in a card, muted unless
/// the Event turns sound on (`flow.playbackMuted`), and calls `flow.finishPlayback()` when the
/// video ends. The flow also moves on by itself after the message's length, so a missing file
/// (the fake recorder writes none) or a stalled player can't hold the screen.
struct PlaybackScreen: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(AppEnvironment.self) private var env
    @Environment(\.guestMetrics) private var m

    @State private var player = PlaybackModel()
    /// The "Tap for sound" hint has had its few seconds.
    @State private var soundHintExpired = false

    var body: some View {
        Group {
            if m.isPortrait {
                VStack(spacing: m.pick(34, compact: 20)) {
                    title
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                    GeometryReader { proxy in
                        let size = DisplayImage.fitSize(of: player.videoSize ?? CGSize(width: 780, height: 438), in: proxy.size, scale: 1)
                        card(width: size.width, height: size.height)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    savedLine
                    PortraitPrimaryButton(title: "Done", symbol: "checkmark", identifier: "continueButton") { flow.finishPlayback() }
                        .frame(maxWidth: m.pick(680, compact: .infinity))
                }
                .padding(m.insets)
            } else if m.isCompact {
                // A phone is too short for title, card and Done stacked: the message on the
                // left, the title, saved line and Done beside it.
                let cardWidth = min(m.content.width * 0.6, m.content.height * 780 / 438)
                HStack(spacing: 28) {
                    card(width: cardWidth, height: cardWidth * 438 / 780)
                    VStack(alignment: .leading, spacing: 18) {
                        title
                        savedLine
                        GuestDoneButton { flow.finishPlayback() }
                    }
                    .frame(width: m.content.width * 0.34, alignment: .leading)
                }
                .padding(m.insets)
            } else {
                VStack(spacing: 18) {
                    title
                    card(width: 780, height: 438)
                    savedLine
                        .padding(.horizontal, 40)
                    GuestDoneButton { flow.finishPlayback() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { theme.ground.ignoresSafeArea(); ThemeAtmosphere() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.Playback")
        .task {
            guard let message = flow.currentGuestbookMessage else { return }
            await player.play(message, muted: flow.playbackMuted) { flow.finishPlayback() }
        }
        .task {
            // Pinned previews keep the hint for screenshots.
            guard !flow.isPinned else { return }
            try? await Task.sleep(for: PlaybackSoundHint.duration)
            soundHintExpired = true
        }
        .onDisappear { player.stop() }
    }

    private var title: some View {
        Text("Here's your message")
            .font(theme.display(72))
            .tracking(m.scaled(-0.7))
            .foregroundStyle(.white)
    }

    private var savedLine: some View {
        HStack(alignment: m.pick(.center, compact: .firstTextBaseline), spacing: m.scaled(14)) {
            Image(systemName: "checkmark.circle.fill")
                .font(theme.symbol(40, weight: .regular))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.black, Color(uiColor: .systemGreen))
            Text("Your message is saved, sound and all")
                .lineLimit(m.pick(1, compact: 3))
                .minimumScaleFactor(0.6)
        }
        .font(theme.symbol(38, weight: .semibold))
        .foregroundStyle(.white.opacity(0.78))
    }

    private func card(width: CGFloat, height: CGFloat) -> some View {
        let radius = m.scaled(34)
        return ZStack {
            if player.hasVideo {
                PlayerLayerView(player: player.player)
            } else {
                Color(white: 0.1)
                Image(systemName: "video.fill")
                    .font(theme.symbol(80, weight: .regular))
                    .foregroundStyle(.white.opacity(0.25))
            }
        }
        .frame(width: width, height: height)
        .overlay(alignment: .bottom) { controls }
        .overlay(alignment: .bottomTrailing) {
            if PlaybackSoundHint.shows(eventMuted: flow.playbackMuted, playerMuted: player.isMuted, expired: soundHintExpired) {
                soundHint.transition(.opacity)
            }
        }
        .animation(.easeOut(duration: BoothMotion.fast), value: player.isMuted)
        .animation(.easeOut(duration: BoothMotion.base), value: soundHintExpired)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .overlay { RoundedRectangle(cornerRadius: radius).stroke(theme.accent.opacity(0.55), lineWidth: m.pick(2, compact: 1.5)) }
        .shadow(color: .black.opacity(0.7), radius: m.scaled(40), y: m.scaled(30))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playbackCard")
    }

    /// The controls bar's height; the mute button stays a 44 pt target on a phone.
    private var bar: CGFloat { m.pick(64, compact: 44) }
    private var barPadding: CGFloat { m.pick(20, compact: 10) }
    private var barInset: CGFloat { m.pick(24, compact: 12) }

    /// Just above the mute button (the bar's trailing end), pointing down at it.
    private var soundHint: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Label("Tap for sound", systemImage: "speaker.wave.2.fill")
                .font(theme.body(.caption, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(theme.accentInk)
                .padding(.horizontal, m.pick(20, compact: 12))
                .frame(height: m.pick(52, compact: 30))
                .background(theme.accent, in: .capsule)
            Image(systemName: "arrowtriangle.down.fill")
                .font(.system(size: m.pick(16, compact: 10)))
                .foregroundStyle(theme.accent)
                .offset(y: -m.pick(4, compact: 3))
                .frame(width: bar)
        }
        .padding(.trailing, barPadding + barInset)
        .padding(.bottom, barPadding + bar)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("tapForSound")
    }

    private var controls: some View {
        HStack(spacing: m.scaled(20)) {
            Image(systemName: "play.fill").font(theme.symbol(22, weight: .regular))
            PhotoProgressBar(fraction: player.fraction, height: m.pick(6, compact: 4), trackOpacity: 0, fill: .white)
                .background(.white.opacity(0.3), in: .capsule)
            Text(RecordingScreen.clock(Int(player.seconds)))
                .font(theme.symbol(20, weight: .semibold))
                .monospacedDigit()
            // The Event sets the starting state; guests can turn the sound on or off.
            Button { player.toggleMuted() } label: {
                Image(systemName: player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(theme.symbol(26, weight: .regular))
                    .frame(width: bar, height: bar)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isMuted ? "Sound off" : "Sound on")
            .accessibilityIdentifier("playbackMuteButton")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, barInset)
        .frame(height: bar)
        .glassEffect(.regular, in: .capsule)
        .padding(barPadding)
    }
}

/// When Playback shows "Tap for sound": the Event starts it muted, the guest hasn't turned the
/// sound on yet, and the hint hasn't had its few seconds.
enum PlaybackSoundHint {
    static let duration: Duration = .seconds(4)

    static func shows(eventMuted: Bool, playerMuted: Bool, expired: Bool) -> Bool {
        eventMuted && playerMuted && !expired
    }
}

/// Drives one `AVPlayer` for the Playback card.
@Observable
@MainActor
final class PlaybackModel {
    let player = AVPlayer()
    private(set) var hasVideo = false
    /// The message's upright size, known once it loads: portrait from an upright phone's front camera.
    private(set) var videoSize: CGSize?
    private(set) var seconds: Double = 0
    private(set) var fraction: Double = 0
    private(set) var isMuted = true

    func toggleMuted() {
        isMuted.toggle()
        player.isMuted = isMuted
        if !isMuted { AudioRoute.useSpeaker() }
    }

    @ObservationIgnored private var timeObserver: Any?

    /// Plays `message` from the start; returns when it ends or the task is cancelled. A missing
    /// or unplayable file just returns after nothing (the flow's own timer moves on).
    func play(_ message: GuestbookMessage, muted: Bool, onEnd: @MainActor () -> Void) async {
        // The mute button shows the Event's starting state even when there's nothing to play.
        isMuted = muted
        player.isMuted = muted
        guard FileManager.default.fileExists(atPath: message.fileURL.path) else { return }
        let item = AVPlayerItem(url: message.fileURL)
        if !muted { AudioRoute.useSpeaker() }
        player.replaceCurrentItem(with: item)
        hasVideo = true
        let total = max(message.duration, 0.1)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                self?.seconds = max(0, time.seconds)
                self?.fraction = min(1, max(0, time.seconds / total))
            }
        }
        player.play()
        Task { videoSize = await Self.uprightSize(of: item.asset) }
        for await _ in NotificationCenter.default.notifications(named: .AVPlayerItemDidPlayToEndTime, object: item) {
            fraction = 1
            onEnd()
            return
        }
    }

    private static func uprightSize(of asset: AVAsset) async -> CGSize? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) else { return nil }
        let turned = CGRect(origin: .zero, size: size).applying(transform).size
        return CGSize(width: abs(turned.width), height: abs(turned.height))
    }

    func stop() {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player.replaceCurrentItem(with: nil)
    }
}

private struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    final class View: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }

    func makeUIView(context: Context) -> View {
        let view = View()
        let layer = view.layer as! AVPlayerLayer
        layer.player = player
        layer.videoGravity = .resizeAspectFill
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: View, context: Context) {}
}

/// The app's audio session is set up for recording (`.playAndRecord`, by the Capture Card code), so
/// make sure playback goes to the device's speaker rather than the quiet receiver route.
enum AudioRoute {
    @MainActor static func useSpeaker() {
        let session = AVAudioSession.sharedInstance()
        if session.category == .playAndRecord {
            try? session.setCategory(.playAndRecord, mode: session.mode,
                                     options: session.categoryOptions.union(.defaultToSpeaker))
            try? session.overrideOutputAudioPort(.speaker)
        } else {
            try? session.setCategory(.playback, mode: .moviePlayback)
        }
        try? session.setActive(true)
    }
}
