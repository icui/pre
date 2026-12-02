import Foundation

/// Follows one trackpad pinch over a pane or a popup. Pinching in steps an entry down
/// (pane → popup → sidebar row) and pinching out steps a popup up into its pane. Progress is
/// continuous so the card follows the fingers, and the release point decides where it settles;
/// spreading the fingers again before lifting cancels.
public struct PinchTracker: Sendable, Equatable {
    public enum Start: Sendable, Equatable { case pane, popup }
    public enum Outcome: Sendable, Equatable { case cancel, popup, sidebar, pane }

    /// Accumulated magnification: negative while pinching in, positive while spreading.
    public private(set) var magnification: Double = 0
    public let start: Start

    /// Magnification over which the card moves one stage (pane to popup, popup to row).
    public static let stageDistance = 0.3
    /// Movement ignored at first, so resting fingers don't nudge a pane.
    public static let deadZone = 0.02
    /// Share of a stage past which releasing commits to it.
    public static let commitShare = 0.3

    public init(start: Start) { self.start = start }

    public mutating func move(_ delta: Double) {
        magnification += delta
    }

    /// True once the fingers moved past the dead zone in a direction that does something here.
    public var isActive: Bool {
        switch start {
        case .pane: magnification <= -Self.deadZone
        case .popup: abs(magnification) >= Self.deadZone
        }
    }

    /// Stages pinched in so far, from 0 up to 2 for a pane (pane, popup, row) or 1 for a popup.
    public var inwardStages: Double {
        let stages = max(-magnification, 0) / Self.stageDistance
        return min(stages, start == .pane ? 2 : 1)
    }

    /// How far a popup has been spread toward its pane, 0 to 1.
    public var outwardStages: Double {
        guard start == .popup else { return 0 }
        return min(max(magnification, 0) / Self.stageDistance, 1)
    }

    /// The card's `paneFraction` (1 docked in the pane, 0 floating) and `fraction`
    /// (1 floating, 0 at the sidebar row) for the current pinch.
    public var fractions: (pane: Double, popup: Double) {
        switch start {
        case .pane:
            let p = inwardStages
            return (max(1 - p, 0), min(max(2 - p, 0), 1))
        case .popup:
            return (outwardStages, 1 - inwardStages)
        }
    }

    /// The stage the card is in now, used for the haptic tick when it changes.
    public var stage: Outcome { end() }

    public func end() -> Outcome {
        switch start {
        case .pane:
            let p = inwardStages
            if p < Self.commitShare { return .cancel }
            return p < 1 + Self.commitShare ? .popup : .sidebar
        case .popup:
            if outwardStages >= Self.commitShare { return .pane }
            if inwardStages >= Self.commitShare { return .sidebar }
            return .cancel
        }
    }
}
