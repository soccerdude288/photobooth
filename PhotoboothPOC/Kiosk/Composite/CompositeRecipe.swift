import UIKit

/// Everything a Composite is drawn from besides its Shots: the Layout and what the Event puts on it
/// (Overlay, footer caption, host logo, the Layout's own images). Read it from the Event on the main
/// actor, then `render` anywhere.
///
/// Every Composite goes through here, so one looks the same however it was made: `SessionFlow` for a
/// Photo Session, `CollageBuilder` for a collage from Original Shots, and a Composite re-rendered in
/// another Layout. Which Overlay to pass is the caller's choice; `overlayFits` is the rule for a
/// Layout other than the Event's Collage Layout.
struct CompositeRecipe: @unchecked Sendable {
    let layout: Layout
    /// Drawn over everything. It stands in for the Event's name, date and logo.
    let overlay: UIImage?
    let caption: FooterCaption
    let images: LayoutImages
    /// The host's logo as the corner over the photo draws it (`LogoPlace.corner`), when there is no Overlay.
    let logo: UIImage?
    /// The host's logo as a designed template's paper panel draws it (`LogoPlace.paper`).
    let paperLogo: UIImage?
    /// The corner variant's backing: anything but `.none` is baked into `logo` (`CompositeRenderer.render`).
    let logoBacking: LogoTreatment.Backing
    /// The Event's smart crop: off, every Shot is centre-cropped even when it has a focus.
    let smartCrop: Bool
    /// The Event's "one strip in black & white": a Layout the printer cuts into two strips gets the
    /// photos in its right-hand strip in black and white; the strip's artwork, text, stickers, logo and
    /// Overlay keep their colour. Other Layouts ignore it.
    let oneStripBlackAndWhite: Bool
    /// Minimal SnapSpot S viewfinder mark on designed prints when no host logo is set.
    let showBrandWatermark: Bool

    static let jpegQuality: CGFloat = 0.92

    /// `paperLogo` nil uses `logo` on the paper panel too.
    init(layout: Layout, overlay: UIImage?, caption: FooterCaption, images: LayoutImages, logo: UIImage?,
         paperLogo: UIImage? = nil, logoBacking: LogoTreatment.Backing = .none, smartCrop: Bool = true,
         oneStripBlackAndWhite: Bool = false, showBrandWatermark: Bool = false) {
        self.layout = layout
        self.overlay = overlay
        self.caption = caption
        self.images = images
        self.logo = logo
        self.paperLogo = paperLogo ?? logo
        self.logoBacking = logoBacking
        self.smartCrop = smartCrop
        self.oneStripBlackAndWhite = oneStripBlackAndWhite
        self.showBrandWatermark = showBrandWatermark
    }

    /// `layout` for `event` (the current Event of `store`), with `overlay` on top (nil leaves it
    /// off). The caption is the Event's name and today's date; the logo is the current Event's, each
    /// place in its own variant.
    @MainActor
    init(layout: Layout, overlay: UIImage?, event: Event, store: EventStore) {
        self.init(layout: layout, overlay: overlay, caption: FooterCaption(eventName: event.name),
                  images: store.layouts.images, logo: store.logoImage(for: .corner),
                  paperLogo: store.logoImage(for: .paper), logoBacking: store.logoBacking(for: .corner),
                  smartCrop: event.smartCrop, oneStripBlackAndWhite: event.oneStripBlackAndWhite,
                  showBrandWatermark: event.showBrandWatermark)
    }

    /// The Event's Overlay is a PNG exactly the size of its Collage Layout's canvas, so it goes on
    /// `layout` only when that is the same way up (portrait or landscape).
    static func overlayFits(_ layout: Layout, eventCollageLayout: Layout) -> Bool {
        layout.isPortrait == eventCollageLayout.isPortrait
    }

    /// `shots` in the Layout's slots by Shot index, each cropped to keep its focus (`focuses[i]`, by
    /// Shot index; a Shot without one, or every Shot with `smartCrop` off, is centre-cropped); `scale`
    /// below 1 makes a preview.
    func render(shots: [UIImage], focuses: [NormalisedRect?] = [], renderer: CompositeRenderer = CompositeRenderer(),
                scale: CGFloat = 1) -> UIImage {
        renderer.render(shots: shots, layout: layout, overlay: overlay, caption: caption, images: images, scale: scale,
                        logo: logo, paperLogo: paperLogo, logoBacking: logoBacking, focuses: smartCrop ? focuses : [],
                        showBrandWatermark: showBrandWatermark, blackAndWhiteRightStrip: blackAndWhiteStrip)
    }

    /// Whether the photos in this Composite's right-hand strip come out in black and white.
    var blackAndWhiteStrip: Bool { oneStripBlackAndWhite && layout.printsAsStrips }

    /// The full-size Composite and its JPEG, as saved and printed.
    func renderJPEG(shots: [UIImage], focuses: [NormalisedRect?] = [],
                    renderer: CompositeRenderer = CompositeRenderer()) -> (image: UIImage, jpeg: Data) {
        let image = render(shots: shots, focuses: focuses, renderer: renderer)
        return (image, image.jpegData(compressionQuality: Self.jpegQuality) ?? Data())
    }
}
