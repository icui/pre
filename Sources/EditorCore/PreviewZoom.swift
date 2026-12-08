import Foundation

/// How a file preview is zoomed: fitted to the pane, or a fixed scale (1 = actual size).
/// Zoom In and Zoom Out step from what the pane shows, so from Fit they start at the fitted scale.
public enum PreviewZoom: Equatable, Sendable {
    case fit
    case scale(Double)

    public static let actualSize = PreviewZoom.scale(1)
    public static let step = 1.25
    public static let range = 0.1...8.0

    /// The scale on screen; `fitScale` is what Fit currently shows (nil when not measured yet).
    public func effectiveScale(fitScale: Double?) -> Double {
        switch self {
        case .fit: fitScale ?? 1
        case .scale(let scale): scale
        }
    }

    public func zoomedIn(fitScale: Double?) -> PreviewZoom {
        .scale(Self.clamped(effectiveScale(fitScale: fitScale) * Self.step))
    }

    public func zoomedOut(fitScale: Double?) -> PreviewZoom {
        .scale(Self.clamped(effectiveScale(fitScale: fitScale) / Self.step))
    }

    /// The status bar's zoom button: away from the default it resets; at Fit it shows actual size.
    public func toggled(default initial: PreviewZoom) -> PreviewZoom {
        self == initial ? .actualSize : initial
    }

    /// "Fit" or a whole percentage, for the status bar.
    public var label: String {
        switch self {
        case .fit: "Fit"
        case .scale(let scale): "\(Int((scale * 100).rounded()))%"
        }
    }

    private static func clamped(_ scale: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, scale))
    }
}
