import UIKit

// Read-only conveniences for the Photo Session screens. No state, no behaviour change.

extension SessionFlow {
    /// The downscaled image of the Shot being counted down or just taken, once it has downloaded.
    ///
    /// Shots are pipelined: the shutter fires as Shot moment `n` appears and Shot `n` usually
    /// arrives during the next countdown, so during Shot moment this is normally nil (and
    /// `lastShotImage` is still the *previous* Shot). Nil when no Shot is current.
    var currentShotImage: UIImage? {
        guard currentShot >= 1, shotThumbnails.count >= currentShot else { return nil }
        return shotThumbnails[currentShot - 1]
    }
}
