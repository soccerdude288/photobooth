import Testing
@testable import PhotoboothPOC

/// Playback's "Tap for sound" hint.
struct PlaybackSoundHintTests {
    @Test func showsWhileAMutedPlaybackIsStillMuted() {
        #expect(PlaybackSoundHint.shows(eventMuted: true, playerMuted: true, expired: false))
    }

    @Test func hidesOnceTheGuestUnmutes() {
        #expect(!PlaybackSoundHint.shows(eventMuted: true, playerMuted: false, expired: false))
    }

    @Test func hidesAfterAFewSeconds() {
        #expect(!PlaybackSoundHint.shows(eventMuted: true, playerMuted: true, expired: true))
    }

    /// The Event plays sound: no hint, even if the guest mutes it.
    @Test func neverShowsWhenTheEventPlaysSound() {
        #expect(!PlaybackSoundHint.shows(eventMuted: false, playerMuted: false, expired: false))
        #expect(!PlaybackSoundHint.shows(eventMuted: false, playerMuted: true, expired: false))
    }
}
