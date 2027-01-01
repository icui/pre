import EditorCore
import QuartzCore
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// How far each pill is expanded, and how far the strip is pulled past its end, at one moment.
struct StripPose {
    var expansions: [UUID: CGFloat]
    var pull: CGFloat

    /// 1 for the selected workspace, 0 for the others, and between while moving. They add up to 1.
    func expansion(_ id: UUID) -> CGFloat { min(max(expansions[id] ?? 0, 0), 1) }
}

/// The motion between workspaces, as numbers rather than SwiftUI animations: a switch can replace the
/// window's views, and a new swipe can start before the last one settles. The group owns it, so new views
/// pick up exactly where the old ones were. The pills' motion is known ahead and goes to Core Animation;
/// the content's fade waits for its views, so a display link steps it.
@MainActor final class WorkspaceSwitcher: NSObject, ObservableObject {
    /// Critically damped, so nothing overshoots (see `Motion.spring`).
    private struct Spring {
        var value: CGFloat
        var target: CGFloat
        var velocity: CGFloat = 0
        var isSettled: Bool { abs(value - target) < 0.002 && abs(velocity) < 0.02 }

        mutating func step(_ dt: CGFloat) {
            let omega = CGFloat(2 * Double.pi / Motion.workspaceDuration)
            let distance = value - target
            let c = velocity + omega * distance
            let decay = exp(-omega * dt)
            value = target + (distance + c * dt) * decay
            velocity = (velocity - omega * c * dt) * decay
        }

        mutating func finish() { value = target; velocity = 0 }
    }

    /// The strip's springs as they were at `start`.
    private struct Strip {
        var pills: [UUID: Spring] = [:]
        var pull = Spring(value: 0, target: 0)
        var start: CFTimeInterval = 0
        /// By now every spring is within a fraction of a point of its target.
        var end: CFTimeInterval = 0

        func at(_ time: CFTimeInterval) -> Strip {
            var strip = self
            for key in strip.pills.keys {
                if time >= end { strip.pills[key]?.finish() } else { strip.pills[key]?.step(max(time - start, 0)) }
            }
            if time >= end { strip.pull.finish() } else { strip.pull.step(max(time - start, 0)) }
            return strip
        }
    }

    private struct Drag {
        var from: UUID
        var previous: UUID?
        var next: UUID?
        /// Workspaces moved: 1 is all the way to the next one.
        var travel: CGFloat = 0
        var pull: CGFloat = 0

        var target: UUID? { travel > 0 ? next : travel < 0 ? previous : nil }
    }

    private var strip = Strip()
    private var drag: Drag?
    private let views = NSHashTable<StripLayersView>.weakObjects()
    private var fade = Spring(value: 1, target: 1)
    /// New content fades in once after a switch; a swipe that hasn't switched yet moves only the strip.
    @Published private(set) var reveal: CGFloat = 1
    private var selected: UUID?
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval?
    /// The content has faded in during a swipe, which `settled` waits for.
    private var settlesAfterDrag = false
    /// Called when a switch has finished moving, for what can wait until then.
    var settled: () -> Void = {}
    /// True during a swipe and just after, so lifting a finger over a pill doesn't also tap it.
    private(set) var ignoresTaps = false
    /// Fades out as the selected one fades in, where its views are still there.
    private(set) var leaving: UUID?

    // MARK: The strip's layers

    func add(_ view: StripLayersView) { views.add(view) }
    func setPressed(_ id: UUID, _ isPressed: Bool) { views.allObjects.forEach { $0.setPressed(id, isPressed) } }
    private func moveViews() { views.allObjects.forEach { $0.move() } }

    var motion: (start: CFTimeInterval, end: CFTimeInterval) { (strip.start, strip.end) }

    func pose(at time: CFTimeInterval) -> StripPose {
        let now = strip.at(time)
        var pose = StripPose(expansions: now.pills.mapValues(\.value), pull: now.pull.value)
        if let drag {
            pose.pull += drag.pull
            if let target = drag.target {
                pose.expansions[drag.from, default: 0] -= abs(drag.travel)
                pose.expansions[target, default: 0] += abs(drag.travel)
            }
        }
        return pose
    }

    /// Restarts the springs from where they are now.
    private func rebase() {
        let now = CACurrentMediaTime()
        strip = strip.at(now)
        strip.pills = strip.pills.filter { $0.value.target != 0 || !$0.value.isSettled }
        strip.start = now
        strip.end = now + 1.6 * Motion.workspaceDuration
    }

    /// True when there is nothing to wait for. The caller then calls `settled` once its views follow.
    func select(_ id: UUID, animated: Bool) -> Bool {
        guard id != selected || !animated else { return false }
        foldDrag()
        let animates = animated && selected != nil && !Self.reducesMotion
        leaving = selected
        selected = id
        settlesAfterDrag = false
        guard animates else {
            strip = Strip(pills: [id: Spring(value: 1, target: 1)])
            moveViews()
            stop()
            fade.finish()
            reveal = 1
            return true
        }
        for key in strip.pills.keys { strip.pills[key]?.target = 0 }
        strip.pills[id, default: Spring(value: 0, target: 1)].target = 1
        moveViews()
        // Send the motion off now: building the new views holds up this thread, and would hold it up too.
        CATransaction.flush()
        fade = Spring(value: 0, target: 1)
        reveal = 0
        start()
        return false
    }

    // MARK: Swiping

    func beginSwipe(in ids: [UUID]) {
        guard let selected, let index = ids.firstIndex(of: selected) else { return }
        foldDrag()
        ignoresTaps = true
        drag = Drag(from: selected, previous: index > 0 ? ids[index - 1] : nil,
                    next: index + 1 < ids.count ? ids[index + 1] : nil)
        moveViews()
    }

    /// `distance` is how far the fingers move for one whole workspace.
    func swipe(_ translation: CGFloat, distance: CGFloat) {
        guard var drag else { return }
        let wasPastHalf = abs(drag.travel) > 0.5
        drag.travel = min(max(-translation / distance, -1), 1)
        drag.pull = 0
        if drag.target == nil {
            drag.travel = 0
            // Nothing that way: give a little, less the further it's pulled.
            drag.pull = translation / (1 + abs(translation) / 24) * 0.6
        }
        self.drag = drag
        moveViews()
        if (abs(drag.travel) > 0.5) != wasPastHalf { Self.tick() }
    }

    /// The workspace to switch to, or nil after springing back.
    func endSwipe(velocity: CGFloat, distance: CGFloat, cancelled: Bool = false) -> UUID? {
        guard let drag else { return nil }
        let speed = min(max(-velocity / distance, -8), 8)
        let projected = drag.travel + speed * 0.15
        let commits = !cancelled && abs(projected) > 0.5 && projected * drag.travel > 0
        let target = commits ? drag.target : nil
        foldDrag(speed: cancelled ? 0 : speed)
        moveViews()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            if self?.drag == nil { self?.ignoresTaps = false }
        }
        if target == nil, settlesAfterDrag {
            settlesAfterDrag = false
            settled()
        }
        return target
    }

    /// Hands the swipe's position and speed to the springs.
    private func foldDrag(speed: CGFloat = 0) {
        rebase()
        guard let drag else { return }
        strip.pull.value += drag.pull
        if let target = drag.target {
            let distance = abs(drag.travel), rate = drag.travel > 0 ? speed : -speed
            strip.pills[drag.from, default: Spring(value: 1, target: 1)].value -= distance
            strip.pills[drag.from]?.velocity -= rate
            strip.pills[target, default: Spring(value: 0, target: 0)].value += distance
            strip.pills[target]?.velocity += rate
        }
        self.drag = nil
    }

    // MARK: The content's fade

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
            self.finish()
        }
    }

    private func stop() {
        link?.invalidate()
        link = nil
    }

    private func finish() {
        stop()
        fade.finish()
        reveal = 1
        if drag == nil { settled() } else { settlesAfterDrag = true }
    }

    @objc private func frame(_ link: CADisplayLink) {
        // A slow frame, such as the one that builds the new workspace's views, delays the fade
        // instead of skipping part of it.
        let elapsed = min(max(link.timestamp - (lastFrame ?? link.timestamp), 1.0 / 240), 1.0 / 30)
        lastFrame = link.timestamp
        fade.step(CGFloat(elapsed))
        if fade.isSettled { finish() } else { reveal = fade.value }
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
