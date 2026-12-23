import SwiftUI
import UIKit

/// The collage full screen at print resolution (`CollageBuilderModel.renderFullSize`): pinch to zoom,
/// drag to pan, double-tap for 1:1. The current preview shows under a spinner while it renders. The
/// render lives in this view only, in memory: a Protected Event's collage never reaches disk here,
/// and locking the Event closes the view and drops it.
struct FullSizePreviewView: View {
    @Environment(EventStore.self) private var store
    @Environment(KioskRouter.self) private var router
    @Environment(\.displayScale) private var displayScale

    let model: CollageBuilderModel
    /// The preview shown while the full render is made.
    let placeholder: UIImage?
    let close: () -> Void

    @State private var full: UIImage?

    private var locked: Bool { store.vaultState != .unprotected && !store.isUnlockedAtBooth }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if locked {
                EmptyView()
            } else if let full {
                ZoomableImage(image: full, screenScale: displayScale,
                              activity: { router.noteActivity() }, dismiss: close)
                    .ignoresSafeArea()
            } else {
                ZStack {
                    if let placeholder {
                        Image(uiImage: placeholder).resizable().interpolation(.high).scaledToFit().padding(16)
                    }
                    ProgressView().controlSize(.large).tint(.white)
                        .accessibilityIdentifier("fullSizeRendering")
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                router.noteActivity()
                close()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 34))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.55))
                    .padding(16)
            }
            .accessibilityLabel("Close")
            .accessibilityIdentifier("closeFullSize")
        }
        .gesture(TouchActivity { router.noteActivity() })
        .task {
            guard !locked else { return }
            full = await model.renderFullSize()
            if full == nil { close() }
        }
        .onChange(of: locked) { _, nowLocked in
            guard nowLocked else { return }
            full = nil
            close()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.CollageFullSize")
    }
}

/// An image in a `UIScrollView`, for pinch, pan and double-tap that behave like Photos. The image is
/// laid out at one point per `screenScale` pixels, so a zoom of 1 is 1:1 (a pixel of the image on a
/// pixel of the screen). It opens fitted to the screen; a double-tap goes to 1:1, or to twice the
/// fit when the screen is already bigger than the image, and back.
private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let screenScale: CGFloat
    let activity: () -> Void
    /// Pulled down while fitted to the screen.
    let dismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ImageScrollView {
        let view = ImageScrollView()
        view.delegate = context.coordinator
        context.coordinator.view = view
        view.panGestureRecognizer.addTarget(context.coordinator, action: #selector(Coordinator.pan(_:)))
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(doubleTap)
        view.isAccessibilityElement = true
        view.accessibilityTraits = .image
        view.accessibilityLabel = "Collage at full size"
        view.accessibilityIdentifier = "fullSizePreview"
        view.accessibilityValue = "Fit"
        return view
    }

    func updateUIView(_ view: ImageScrollView, context: Context) {
        context.coordinator.parent = self
        view.show(image, screenScale: screenScale)
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ZoomableImage?
        weak var view: ImageScrollView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { view?.imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            view?.centerContent()
            parent?.activity()
            publishZoom()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) { parent?.activity() }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { publishZoom() }

        private func publishZoom() {
            guard let view else { return }
            view.accessibilityValue = view.isFitted ? "Fit" : "\(Int((view.zoomScale * 100).rounded()))%"
        }

        @objc func doubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let view else { return }
            parent?.activity()
            if view.isFitted {
                let target = view.closeUpScale
                let point = recognizer.location(in: view.imageView)
                let size = CGSize(width: view.bounds.width / target, height: view.bounds.height / target)
                view.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                     width: size.width, height: size.height), animated: true)
            } else {
                view.setZoomScale(view.minimumZoomScale, animated: true)
            }
        }

        /// A pull down from the fitted image closes the view.
        @objc func pan(_ recognizer: UIPanGestureRecognizer) {
            guard recognizer.state == .ended, let view, view.isFitted else { return }
            let pulled = recognizer.translation(in: view).y
            let flung = recognizer.velocity(in: view).y
            if pulled > 140 || (pulled > 40 && flung > 900) { parent?.dismiss() }
        }
    }
}

final class ImageScrollView: UIScrollView {
    let imageView = UIImageView()
    private var shown: UIImage?
    private var laidOutFor = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        // Pans even when the image fits, so a pull down can close the view.
        alwaysBounceVertical = true
        alwaysBounceHorizontal = true
        contentInsetAdjustmentBehavior = .never
        bouncesZoom = true
        imageView.contentMode = .scaleToFill
        addSubview(imageView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// At the zoom that fits the whole image on screen.
    var isFitted: Bool { zoomScale <= minimumZoomScale + 0.001 }

    /// The zoom a double-tap goes to: 1:1, or twice the fit when that is already bigger than 1:1.
    var closeUpScale: CGFloat { max(1, minimumZoomScale * 2) }

    func show(_ image: UIImage, screenScale: CGFloat) {
        guard shown !== image else { return }
        shown = image
        imageView.image = image
        // Points at one pixel per screen pixel, whatever scale the image was drawn at.
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let size = CGSize(width: pixels.width / screenScale, height: pixels.height / screenScale)
        zoomScale = 1
        imageView.frame = CGRect(origin: .zero, size: size)
        contentSize = size
        laidOutFor = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != laidOutFor, bounds.width > 0, bounds.height > 0, imageView.bounds.width > 0 {
            let wasFitted = laidOutFor == .zero || isFitted
            laidOutFor = bounds.size
            let content = imageView.bounds.size
            let fit = min(bounds.width / content.width, bounds.height / content.height)
            minimumZoomScale = fit
            maximumZoomScale = max(4, fit * 4)
            if wasFitted {
                zoomScale = fit
                centerContent()
                contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
            }
        }
        centerContent()
    }

    /// Keeps an image smaller than the screen in the middle of it.
    func centerContent() {
        let size = imageView.frame.size
        let x = max(0, (bounds.width - size.width) / 2)
        let y = max(0, (bounds.height - size.height) / 2)
        contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }
}
