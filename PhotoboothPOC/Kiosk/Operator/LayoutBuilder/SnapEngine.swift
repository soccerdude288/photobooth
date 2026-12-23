import CoreGraphics

/// Alignment lines the builder shows while an element snaps to something.
struct SnapGuides: Equatable, Sendable {
    /// x positions of vertical guide lines, in canvas pixels.
    var xs: [CGFloat] = []
    /// y positions of horizontal guide lines.
    var ys: [CGFloat] = []

    var isEmpty: Bool { xs.isEmpty && ys.isEmpty }
}

enum ResizeCorner: CaseIterable, Sendable {
    case topLeft, topRight, bottomLeft, bottomRight

    var movesLeft: Bool { self == .topLeft || self == .bottomLeft }
    var movesTop: Bool { self == .topLeft || self == .topRight }
}

/// Snapping and clamping for dragging and resizing elements on a Layout canvas. Pure geometry in
/// canvas pixels, so it is unit-tested without any UI.
struct SnapEngine: Sendable {
    var canvas: CGSize
    /// Grid spacing in pixels (1800×1200 divides evenly: 36 × 24 cells).
    var grid: CGFloat = 50
    /// How close (canvas pixels) an edge must come to a line before it snaps.
    var threshold: CGFloat = 14
    var minSize: CGFloat = 120

    var safeArea: CGRect {
        CGRect(origin: .zero, size: canvas).insetBy(dx: LayoutPreset.safeAreaInset, dy: LayoutPreset.safeAreaInset)
    }

    // MARK: Candidates

    private func lines(horizontal: Bool, others: [CGRect]) -> [CGFloat] {
        let length = horizontal ? canvas.width : canvas.height
        var result: [CGFloat] = []
        var position: CGFloat = 0
        while position <= length {
            result.append(position)
            position += grid
        }
        let safe = safeArea
        result += horizontal ? [safe.minX, safe.maxX, canvas.width / 2] : [safe.minY, safe.maxY, canvas.height / 2]
        for other in others {
            result += horizontal ? [other.minX, other.midX, other.maxX] : [other.minY, other.midY, other.maxY]
        }
        return result
    }

    /// The smallest shift (within the threshold) that puts one of `values` on a candidate line.
    private func bestShift(of values: [CGFloat], to candidates: [CGFloat]) -> CGFloat? {
        var best: CGFloat?
        for value in values {
            for line in candidates where abs(line - value) <= threshold {
                if best == nil || abs(line - value) < abs(best!) { best = line - value }
            }
        }
        return best
    }

    private func matches(of values: [CGFloat], in candidates: [CGFloat]) -> [CGFloat] {
        var found: [CGFloat] = []
        for line in candidates where values.contains(where: { abs($0 - line) < 0.5 }) {
            if !found.contains(where: { abs($0 - line) < 0.5 }) { found.append(line) }
        }
        return found
    }

    /// Guide lines for the objects `rect` is aligned with; grid lines are not drawn as guides.
    private func guides(for rect: CGRect, others: [CGRect]) -> SnapGuides {
        let safe = safeArea
        let verticalCandidates = [safe.minX, safe.maxX, canvas.width / 2] + others.flatMap { [$0.minX, $0.midX, $0.maxX] }
        let horizontalCandidates = [safe.minY, safe.maxY, canvas.height / 2] + others.flatMap { [$0.minY, $0.midY, $0.maxY] }
        return SnapGuides(xs: matches(of: [rect.minX, rect.midX, rect.maxX], in: verticalCandidates),
                          ys: matches(of: [rect.minY, rect.midY, rect.maxY], in: horizontalCandidates))
    }

    // MARK: Clamping

    /// `rect` shrunk to at most the safe area and moved inside it.
    func clamped(_ rect: CGRect) -> CGRect {
        LayoutGeometry.clampedToSafeArea(rect, canvas: canvas)
    }

    // MARK: Moving

    func snapMove(_ original: CGRect, by translation: CGSize, others: [CGRect]) -> (rect: CGRect, guides: SnapGuides) {
        var rect = clamped(original.offsetBy(dx: translation.width, dy: translation.height))
        if let dx = bestShift(of: [rect.minX, rect.midX, rect.maxX], to: lines(horizontal: true, others: others)) {
            rect.origin.x += dx
        }
        if let dy = bestShift(of: [rect.minY, rect.midY, rect.maxY], to: lines(horizontal: false, others: others)) {
            rect.origin.y += dy
        }
        rect = clamped(rect)
        return (rect, guides(for: rect, others: others))
    }

    // MARK: Resizing

    /// Drags `corner` of `original` by `translation`, the opposite corner staying put.
    /// With `lockAspect` the width leads and the height follows.
    func snapResize(
        _ original: CGRect, corner: ResizeCorner, by translation: CGSize, lockAspect: Bool, others: [CGRect]
    ) -> (rect: CGRect, guides: SnapGuides) {
        let safe = safeArea
        let xCandidates = lines(horizontal: true, others: others)
        let yCandidates = lines(horizontal: false, others: others)

        var movingX = (corner.movesLeft ? original.minX : original.maxX) + translation.width
        var movingY = (corner.movesTop ? original.minY : original.maxY) + translation.height
        movingX = min(max(movingX, safe.minX), safe.maxX)
        movingY = min(max(movingY, safe.minY), safe.maxY)
        if let dx = bestShift(of: [movingX], to: xCandidates) { movingX += dx }
        if let dy = bestShift(of: [movingY], to: yCandidates) { movingY += dy }

        let fixedX = corner.movesLeft ? original.maxX : original.minX
        let fixedY = corner.movesTop ? original.maxY : original.minY
        var width = max(abs(movingX - fixedX), minSize)
        var height = max(abs(movingY - fixedY), minSize)
        let goingLeft = movingX < fixedX || (movingX == fixedX && corner.movesLeft)
        let goingUp = movingY < fixedY || (movingY == fixedY && corner.movesTop)

        if lockAspect, original.height > 0 {
            let aspect = original.width / original.height
            height = width / aspect
            if height < minSize { height = minSize; width = height * aspect }
            // Shrink to what fits between the fixed corner and the safe area, keeping the aspect.
            let room = CGSize(width: goingLeft ? fixedX - safe.minX : safe.maxX - fixedX,
                              height: goingUp ? fixedY - safe.minY : safe.maxY - fixedY)
            let fit = min(1, room.width / width, room.height / height)
            width *= fit
            height *= fit
        }
        let rect = CGRect(x: goingLeft ? fixedX - width : fixedX, y: goingUp ? fixedY - height : fixedY,
                          width: width, height: height)
        let result = clamped(rect)
        return (result, guides(for: result, others: others))
    }

    /// Scales `original` about its centre by `factor` (for rotated stickers, where an anchored corner would drift).
    func scaled(_ original: CGRect, by factor: CGFloat, lockAspect: Bool = true) -> CGRect {
        let width = max(original.width * factor, minSize)
        let height = lockAspect ? width * original.height / original.width : max(original.height * factor, minSize)
        return clamped(CGRect(x: original.midX - width / 2, y: original.midY - height / 2, width: width, height: height))
    }
}
