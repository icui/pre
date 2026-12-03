import Foundation

/// Follows one trackpad pinch over a pane, a popup or a sidebar row. Pinching in moves an entry
/// down (pane → popup → sidebar row) and spreading moves it up (row → popup → pane).
///
/// The card follows the fingers like a photo under them: AppKit reports each event's change as
/// `magnification`, and the gesture's scale is the product of `1 + magnification` (Apple:
/// "add the value to 1.0 to get the scale factor"). Each stage is as long as the scale that
/// takes the card from one frame's size to the next, so a pinch that halves the finger spread
/// halves the card. Where that would need more than a comfortable pinch (a sidebar row is ten
/// times smaller than a popup), the stage is capped at a doubling or halving.
///
/// On release it settles like the iPhone's swipe up (Apple, "Designing Fluid Interfaces"): the
/// position is projected forward with the release speed and the nearest resting place wins, so
/// a quick flick goes all the way; holding still before lifting leaves a popup.
public struct PinchTracker: Sendable, Equatable {
    public enum Start: Sendable, Equatable { case pane, popup, row }
    public enum Outcome: Sendable, Equatable { case cancel, popup, sidebar, pane }

    public let start: Start
    /// Natural log of the gesture's scale: negative while pinching in, positive while spreading.
    public private(set) var logScale: Double = 0
    /// Smoothed rate of `logScale` per second.
    public private(set) var velocity: Double = 0
    private var lastTime: Double?

    /// Log-scale length of the first stage (to or from the popup) and the second (on to the row
    /// or the pane). For the popup, `first` is toward its row and `second` toward its pane.
    public private(set) var firstStage = Self.maxStage
    public private(set) var secondStage = Self.maxStage

    /// The longest stage: a pinch that doubles or halves the finger spread.
    public static let maxStage = log(2.0)
    /// The shortest stage, so a nearly equal pair of frames can't make the card jump.
    public static let minStage = log(1.15)
    /// Movement ignored at first, so resting fingers don't nudge a pane (2% of scale).
    public static let deadZone = log(1.02)
    /// `UIScrollView.DecelerationRate.normal`, used for momentum projection as in "Designing
    /// Fluid Interfaces": projected travel = velocity × rate / (1 − rate) / 1000.
    public static let decelerationRate = 0.998
    /// Fingers that rested this long before lifting count as held: about four trackpad frames.
    public static let holdTime = 0.06

    public init(start: Start) { self.start = start }

    /// Log-scale distance between two frames' sizes (geometric mean of width and height),
    /// limited to `minStage...maxStage`.
    public static func stage(from a: CGSize, to b: CGSize) -> Double {
        let sizeA = (a.width * a.height).squareRoot(), sizeB = (b.width * b.height).squareRoot()
        guard sizeA > 0, sizeB > 0 else { return maxStage }
        return min(max(abs(log(sizeB / sizeA)), minStage), maxStage)
    }

    public mutating func setStages(first: Double, second: Double) {
        firstStage = first
        secondStage = second
    }

    public mutating func move(_ magnification: Double, time: Double? = nil) {
        let delta = log(max(1 + magnification, 0.01))
        logScale += delta
        if let time {
            if let lastTime, time > lastTime {
                let instant = delta / max(time - lastTime, 1.0 / 240)
                velocity = velocity * 0.5 + instant * 0.5
            }
            lastTime = time
        }
    }

    public var isActive: Bool {
        switch start {
        case .pane: logScale <= -Self.deadZone
        case .row: logScale >= Self.deadZone
        case .popup: abs(logScale) >= Self.deadZone
        }
    }

    /// Stages moved from where it started: 0 to 2 for a pane (popup at 1, row at 2) or a row
    /// (popup at 1, pane at 2); for the popup, -1 (row) to 1 (pane).
    public var progress: Double { progress(forLogScale: logScale) }

    private func progress(forLogScale value: Double) -> Double {
        switch start {
        case .pane, .row:
            let d = start == .pane ? -value : value
            guard d > 0 else { return 0 }
            if d <= firstStage { return d / firstStage }
            return min(1 + (d - firstStage) / secondStage, 2)
        case .popup:
            if value < 0 { return max(value / firstStage, -1) }
            return min(value / secondStage, 1)
        }
    }

    /// The card's `paneFraction` (1 docked in the pane, 0 floating) and `fraction` (1 floating,
    /// 0 at the sidebar row).
    public var fractions: (pane: Double, popup: Double) {
        let p = progress
        switch start {
        case .pane: return (max(1 - p, 0), min(max(2 - p, 0), 1))
        case .row: return (min(max(p - 1, 0), 1), min(p, 1))
        case .popup: return (max(p, 0), 1 + min(p, 0))
        }
    }

    /// Where it would settle if released now and held: the nearest resting place.
    public var stage: Outcome { outcome(forProgress: progress) }

    public func end(at time: Double? = nil) -> Outcome {
        let p = progress
        let held = time.flatMap { t in lastTime.map { t - $0 >= Self.holdTime } } ?? false
        if held {
            // Holding before lifting leaves a popup once the card has visibly left its place.
            switch start {
            case .pane, .row: return p >= 0.5 ? .popup : .cancel
            case .popup: return outcome(forProgress: p)
            }
        }
        let rate = Self.decelerationRate
        let projected = logScale + velocity * rate / (1 - rate) / 1000
        return outcome(forProgress: progress(forLogScale: projected))
    }

    private func outcome(forProgress p: Double) -> Outcome {
        switch start {
        case .pane: return p < 0.5 ? .cancel : p < 1.5 ? .popup : .sidebar
        case .row: return p < 0.5 ? .cancel : p < 1.5 ? .popup : .pane
        case .popup: return p <= -0.5 ? .sidebar : p >= 0.5 ? .pane : .cancel
        }
    }
}
