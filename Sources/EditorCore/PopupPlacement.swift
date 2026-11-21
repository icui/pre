import CoreGraphics

/// Where a popup opens: at the pointer, so the entry it grows out of barely moves. The header
/// is centered on the pointer's height, and the title starts where the entry's label was, so
/// the row turns into the header in place and the body unfolds from there. The frame is then
/// kept inside `bounds`. Coordinates have a top-left origin.
public enum PopupPlacement {
    public static func frame(
        size: CGSize,
        pointer: CGPoint,
        labelMinX: CGFloat?,
        bounds: CGRect,
        headerHeight: CGFloat,
        titleInset: CGFloat,
        margin: CGFloat = 8
    ) -> CGRect {
        let width = min(size.width, bounds.width - 2 * margin)
        let height = min(size.height, bounds.height - 2 * margin)
        // Without a label to line up with, keep the pointer over the header's leading part.
        let left = (labelMinX ?? pointer.x - 48) - titleInset
        let top = pointer.y - headerHeight / 2
        let x = min(max(left, bounds.minX + margin), bounds.maxX - margin - width)
        let y = min(max(top, bounds.minY + margin), bounds.maxY - margin - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
