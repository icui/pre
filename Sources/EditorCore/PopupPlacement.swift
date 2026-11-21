import CoreGraphics

/// Where a popup opens: like a context menu, its leading edge just right of the pointer, so
/// the entry it grows out of barely moves. The header is centered on the pointer's height,
/// so the row turns into the header in place and the body unfolds below. The frame is kept
/// inside `bounds` (shifting left near the trailing edge). Coordinates have a top-left origin.
public enum PopupPlacement {
    public static func frame(
        size: CGSize,
        pointer: CGPoint,
        bounds: CGRect,
        headerHeight: CGFloat,
        pointerGap: CGFloat = 4,
        margin: CGFloat = 8
    ) -> CGRect {
        let width = min(size.width, bounds.width - 2 * margin)
        let height = min(size.height, bounds.height - 2 * margin)
        let left = pointer.x + pointerGap
        let top = pointer.y - headerHeight / 2
        let x = min(max(left, bounds.minX + margin), bounds.maxX - margin - width)
        let y = min(max(top, bounds.minY + margin), bounds.maxY - margin - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
