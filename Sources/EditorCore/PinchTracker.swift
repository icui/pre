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

    /// Magnification at which the first step happens, in either direction.
    public static let firstStep = 0.1
    /// Further magnification after the first step, counted from where it actually fired, so a
    /// fast pinch's overshoot past the first step doesn't count toward the second.
    public static let secondStep = 0.35
    /// Where the first step fired in each direction, once it has.
    private var inwardBase: Double?
    private var outwardBase: Double?

    public init() {}

    /// Adds `delta` and returns the step it crossed, if any. Each step fires once per gesture
    /// and direction, so pinching back and forth around one doesn't repeat it.
    public mutating func move(_ delta: Double) -> Step? {
        magnification += delta
        if magnification < 0, inwardSteps < 2 {
            let distance = -magnification - (inwardBase ?? 0)
            if inwardBase == nil ? distance >= Self.firstStep : distance >= Self.secondStep {
                if inwardBase == nil { inwardBase = -magnification }
                inwardSteps += 1
                return .inward
            }
        }
        if magnification > 0, outwardSteps < 2 {
            let distance = magnification - (outwardBase ?? 0)
            if outwardBase == nil ? distance >= Self.firstStep : distance >= Self.secondStep {
                if outwardBase == nil { outwardBase = magnification }
                outwardSteps += 1
                return .outward
            }
        }
        return nil
    }
}
