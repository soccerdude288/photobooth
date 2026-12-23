import CoreGraphics

/// Where the part of a Shot that the Composite keeps lands on the live preview (the frame mask).
///
/// The renderer aspect-fills the Shot into the slot's photo rect (centred crop). The preview is not the
/// Shot: it aspect-fills a picture of its own, and the Shot sits inside that picture (`PreviewFraming`).
/// So the kept region is: the slot's shape, as large as fits in the Shot, centred; then the Shot placed in
/// the picture; then the picture placed in the view.
enum KeptRegion {
    /// The photo rect of the largest slot that shows Shot `shotNumber` (1-based), in canvas pixels.
    /// The photo rect excludes a border such as a Polaroid's bottom band. Nil when no slot shows it.
    static func slotPhotoSize(layout: Layout, shotNumber: Int) -> CGSize? {
        guard shotNumber >= 1 else { return nil }
        let geometry = LayoutGeometry(layout: layout)
        var best: CGSize?
        for (index, slot) in layout.slots.enumerated() where slot.shot == shotNumber - 1 {
            let size = geometry.photoRects[index].size
            guard size.width > 0, size.height > 0 else { continue }
            if let current = best, current.width * current.height >= size.width * size.height { continue }
            best = size
        }
        return best
    }

    /// The kept rect in view coordinates, or nil when there is nothing to show: no slot for the Shot, or
    /// the kept region already covers the whole view.
    static func rect(layout: Layout, shotNumber: Int, framing: PreviewFraming, viewSize: CGSize) -> CGRect? {
        guard let slot = slotPhotoSize(layout: layout, shotNumber: shotNumber) else { return nil }
        return rect(slotAspect: slot.width / slot.height, framing: framing, viewSize: viewSize)
    }

    /// `rect(layout:shotNumber:framing:viewSize:)` for a slot of `slotAspect` (width over height).
    static func rect(slotAspect: CGFloat, framing: PreviewFraming, viewSize: CGSize) -> CGRect? {
        guard viewSize.width > 0, viewSize.height > 0, slotAspect > 0,
              framing.contentAspect > 0, framing.shotAspect > 0 else { return nil }
        let view = CGRect(origin: .zero, size: viewSize)
        // The picture, aspect-filling the view.
        let picture = centred(fill(framing.contentAspect, in: viewSize), in: view)
        // The Shot inside the picture.
        let shotSize = framing.shotPlacement == .fit ? fit(framing.shotAspect, in: picture.size)
                                                     : fill(framing.shotAspect, in: picture.size)
        let shot = centred(shotSize, in: picture)
        // What the slot keeps of the Shot: the slot's shape, as large as fits.
        var kept = centred(fit(slotAspect, in: shot.size), in: shot)
        if framing.isMirrored { kept.origin.x = viewSize.width - kept.maxX }
        let visible = kept.intersection(view)
        guard !visible.isNull, visible.width > 0.5, visible.height > 0.5 else { return nil }
        // Covering the view (within a point) leaves nothing to grey.
        let slack: CGFloat = 1
        if visible.minX <= slack, visible.minY <= slack,
           visible.maxX >= viewSize.width - slack, visible.maxY >= viewSize.height - slack { return nil }
        return visible
    }

    /// The largest size of `aspect` that fits inside `box`.
    static func fit(_ aspect: CGFloat, in box: CGSize) -> CGSize {
        aspect > box.width / box.height ? CGSize(width: box.width, height: box.width / aspect)
                                        : CGSize(width: box.height * aspect, height: box.height)
    }

    /// The smallest size of `aspect` that covers `box`.
    static func fill(_ aspect: CGFloat, in box: CGSize) -> CGSize {
        aspect > box.width / box.height ? CGSize(width: box.height * aspect, height: box.height)
                                        : CGSize(width: box.width, height: box.width / aspect)
    }

    private static func centred(_ size: CGSize, in rect: CGRect) -> CGRect {
        CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }
}

/// Which Shot the frame mask frames on a guest screen. Only the Photo Session's Countdown and Shot
/// moment have one: the GIF countdown, Guestbook and the rest never do.
enum FrameMaskRules {
    static func shotNumber(on screen: GuestScreen) -> Int? {
        switch screen {
        case .countdown(let shot, _), .shotMoment(let shot): return shot
        default: return nil
        }
    }
}
