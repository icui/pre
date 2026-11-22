import CoreGraphics

/// Where a popup opens: like a context menu, its leading edge just right of the pointer when
/// swiping right, or its trailing edge just left of the pointer when swiping left, so the
/// nearest top corner lands beside the pointer. The header is centered on the pointer's height,
/// and the frame is kept inside `bounds` (clamping against the window border). Coordinates
/// have a top-left origin.
public enum PopupPlacement {
    /// Which horizontal edge of the popup sits beside the pointer.
    public enum Edge: Equatable, Sendable {
        /// Leading (top-left) corner opens just right of the pointer.
        case leading
        /// Trailing (top-right) corner opens just left of the pointer.
        case trailing
    }

    public static func frame(
        size: CGSize,
        pointer: CGPoint,
        bounds: CGRect,
        headerHeight: CGFloat,
        edge: Edge = .leading,
        pointerGap: CGFloat = 4,
        margin: CGFloat = 8
    ) -> CGRect {
        let width = max(0, min(size.width, bounds.width - 2 * margin))
        let height = max(0, min(size.height, bounds.height - 2 * margin))
        let left: CGFloat = switch edge {
        case .leading: pointer.x + pointerGap
        case .trailing: pointer.x - pointerGap - width
        }
        let top = pointer.y - headerHeight / 2
        let minX = bounds.minX + margin
        let maxX = max(minX, bounds.maxX - margin - width)
        let minY = bounds.minY + margin
        let maxY = max(minY, bounds.maxY - margin - height)
        let x = min(max(left, minX), maxX)
        let y = min(max(top, minY), maxY)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
