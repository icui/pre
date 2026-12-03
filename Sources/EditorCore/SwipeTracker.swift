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
        /// Travel needed on release to commit.
        public var commitDistance: Double = 64
        /// Beyond this, the row resists (rubber band).
        public var resistanceStart: Double = 96
        public var resistance: Double = 0.3
        /// Right-swipe travel over which the entry transforms from its row into the popup.
        public var transformDistance: Double = 200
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
    /// Smoothed horizontal finger velocity in points per second, when moves carry timestamps.
    public private(set) var speedX: Double = 0
    private var lastTime: Double?

    public init(configuration: Configuration = .init()) {
        self.configuration = configuration
    }

    /// Feeds one finger movement and returns the axis after it.
    @discardableResult
    public mutating func move(dx: Double, dy: Double, time: Double? = nil) -> Axis {
        travelX += dx
        travelY += dy
        velocityX = velocityX * 0.5 + dx * 0.5
        if let time {
            if let lastTime, time > lastTime {
                speedX = speedX * 0.4 + dx / (time - lastTime) * 0.6
            }
            lastTime = time
        }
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

    /// How far a right swipe has transformed the entry into its popup: 0 at the row, 1 at
    /// the popup's frame, where it stops (no overshoot) however far the fingers go.
    public var transformFraction: Double {
        guard axis == .horizontal, travelX > 0 else { return 0 }
        return min(travelX / configuration.transformDistance, 1)
    }

    /// Finger speed in points per second at release. Fingers that paused before lifting have
    /// no speed left, whatever the last movement was.
    public func releaseSpeed(at time: Double) -> Double {
        guard let lastTime, time - lastTime < 0.05 else { return 0 }
        return speedX
    }

    /// The transform's rate of change in fractions per second at `speed`.
    public func transformRate(speed: Double) -> Double {
        guard axis == .horizontal, travelX > 0, travelX < configuration.transformDistance else { return 0 }
        return speed / configuration.transformDistance
    }

    /// Closing an open popup with a left swipe runs the same transform backwards: 1 while
    /// the fingers rest, 0 after `transformDistance` of travel to the left. Travel to the right
    /// keeps it open.
    public var closingFraction: Double {
        guard axis == .horizontal, travelX < 0 else { return 1 }
        return max(1 + travelX / configuration.transformDistance, 0)
    }

    /// The closing transform's rate of change in fractions per second at `speed`.
    public func closingRate(speed: Double) -> Double {
        guard axis == .horizontal, travelX < 0, travelX > -configuration.transformDistance else { return 0 }
        return speed / configuration.transformDistance
    }

    /// True once releasing a left swipe would close, ignoring velocity.
    public var isPastCloseCommit: Bool {
        axis == .horizontal && travelX <= -configuration.commitDistance
    }

    /// True once releasing would open the popup, ignoring velocity; drives the haptic tick.
    /// True once rightward travel has crossed the immediate trigger threshold.
    public var isPastRightTrigger: Bool {
        axis == .horizontal && travelX >= configuration.triggerDistance
    }

    /// True once leftward travel has crossed the immediate trigger threshold.
    public var isPastLeftTrigger: Bool {
        axis == .horizontal && travelX <= -configuration.triggerDistance
    }

    public var isPastCommit: Bool {
        axis == .horizontal && travelX >= configuration.commitDistance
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
public enum CardSwipeTarget: Equatable, Sendable {
    case popup, paneTitle(String), sidebar(String, hasPane: Bool, peekMode: FileViewMode? = nil)
    /// A row currently showing trailing Save / Discard swipe actions (swipe right cancels).
    case revealedClose(String)

    public static func at(_ point: CGPoint, popup: CGRect?, panes: [String: CGRect],
                          row: String?, headerHeight: CGFloat,
                          inSidebar: Bool = false,
                          revealedClose: String? = nil,
                          gitBadge: (entry: String, mode: FileViewMode)? = nil) -> Self? {
        if let popup {
            return !popup.contains(point) || point.y < popup.minY + headerHeight ? .popup : nil
        }
        if let revealedClose, inSidebar, row == revealedClose || row == nil {
            return .revealedClose(revealedClose)
        }
        if let pane = panes.first(where: { $0.value.contains(point) && point.y < $0.value.minY + headerHeight }) {
            return .paneTitle(pane.key)
        }
        if let gitBadge {
            return .sidebar(gitBadge.entry, hasPane: panes[gitBadge.entry] != nil, peekMode: gitBadge.mode)
        }
        return row.map { .sidebar($0, hasPane: panes[$0] != nil) }
    }
}
