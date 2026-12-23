import Combine
import Observation
import UIKit

/// What the preview view draws, and nothing else. Observing `HDMICapture` and
/// `CameraController` directly re-ran the view on every `log` line, `status`, `isCapturing`,
/// `lastPhoto` and `shutterPressedAt`, busiest during a Shot. This republishes only the Capture
/// Card's name and session generation and the USB live-view frame. Neither POC type is modified.
///
/// USB live-view frames come from `CameraController` already wrapped by `UIImage(data:)`, which only
/// reads the JPEG's header: the pixels would be decoded when the frame is first drawn, on the main
/// thread. Each frame is decoded here first, off the main actor (`byPreparingForDisplay()`), and
/// only the newest is published, so a slow decode never puts an older frame back on screen.
@Observable
@MainActor
final class PreviewFeed {
    /// The Capture Card's name while it has a signal.
    private(set) var cardName: String?
    /// Bumped after each Capture Card session (re)configuration.
    private(set) var sessionGeneration = 0
    /// The newest USB live-view frame, decoded for display.
    private(set) var liveView: UIImage?

    var isCardConnected: Bool { cardName != nil }

    @ObservationIgnored private let prepare: @Sendable (UIImage) async -> UIImage?
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    /// The newest frame not yet decoded, and whether a decode is running.
    @ObservationIgnored private var pending: UIImage?
    @ObservationIgnored private var isPreparing = false
    /// Bumped when the live view goes away, so a decode that finishes after that is dropped.
    @ObservationIgnored private var epoch = 0

    /// - Parameter prepare: Decodes a frame for display off the main actor; nil keeps it as it is.
    init(cardName: some Publisher<String?, Never>,
         sessionGeneration: some Publisher<Int, Never>,
         liveView: some Publisher<UIImage?, Never>,
         prepare: @escaping @Sendable (UIImage) async -> UIImage? = { await $0.byPreparingForDisplay() }) {
        self.prepare = prepare
        // `@Published` sends from the owner's main-actor setter.
        cardName.removeDuplicates().sink { [weak self] name in
            MainActor.assumeIsolated { self?.cardName = name }
        }.store(in: &cancellables)
        sessionGeneration.removeDuplicates().sink { [weak self] generation in
            MainActor.assumeIsolated { self?.sessionGeneration = generation }
        }.store(in: &cancellables)
        liveView.sink { [weak self] image in
            MainActor.assumeIsolated { self?.receive(image) }
        }.store(in: &cancellables)
    }

    convenience init(hdmi: HDMICapture, camera: CameraController) {
        self.init(cardName: hdmi.$deviceName, sessionGeneration: hdmi.$sessionGeneration, liveView: camera.$liveView)
    }

    private func receive(_ image: UIImage?) {
        guard let image else {
            epoch += 1
            pending = nil
            if liveView != nil { liveView = nil }
            return
        }
        // Frames that arrive while one is decoding replace each other; only the newest is decoded next.
        pending = image
        guard !isPreparing else { return }
        isPreparing = true
        Task { await drain() }
    }

    private func drain() async {
        while let next = pending {
            pending = nil
            let started = epoch
            let signpost = PreviewSignposts.beginLiveViewFrame()
            let prepared = await prepare(next) ?? next
            PreviewSignposts.end(signpost)
            if epoch == started { liveView = prepared }
        }
        isPreparing = false
    }
}
