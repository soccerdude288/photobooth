import Foundation
import Observation
import UIKit

/// The Remote's Live screen: asks the booth for one frame at a time, while the
/// screen is open, at the pace the booth sets. Nothing is kept: each frame replaces the last in memory.
@Observable
@MainActor
final class RemoteLiveModel {
    var feed: RemoteLiveFeed = .camera {
        didSet { if feed != oldValue { image = nil; message = nil } }
    }
    private(set) var image: UIImage?
    /// Why there's no picture ("Operator Mode is open at the booth"), or that the booth didn't answer.
    private(set) var message: String?
    /// Frames shown since the screen opened, for UI tests.
    private(set) var frameCount = 0
    private(set) var isTakingPhoto = false
    private(set) var outcome: (text: String, value: String)?

    @ObservationIgnored private let source: any RemoteGallerySource
    @ObservationIgnored private var loop: Task<Void, Never>?

    init(source: any RemoteGallerySource) {
        self.source = source
    }

    /// Starts asking for frames; call `stop()` when the screen goes away or the app goes to the background.
    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let delay = await self.fetchOne()
                try? await Task.sleep(for: .milliseconds(delay))
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    /// One frame; returns how long to wait before the next.
    func fetchOne() async -> Int {
        let feed = feed
        switch await source.request(.liveFrame(feed)) {
        case .liveFrame(let frame) where frame.feed == self.feed:
            if let jpeg = frame.jpeg, let picture = UIImage(data: jpeg) {
                image = picture
                message = nil
                frameCount += 1
            } else {
                image = nil
                message = frame.unavailable ?? "No picture right now"
            }
            return max(frame.nextAfterMilliseconds, 50)
        case .liveFrame:
            // The Operator switched feeds while it was on its way.
            return 0
        case nil:
            message = Task.isCancelled ? message : "No answer from the booth"
            return 1000
        default:
            message = "The booth can't send a live view. Update the app on both devices"
            return 5000
        }
    }

    func takePhoto() async {
        guard !isTakingPhoto else { return }
        isTakingPhoto = true
        defer { isTakingPhoto = false }
        let result = await source.send(.takePhoto)
        outcome = (RemoteDashboard.outcome(of: .takePhoto, result), RemoteDashboard.outcomeValue(result))
    }
}
