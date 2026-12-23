import Combine
import Observation
import SwiftUI

/// The real preview: the Capture Card's HDMI feed through the POC's `HDMICapture` and
/// `HDMIPreview` (which mirrors it), falling back to the Main Camera's USB live view
/// (`CameraController.liveView`, mirrored here). Neither POC type is modified.
///
/// While the HDMI feed is up it pauses USB live-view polling, as the POC screen does.
@Observable
@MainActor
final class HDMIPreviewSource: PreviewSource, SharedPreviewOwner {
    private(set) var activeSource: PreviewSourceKind = .none
    private(set) var isCaptureCardConnected = false

    @ObservationIgnored let hdmi: HDMICapture
    @ObservationIgnored let camera: CameraController
    /// Only what the preview view draws, so it doesn't re-render on every camera publish.
    @ObservationIgnored let feed: PreviewFeed
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()

    init(hdmi: HDMICapture, camera: CameraController) {
        self.hdmi = hdmi
        self.camera = camera
        self.feed = PreviewFeed(hdmi: hdmi, camera: camera)
        hdmi.$deviceName
            .combineLatest(camera.$liveView.map { $0 != nil }.removeDuplicates())
            .sink { [weak self] cardName, hasLiveView in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isCaptureCardConnected = cardName != nil
                    self.activeSource = cardName != nil ? .captureCard : (hasLiveView ? .usbLiveView : .none)
                    self.camera.liveViewPaused = cardName != nil && !LaunchOptions.keepUSBLiveView
                }
            }
            .store(in: &cancellables)
    }

    /// The Capture Card's 16:9 frame, or the USB live view's 3:2 (fixed, so reading it never
    /// re-renders a screen on a live-view frame).
    var framing: PreviewFraming? {
        switch activeSource {
        case .captureCard: return .captureCard
        case .usbLiveView: return .usbLiveView
        case .fallbackCamera: return .frontCamera
        case .none: return nil
        }
    }

    /// The one preview view, shared by every screen (`SharedPreviewOwner`): bound to the session
    /// once, and again only after the session is rebuilt.
    @ObservationIgnored private var cachedView: HDMIPreview.PreviewView?
    @ObservationIgnored private var boundGeneration = -1
    /// Preview containers currently in a window, oldest first.
    @ObservationIgnored var liveContainers: [WeakContainer] = []

    /// The shared preview view, bound to the session (re-bound only after a reconfiguration).
    func sharedPreviewView() -> UIView {
        let view: HDMIPreview.PreviewView
        if let cachedView {
            view = cachedView
        } else {
            view = HDMIPreview.PreviewView()
            view.previewLayer.videoGravity = .resizeAspect
            view.backgroundColor = .black
            view.log = { [weak hdmi] in hdmi?.log($0) }
            cachedView = view
        }
        if boundGeneration != hdmi.sessionGeneration {
            view.previewLayer.session = hdmi.session
            boundGeneration = hdmi.sessionGeneration
            view.keepUpright()
        }
        return view
    }

    func makeView() -> AnyView { AnyView(HDMIPreviewSourceView(feed: feed, source: self)) }
}

/// Owns one preview view that every screen shows in turn. A new `AVCaptureVideoPreviewLayer`
/// attached to a running session reconfigures it, stalling its preview (and any recording or
/// photo in progress), so owners bind one layer and `SharedPreviewHost` re-parents its view.
@MainActor
protocol SharedPreviewOwner: AnyObject {
    /// The one view, created on first use.
    func sharedPreviewView() -> UIView
    /// Preview containers currently in a window, oldest first.
    var liveContainers: [WeakContainer] { get set }
}

/// Hosts the shared preview view. Screens come and go in whatever order SwiftUI likes (the new
/// screen's container can appear before the old one leaves, and either can be updated last), so
/// ownership follows the window: the most recent container on screen holds the view, and when it
/// leaves the window the view goes back to the newest container still on screen.
struct SharedPreviewHost: UIViewRepresentable {
    let owner: any SharedPreviewOwner
    /// Read so SwiftUI calls `updateUIView` when the session is reconfigured.
    var generation = 0

    func makeUIView(context: Context) -> PreviewContainer { PreviewContainer(owner: owner) }

    func updateUIView(_ container: PreviewContainer, context: Context) {
        // Re-binds the layer after a session reconfiguration; never moves the view.
        _ = owner.sharedPreviewView()
    }
}

@MainActor
final class PreviewContainer: UIView {
    private let owner: any SharedPreviewOwner

    init(owner: any SharedPreviewOwner) {
        self.owner = owner
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            owner.containerAppeared(self)
        } else {
            owner.containerDisappeared(self)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for view in subviews { view.frame = bounds }
    }

    func adopt(_ view: UIView) {
        guard view.superview !== self else { return }
        view.removeFromSuperview()
        view.frame = bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(view)
    }
}

extension SharedPreviewOwner {
    /// The newest on-screen container takes the shared view.
    func containerAppeared(_ container: PreviewContainer) {
        liveContainers.removeAll { $0.value == nil || $0.value === container }
        liveContainers.append(WeakContainer(value: container))
        container.adopt(sharedPreviewView())
    }

    /// A container left the screen: hand the view to the newest container still on screen.
    func containerDisappeared(_ container: PreviewContainer) {
        liveContainers.removeAll { $0.value == nil || $0.value === container || $0.value?.window == nil }
        if let newest = liveContainers.last?.value {
            newest.adopt(sharedPreviewView())
        }
    }
}

struct WeakContainer {
    weak var value: PreviewContainer?
}

/// Reads only `PreviewFeed`, so the body runs when the source, the session generation or (on USB
/// live view) the frame changes, and not for the camera's log, status or Shots.
private struct HDMIPreviewSourceView: View {
    let feed: PreviewFeed
    let source: HDMIPreviewSource

    var body: some View {
        let _ = PreviewSignposts.previewUpdated()
        ZStack {
            Color.black
            if feed.isCardConnected {
                // HDMIPreview letterboxes (resizeAspect); give it a 16:9 frame that fills the screen.
                SharedPreviewHost(owner: source, generation: feed.sessionGeneration)
                    .aspectRatio(16.0 / 9.0, contentMode: .fill)
            } else if let image = feed.liveView {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .scaleEffect(x: -1, y: 1) // mirrored like a selfie camera; Shots are not
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}
