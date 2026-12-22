import Foundation

/// Follows one two-finger horizontal swipe on a sidebar entry: decides whether the gesture
/// is horizontal (ours) or vertical (the list's scrolling), tracks finger travel, and on
/// release decides whether to open the entry as a popup, close it, or spring back.
/// Distances are in points of finger travel; positive is to the right.
public struct SwipeTracker: Sendable, Equatable {
    public enum Axis: Sendable, Equatable { case undecided, horizontal, vertical }
    public enum Outcome: Sendable, Equatable { case openPopup, close, cancel }

    public struct Configuration: Sendable, Equatable {
        /// Travel before the axis is decided.
        public var lockDistance: Double = 6
        /// Horizontal travel must exceed vertical travel by this factor to claim the gesture.
        public var horizontalBias: Double = 1.5
        /// Horizontal travel that triggers a threshold-based popup/pane swipe immediately.
        public var triggerDistance: Double = 28
        /// Travel needed on release to commit a sidebar row close.
        public var commitDistance: Double = 64
        /// Beyond this, the row resists (rubber band).
        public var resistanceStart: Double = 96
        public var resistance: Double = 0.3
        /// A release moving at least this fast (points per event, smoothed) commits the
        /// direction it moves in, even short of `commitDistance`.
        public var flickVelocity: Double = 10
        /// A release moving back at least this fast cancels, even past `commitDistance`.
        public var retreatVelocity: Double = 2
        public init() {}
    }

    public let configuration: Configuration
    public private(set) var axis: Axis = .undecided
    public private(set) var travelX: Double = 0
    public private(set) var travelY: Double = 0
    /// Smoothed horizontal finger velocity, in points per event.
    public private(set) var velocityX: Double = 0

    public init(configuration: Configuration = .init()) {
        self.configuration = configuration
    }

    /// Feeds one finger movement and returns the axis after it.
    @discardableResult
    public mutating func move(dx: Double, dy: Double) -> Axis {
        travelX += dx
        travelY += dy
        velocityX = velocityX * 0.5 + dx * 0.5
        if axis == .undecided, abs(travelX) + abs(travelY) >= configuration.lockDistance {
            axis = abs(travelX) >= abs(travelY) * configuration.horizontalBias ? .horizontal : .vertical
        }
        return axis
    }

    /// How far the row content should be shifted, with resistance past `resistanceStart`.
    public var displayOffset: Double {
        guard axis == .horizontal else { return 0 }
        let limit = configuration.resistanceStart
        let magnitude = abs(travelX)
        let shown = magnitude <= limit ? magnitude : limit + (magnitude - limit) * configuration.resistance
        return travelX < 0 ? -shown : shown
    }

    /// Left-swipe display offset when revealing trailing action buttons of `revealWidth`:
    /// follows the fingers 1:1 up to `-revealWidth`, then resists past it.
    public func leftRevealOffset(revealWidth: Double) -> Double {
        guard axis == .horizontal, travelX < 0 else { return 0 }
        let magnitude = -travelX
        let shown = magnitude <= revealWidth ? magnitude : revealWidth + (magnitude - revealWidth) * configuration.resistance
        return -shown
    }

    /// Display offset for a swipe starting while trailing action buttons are already revealed
    /// at `-revealWidth`. Rightward travel slides back toward `0`; leftward travel resists.
    public func revealedActionOffset(revealWidth: Double) -> Double {
        guard axis == .horizontal else { return -revealWidth }
        let raw = -revealWidth + travelX
        if raw >= 0 { return 0 }
        if raw >= -revealWidth { return raw }
        return -revealWidth + (raw + revealWidth) * configuration.resistance
    }

    /// True when releasing a swipe on a row with revealed action buttons should cancel and
    /// close them back to `x = 0`.
    public func shouldDismissRevealedActions(revealWidth: Double) -> Bool {
        guard axis == .horizontal, travelX > 0 else { return false }
        let c = configuration
        if velocityX <= -c.retreatVelocity { return false }
        let dismissDistance = min(c.commitDistance / 2, revealWidth * 0.3)
        return travelX >= dismissDistance || velocityX >= c.flickVelocity
    }

    /// 0 at rest, 1 once release would commit; used to fade in the action hint.
    public var commitProgress: Double {
        guard axis == .horizontal else { return 0 }
        return min(abs(travelX) / configuration.commitDistance, 1)
    }

    /// True once releasing a left swipe would close, ignoring velocity.
    public var isPastCloseCommit: Bool {
        axis == .horizontal && travelX <= -configuration.commitDistance
    }

    /// True once rightward travel has crossed the immediate trigger threshold.
    public var isPastRightTrigger: Bool {
        axis == .horizontal && travelX >= configuration.triggerDistance
    }

    /// True once leftward travel has crossed the immediate trigger threshold.
    public var isPastLeftTrigger: Bool {
        axis == .horizontal && travelX <= -configuration.triggerDistance
    }

    /// The decision when the fingers lift.
    public func end() -> Outcome {
        guard axis == .horizontal else { return .cancel }
        let c = configuration
        if travelX > 0 {
            if velocityX <= -c.retreatVelocity { return .cancel }
            if travelX >= c.commitDistance || velocityX >= c.flickVelocity { return .openPopup }
        } else if travelX < 0 {
            if velocityX >= c.retreatVelocity { return .cancel }
            if travelX <= -c.commitDistance || velocityX <= -c.flickVelocity { return .close }
        }
        return .cancel
    }
}

/// Resolve once at touch-down so crossing a card edge cannot change the gesture.
/// A sidebar row peeks on a right swipe, floating its pane if it has one; `isPopup` marks the
/// row of the popup already on top, which has nothing to peek.
public enum CardSwipeTarget: Equatable, Sendable {
    case popup, paneBody(String), paneTitle(String), sidebar(String, isPopup: Bool = false, peekMode: FileViewMode? = nil)
    /// A row currently showing trailing Save / Discard swipe actions (swipe right cancels).
    case revealedClose(String)

    public enum Action: Equatable, Sendable {
        case expand, dismiss, floatPane(String), peek(String, FileViewMode?), history(String, forward: Bool)
    }

    /// Card transitions fire during travel or on a short flick. History waits for lift.
    /// Row closing and revealed buttons have their own release and resistance rules.
    public func action(for tracker: SwipeTracker, releasing: Bool) -> Action? {
        let direction: SwipeTracker.Outcome = releasing ? tracker.end()
            : tracker.isPastRightTrigger ? .openPopup : tracker.isPastLeftTrigger ? .close : .cancel
        guard direction != .cancel else { return nil }
        let left = direction == .close
        switch self {
        case .popup: return left ? .dismiss : .expand
        case .paneTitle(let id): return left ? .floatPane(id) : nil
        case .paneBody(let id): return releasing ? .history(id, forward: left) : nil
        case let .sidebar(id, isPopup, mode):
            return !left && (!isPopup || mode != nil) ? .peek(id, mode) : nil
        case .revealedClose: return nil
        }
    }

    public static func at(_ point: CGPoint, popup: CGRect?, popupEntry: String? = nil,
                          panes: [String: CGRect],
                          row: String?, headerHeight: CGFloat,
                          inSidebar: Bool = false,
                          revealedClose: String? = nil,
                          gitBadge: (entry: String, mode: FileViewMode)? = nil,
                          sidebarInteractiveWithPopup: Bool = false) -> Self? {
        if let popup {
            if sidebarInteractiveWithPopup && inSidebar {
                if let revealedClose, row == revealedClose || row == nil {
                    return .revealedClose(revealedClose)
                }
                if let gitBadge {
                    return .sidebar(gitBadge.entry, peekMode: gitBadge.mode)
                }
                if let row {
                    return .sidebar(row, isPopup: row == popupEntry)
                }
                return .popup
            }
            if !popup.contains(point) || point.y < popup.minY + headerHeight { return .popup }
            return popupEntry.map { .paneBody($0) }
        }
        if let revealedClose, inSidebar, row == revealedClose || row == nil {
            return .revealedClose(revealedClose)
        }
        if let pane = panes.first(where: { $0.value.contains(point) }) {
            return point.y < pane.value.minY + headerHeight ? .paneTitle(pane.key) : .paneBody(pane.key)
        }
        if let gitBadge {
            return .sidebar(gitBadge.entry, peekMode: gitBadge.mode)
        }
        return row.map { .sidebar($0) }
    }
}
