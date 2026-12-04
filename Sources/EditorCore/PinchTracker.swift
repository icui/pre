import Foundation

/// Follows one trackpad pinch-in and reports when it crosses the minimize threshold. Each pinch
/// fires at most once, minimizing a popup or pane to its sidebar row.
public struct PinchTracker: Sendable, Equatable {
    /// Accumulated magnification: negative while pinching in.
    public private(set) var magnification: Double = 0
    /// True once this gesture has fired.
    public private(set) var triggered = false

    /// Magnification required to trigger a pinch-in.
    public static let threshold = 0.08

    public init() {}

    /// Adds `delta` and returns `true` once `-threshold` is crossed. Subsequent motion in the
    /// same gesture returns `false`.
    public mutating func move(_ delta: Double) -> Bool {
        guard !triggered else { return false }
        magnification += delta
        if magnification <= -Self.threshold {
            triggered = true
            return true
        }
        return false
    }
}
