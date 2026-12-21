import CoreGraphics

/// Where a popup opens: like a context menu, its leading edge just right of the pointer when
/// swiping right, or its trailing edge just left of the pointer when swiping left, so the
/// nearest top corner lands beside the pointer. The header is centered on the pointer's height,
/// and the frame is kept inside `bounds` (clamping against the window border and, when shown,
/// leaving the sidebar's icon column uncovered). Coordinates have a top-left origin.
public enum PopupPlacement {
    /// Which horizontal edge of the popup sits beside the pointer.
    public enum Edge: Equatable, Sendable {
        /// Leading (top-left) corner opens just right of the pointer.
        case leading
        /// Trailing (top-right) corner opens just left of the pointer.
        case trailing
    }

    /// Minimum main-area width at which a popup stays confined to the main area instead of
    /// borrowing horizontal space over the sidebar.
    public static let minimumMainAreaWidth: CGFloat = 760

    /// Whether a popup should borrow width over the visible sidebar because the main area is narrow.
    public static func spillsOverSidebar(
        mainArea: CGRect,
        minimumMainAreaWidth: CGFloat = PopupPlacement.minimumMainAreaWidth
    ) -> Bool {
        mainArea.minX > 0 && mainArea.width < minimumMainAreaWidth
    }

    /// Window bounds available to a popup: inside `mainArea` whenever it is at least
    /// `minimumMainAreaWidth` wide so the sidebar stays readable and interactive, or spilling
    /// over the sidebar (keeping its icon column uncovered) in narrower windows.
    public static func bounds(
        forMainArea mainArea: CGRect,
        sidebarIconTrailingEdge: CGFloat,
        minimumMainAreaWidth: CGFloat = PopupPlacement.minimumMainAreaWidth
    ) -> CGRect {
        let leading: CGFloat = spillsOverSidebar(mainArea: mainArea, minimumMainAreaWidth: minimumMainAreaWidth)
            ? min(mainArea.minX, max(0, sidebarIconTrailingEdge))
            : mainArea.minX
        return CGRect(x: leading, y: mainArea.minY, width: max(0, mainArea.maxX - leading), height: mainArea.height)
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

    /// Where a popup opened by a keyboard shortcut or menu command goes: the pointer means
    /// nothing there, so it sits centered horizontally in `bounds` and in the upper third
    /// vertically (a third of the spare height above it, two thirds below), like a palette.
    /// `centerX` (the main area's center) defaults to the center of `bounds`.
    public static func commandFrame(size: CGSize, bounds: CGRect, centerX: CGFloat? = nil,
                                    margin: CGFloat = 8) -> CGRect {
        let width = max(0, min(size.width, bounds.width - 2 * margin))
        let height = max(0, min(size.height, bounds.height - 2 * margin))
        let x = centered(width: width, at: centerX ?? bounds.midX, in: bounds, margin: margin)
        let y = bounds.minY + max(margin, (bounds.height - height) / 3)
        return CGRect(x: x, y: min(y, max(bounds.minY + margin, bounds.maxY - margin - height)),
                      width: width, height: height)
    }

    /// Where a popup opened from inside a pane goes (a Find result, a diff peek, the explorer):
    /// beside the pane at `avoiding` on whichever side has more room, so that pane stays visible,
    /// with its content centered vertically on `source` (the clicked item) so the eye only moves
    /// sideways. When neither side fits `minimumWidth`, or there is no pane to avoid, it is
    /// centered horizontally on `centerX` (default: over `bounds`), still level with `source`.
    public static func besideFrame(
        size: CGSize,
        source: CGPoint,
        avoiding: CGRect?,
        bounds: CGRect,
        headerHeight: CGFloat,
        centerX: CGFloat? = nil,
        minimumWidth: CGFloat = 420,
        margin: CGFloat = 8
    ) -> CGRect {
        var width = max(0, min(size.width, bounds.width - 2 * margin))
        let height = max(0, min(size.height, bounds.height - 2 * margin))
        var x = centered(width: width, at: centerX ?? bounds.midX, in: bounds, margin: margin)
        if let avoiding {
            let right = bounds.maxX - avoiding.maxX - 2 * margin
            let left = avoiding.minX - bounds.minX - 2 * margin
            let side = max(right, left)
            if side >= min(minimumWidth, width) {
                width = min(width, side)
                x = right >= left ? avoiding.maxX + margin : avoiding.minX - margin - width
            }
        }
        let top = source.y - headerHeight - (height - headerHeight) / 2
        let minY = bounds.minY + margin
        let maxY = max(minY, bounds.maxY - margin - height)
        return CGRect(x: x, y: min(max(top, minY), maxY), width: width, height: height)
    }

    /// Where a popup opened from a context menu in a list goes (the explorer): next to the
    /// right-clicked point rather than beside the whole pane, with its near edge `pointerGap`
    /// from `source` on whichever side has more room, and narrowed to fit that side. Content is
    /// centered vertically on `source`. When neither side fits `minimumWidth`, it is centered on
    /// `source` horizontally (kept inside `bounds`).
    public static func besidePointerFrame(
        size: CGSize,
        source: CGPoint,
        bounds: CGRect,
        headerHeight: CGFloat,
        pointerGap: CGFloat = 16,
        minimumWidth: CGFloat = 420,
        margin: CGFloat = 8
    ) -> CGRect {
        let inset = max(0, pointerGap - margin)
        let avoiding = CGRect(x: source.x - inset, y: source.y, width: 2 * inset, height: 0)
        return besideFrame(size: size, source: source, avoiding: avoiding, bounds: bounds,
                           headerHeight: headerHeight, centerX: source.x,
                           minimumWidth: minimumWidth, margin: margin)
    }

    private static func centered(width: CGFloat, at centerX: CGFloat, in bounds: CGRect, margin: CGFloat) -> CGFloat {
        let minX = bounds.minX + margin
        return min(max(centerX - width / 2, minX), max(minX, bounds.maxX - margin - width))
    }
}
