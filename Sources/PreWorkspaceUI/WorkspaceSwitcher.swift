import EditorCore
import QuartzCore
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The motion between workspaces, as numbers rather than SwiftUI animations: a switch can replace the
/// window's views, and a new swipe can start before the last one settles. The group owns it, so new views
/// pick up exactly where the old ones were.
@MainActor final class WorkspaceSwitcher: NSObject, ObservableObject {
    /// Critically damped, so nothing overshoots (see `Motion.spring`).
    private struct Spring {
        var value: CGFloat
        var target: CGFloat
        var velocity: CGFloat = 0
        var isSettled: Bool { abs(value - target) < 0.002 && abs(velocity) < 0.02 }

        mutating func step(_ dt: CGFloat, omega: CGFloat) {
            let distance = value - target
            let c = velocity + omega * distance
            let decay = exp(-omega * dt)
            value = target + (distance + c * dt) * decay
            velocity = (velocity - omega * c * dt) * decay
            if isSettled { value = target; velocity = 0 }
        }
    }

    private struct Drag {
        var from: UUID
        var previous: UUID?
        var next: UUID?
        /// Workspaces moved: 1 is all the way to the next one.
        var travel: CGFloat = 0

        var target: UUID? { travel > 0 ? next : travel < 0 ? previous : nil }
    }

    private struct State {
        var pills: [UUID: Spring] = [:]
        var drag: Drag?
        /// How far the strip is pulled past its first or last workspace, in points.
        var pull = Spring(value: 0, target: 0)
        var reveal = Spring(value: 1, target: 1)
    }

    @Published private var state = State()
    private var selected: UUID?
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval?
    /// True during a swipe and just after, so lifting a finger over a pill doesn't also tap it.
    private(set) var ignoresTaps = false

    /// 1 for the selected workspace, 0 for the others, and between while moving. They add up to 1.
    func expansion(_ id: UUID) -> CGFloat {
        var value = state.pills[id]?.value ?? 0
        if let drag = state.drag, let target = drag.target {
            if id == drag.from { value -= abs(drag.travel) }
            if id == target { value += abs(drag.travel) }
        }
        return min(max(value, 0), 1)
    }

    var pull: CGFloat { state.pull.value }
    /// The main area fades in once after a switch; a swipe that hasn't switched yet leaves it alone.
    var reveal: CGFloat { state.reveal.value }

    func select(_ id: UUID, animated: Bool) {
        guard id != selected || !animated else { return }
        foldDrag()
        let animates = animated && selected != nil && !Self.reducesMotion
        selected = id
        for key in state.pills.keys { state.pills[key]?.target = 0 }
        state.pills[id, default: Spring(value: 0, target: 1)].target = 1
        guard animates else {
            state = State(pills: [id: Spring(value: 1, target: 1)])
            stop()
            return
        }
        state.reveal = Spring(value: 0, target: 1)
        start()
    }

    // MARK: Swiping

    func beginSwipe(in ids: [UUID]) {
        guard let selected, let index = ids.firstIndex(of: selected) else { return }
        foldDrag()
        ignoresTaps = true
        state.drag = Drag(from: selected, previous: index > 0 ? ids[index - 1] : nil,
                          next: index + 1 < ids.count ? ids[index + 1] : nil)
        state.pull = Spring(value: 0, target: 0)
    }

    /// `distance` is how far the fingers move for one whole workspace.
    func swipe(_ translation: CGFloat, distance: CGFloat) {
        guard var drag = state.drag else { return }
        let wasPastHalf = abs(drag.travel) > 0.5
        drag.travel = min(max(-translation / distance, -1), 1)
        if drag.target == nil {
            drag.travel = 0
            // Nothing that way: give a little, less the further it's pulled.
            state.pull.value = translation / (1 + abs(translation) / 24) * 0.6
        } else {
            state.pull.value = 0
        }
        state.drag = drag
        if (abs(drag.travel) > 0.5) != wasPastHalf { Self.tick() }
    }

    /// The workspace to switch to, or nil after springing back.
    func endSwipe(velocity: CGFloat, distance: CGFloat, cancelled: Bool = false) -> UUID? {
        guard let drag = state.drag else { return nil }
        let speed = min(max(-velocity / distance, -8), 8)
        let projected = drag.travel + speed * 0.15
        let commits = !cancelled && abs(projected) > 0.5 && projected * drag.travel > 0
        let target = commits ? drag.target : nil
        foldDrag(speed: cancelled ? 0 : speed)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            if self?.state.drag == nil { self?.ignoresTaps = false }
        }
        start()
        return target
    }

    /// Hands the swipe's position and speed to the springs.
    private func foldDrag(speed: CGFloat = 0) {
        guard let drag = state.drag else { return }
        if let target = drag.target {
            let distance = abs(drag.travel), rate = drag.travel > 0 ? speed : -speed
            state.pills[drag.from, default: Spring(value: 1, target: 1)].value -= distance
            state.pills[drag.from]?.velocity -= rate
            state.pills[target, default: Spring(value: 0, target: 0)].value += distance
            state.pills[target]?.velocity += rate
        }
        state.drag = nil
    }

    // MARK: Frames

    private func start() {
        guard link == nil else { return }
        lastFrame = nil
        #if os(iOS)
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        #else
        guard let link = NSScreen.main?.displayLink(target: self, selector: #selector(frame(_:))) else {
            return finish()
        }
        #endif
        link.add(to: .main, forMode: .common)
        self.link = link
        // A display that sleeps or is unplugged stops sending frames, which would leave the workspace invisible.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8 * Motion.scale) { [weak self] in
            guard let self, self.link === link, CACurrentMediaTime() - (self.lastFrame ?? 0) > 0.4 else { return }
            self.stop()
            self.finish()
        }
    }

    private func stop() {
        link?.invalidate()
        link = nil
    }

    private func finish() {
        guard state.drag == nil else { return }
        for key in state.pills.keys { state.pills[key]?.step(100, omega: 1) }
        state.pull = Spring(value: 0, target: 0)
        state.reveal = Spring(value: 1, target: 1)
    }

    @objc private func frame(_ link: CADisplayLink) {
        // A slow frame, such as the one that builds the new workspace's views, delays the motion
        // instead of skipping part of it.
        let elapsed = min(max(link.timestamp - (lastFrame ?? link.timestamp), 1.0 / 240), 1.0 / 30)
        lastFrame = link.timestamp
        let dt = CGFloat(elapsed), omega = CGFloat(2 * Double.pi / (0.32 * Motion.scale))
        var next = state
        for key in next.pills.keys { next.pills[key]?.step(dt, omega: omega) }
        if next.drag == nil { next.pull.step(dt, omega: omega) }
        next.reveal.step(dt, omega: omega)
        next.pills = next.pills.filter { $0.value.target != 0 || !$0.value.isSettled }
        state = next
        if next.pills.values.allSatisfy(\.isSettled), next.pull.isSettled || next.drag != nil, next.reveal.isSettled { stop() }
    }

    static var reducesMotion: Bool {
        #if os(iOS)
        UIAccessibility.isReduceMotionEnabled
        #else
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #endif
    }

    private static func tick() {
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #else
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        #endif
    }
}

/// How a workspace's own content moves while switching.
private struct WorkspaceMotion<Model: CheckoutModel>: ViewModifier {
    @ObservedObject var switcher: WorkspaceSwitcher
    let group: ProjectWorkspaces<Model>
    let model: Model
    let slides: Bool

    func body(content: Content) -> some View {
        let shown = slides ? group.id(of: model).map(switcher.expansion) ?? 1 : switcher.reveal
        content
            .opacity(shown)
            .offset(x: slides && !WorkspaceSwitcher.reducesMotion ? group.slide(of: model) * 56 : 0)
    }
}

public extension View {
    /// The sidebar's rows slide and fade with the strip. The main area (`slides: false`) only fades in.
    @ViewBuilder func workspaceMotion<Model: CheckoutModel>(_ group: ProjectWorkspaces<Model>?, _ model: Model,
                                                            slides: Bool) -> some View {
        if let group {
            modifier(WorkspaceMotion(switcher: group.switcher, group: group, model: model, slides: slides))
        } else { self }
    }
}
