import Foundation

/// Follows one trackpad pinch and reports the single step it crosses. Each pinch fires at most
/// once (pinching in minimizes a popup or pane to its sidebar row; spreading opens a sidebar
/// entry as a large popup or enlarges an open popup).
public struct PinchTracker: Sendable, Equatable {
    public enum Step: Sendable, Equatable { case inward, outward }

    /// Accumulated magnification: negative while pinching in, positive while spreading.
    public private(set) var magnification: Double = 0
    /// True once this gesture has fired its step.
    public private(set) var triggered = false

    /// Magnification required to trigger a pinch in either direction.
    public static let threshold = 0.08

    public init() {}

    /// Adds `delta` and returns the step once `threshold` is crossed. Subsequent motion in the
    /// same gesture returns `nil`.
    public mutating func move(_ delta: Double) -> Step? {
        guard !triggered else { return nil }
        magnification += delta
        if magnification <= -Self.threshold {
            triggered = true
            return .inward
        }
        if magnification >= Self.threshold {
            triggered = true
            return .outward
        }
        return nil
    }
}
