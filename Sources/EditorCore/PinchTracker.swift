import Foundation

/// Follows one trackpad pinch and reports each step it crosses. A step moves an entry one
/// place with a complete animation (pinching in: pane → popup → sidebar row; spreading: row →
/// popup → pane) instead of following the fingers, so stopping between steps leaves the entry
/// fully where the last step put it.
public struct PinchTracker: Sendable, Equatable {
    public enum Step: Sendable, Equatable { case inward, outward }

    /// Accumulated magnification: negative while pinching in, positive while spreading.
    public private(set) var magnification: Double = 0
    /// Steps already taken this gesture in each direction.
    public private(set) var inwardSteps = 0
    public private(set) var outwardSteps = 0

    /// Magnification at which the first and second steps happen, in either direction.
    public static let thresholds = [0.1, 0.35]

    public init() {}

    /// Adds `delta` and returns the step it crossed, if any. Each threshold fires once per
    /// gesture, so pinching back and forth around one doesn't repeat it.
    public mutating func move(_ delta: Double) -> Step? {
        magnification += delta
        let reached = Self.thresholds.filter { abs(magnification) >= $0 }.count
        if magnification < 0, reached > inwardSteps {
            inwardSteps += 1
            return .inward
        }
        if magnification > 0, reached > outwardSteps {
            outwardSteps += 1
            return .outward
        }
        return nil
    }
}
