import Foundation
import SwiftUI
#if canImport(QuartzCore)
import QuartzCore
#endif

/// Shared motion curves, durations, and critically damped spring parameters for Mac and iPad.
/// `-PreAnimationScale 8` slows animations down for inspection.
public enum Motion {
    public static var scale: Double {
        let value = UserDefaults.standard.double(forKey: "PreAnimationScale")
        return value > 0 ? value : 1
    }

    /// One duration for popup motion and split layout changes, so no path feels faster than
    /// another. Only opening an entry straight into a pane (click, Return) is quicker.
    public static var duration: Double { 0.2 * scale }

    /// No bounce anywhere: nothing overshoots its target.
    public static var spring: Animation { .spring(duration: duration, bounce: 0) }

    /// Switching workspaces: the strip's pills, and the content changing in place below it.
    public static var workspaceDuration: Double { 0.32 * scale }

    public static let paneInsertionScale: CGFloat = 0.94
    public static let inPlacePopupScale: CGFloat = 0.96

    public static var paneOpenDuration: Double { 0.14 * scale }
    public static var paneOpen: Animation { .spring(duration: paneOpenDuration, bounce: 0) }

    public enum SpringKind: Equatable, Sendable {
        case none
        case spring
        case paneOpen
    }

    /// Critically damped (`bounce = 0`) Core Animation spring matching SwiftUI's `Motion` curves.
    public struct SpringParameters: Equatable, Sendable {
        public let duration: Double
        public let mass: Double
        public let stiffness: Double
        public let damping: Double

        public init(duration: Double, mass: Double, stiffness: Double, damping: Double) {
            self.duration = duration
            self.mass = mass
            self.stiffness = stiffness
            self.damping = damping
        }

        /// Closed-form progress in `[0, 1]` at elapsed time `t` for a critically damped spring.
        public func progress(at time: Double) -> Double {
            guard time > 0, duration > 0 else { return 0 }
            let omega = 2 * .pi / duration
            let value = 1 - exp(-omega * time) * (1 + omega * time)
            return min(max(value, 0), 1)
        }

        #if canImport(QuartzCore)
        public func makeAnimation(keyPath: String) -> CASpringAnimation {
            let animation = CASpringAnimation(keyPath: keyPath)
            animation.mass = mass
            animation.stiffness = stiffness
            animation.damping = damping
            animation.initialVelocity = 0
            animation.duration = animation.settlingDuration * 1.2
            return animation
        }
        #endif
    }

    public static func springParameters(for kind: SpringKind) -> SpringParameters? {
        switch kind {
        case .none:
            return nil
        case .spring, .paneOpen:
            let d = kind == .paneOpen ? paneOpenDuration : duration
            let omega = 2 * .pi / d
            return SpringParameters(duration: d, mass: 1, stiffness: omega * omega, damping: 2 * omega)
        }
    }

    public static func paneTransition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .scale(scale: paneInsertionScale).combined(with: .opacity)
    }

    public static func inPlacePopupTransition(reduceMotion: Bool, anchor: UnitPoint = .center) -> AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .scale(scale: inPlacePopupScale, anchor: anchor).combined(with: .opacity),
                removal: .identity
            )
    }
}
