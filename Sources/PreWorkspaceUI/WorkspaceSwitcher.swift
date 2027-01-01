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
    /// Called when a switch has finished moving, for what can wait until then.
    var settled: () -> Void = {}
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
    /// New content fades in once after a switch; a swipe that hasn't switched yet moves only the strip.
    var reveal: CGFloat { state.reveal.value }
    /// Fades out as the selected one fades in, where its views are still there.
    private(set) var leaving: UUID?

    func select(_ id: UUID, animated: Bool) {
        guard id != selected || !animated else { return }
        foldDrag()
        let animates = animated && selected != nil && !Self.reducesMotion
        leaving = selected
        selected = id
        for key in state.pills.keys { state.pills[key]?.target = 0 }
        state.pills[id, default: Spring(value: 0, target: 1)].target = 1
        guard animates else {
            state = State(pills: [id: Spring(value: 1, target: 1)])
            stop()
            settled()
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
        settled()
    }

    @objc private func frame(_ link: CADisplayLink) {
        // A slow frame, such as the one that builds the new workspace's views, delays the motion
        // instead of skipping part of it.
        let elapsed = min(max(link.timestamp - (lastFrame ?? link.timestamp), 1.0 / 240), 1.0 / 30)
        lastFrame = link.timestamp
        let dt = CGFloat(elapsed), omega = CGFloat(2 * Double.pi / Motion.workspaceDuration)
        var next = state
        for key in next.pills.keys { next.pills[key]?.step(dt, omega: omega) }
        if next.drag == nil { next.pull.step(dt, omega: omega) }
        next.reveal.step(dt, omega: omega)
        next.pills = next.pills.filter { $0.value.target != 0 || !$0.value.isSettled }
        state = next
        if next.pills.values.allSatisfy(\.isSettled), next.pull.isSettled || next.drag != nil, next.reveal.isSettled {
            stop()
            if next.drag == nil { settled() }
        }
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

/// Fades in a workspace's own content, in place, after a switch.
private struct WorkspaceFade: ViewModifier {
    @ObservedObject var switcher: WorkspaceSwitcher

    func body(content: Content) -> some View { content.opacity(switcher.reveal) }
}

public extension View {
    @ViewBuilder func workspaceFade<Model: CheckoutModel>(_ group: ProjectWorkspaces<Model>?) -> some View {
        if let group { modifier(WorkspaceFade(switcher: group.switcher)) } else { self }
    }
}

/// Crossfades main areas that are all there.
private struct LayerFade<Model: CheckoutModel>: ViewModifier {
    @ObservedObject var switcher: WorkspaceSwitcher
    let group: ProjectWorkspaces<Model>
    let model: Model

    func body(content: Content) -> some View {
        let opacity = model === group.active ? switcher.reveal
            : group.id(of: model) == switcher.leaving ? 1 - switcher.reveal : 0
        // At 0, SwiftUI takes the views out of the window, and putting them back costs several frames.
        content.opacity(max(opacity, 0.001))
    }
}

/// The panes of each recent workspace, stacked, with only the active one shown and taking input. A switch must not
/// change their environment or order: either one updates every nested view in them.
public struct WorkspaceLayers<Model: CheckoutModel, Content: View>: View {
    private struct Layer: Identifiable {
        let model: Model
        var id: ObjectIdentifier { ObjectIdentifier(model) }
    }

    @ObservedObject var group: ProjectWorkspaces<Model>
    let content: (Model) -> Content

    public init(_ group: ProjectWorkspaces<Model>, @ViewBuilder content: @escaping (Model) -> Content) {
        self.group = group
        self.content = content
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(group.layers.map(Layer.init)) { layer in
                let isHidden = layer.model !== group.active
                content(layer.model)
                    .modifier(LayerFade(switcher: group.switcher, group: group, model: layer.model))
                    .allowsHitTesting(!isHidden)
                    .accessibilityHidden(isHidden)
            }
        }
    }
}
