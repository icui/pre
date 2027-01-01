import QuartzCore
import SwiftUI
#if os(iOS)
import UIKit
typealias StripPlatformView = UIView
#else
import AppKit
typealias StripPlatformView = NSView
#endif

/// What the strip's layers draw. The switcher adds where they are.
struct StripContent: Equatable {
    struct Pill: Equatable {
        let id: UUID
        let name: String
        let symbol: String
        let color: Color.Resolved
        let isUnread: Bool
        let textWidth: CGFloat
    }

    var pills: [Pill]
    var width: CGFloat
    var fill: Color.Resolved
    var secondary: Color.Resolved
    var scale: CGFloat
    /// Redraws the names when the text size changes.
    var fontSize: CGFloat
}

/// The strip's pills as Core Animation layers. The system's render server moves them, so they keep moving
/// while the main thread builds the next workspace's views.
final class StripLayersView: StripPlatformView {
    private final class PillLayers {
        let container = CALayer()
        let color = CALayer()
        let icon = CALayer()
        let whiteIcon = CALayer()
        let textClip = CALayer()
        let text = CALayer()
        var all: [CALayer] { [container, color, icon, whiteIcon, textClip, text] }

        init() {
            container.masksToBounds = true
            container.cornerRadius = StripMetrics.height / 2
            textClip.masksToBounds = true
            for layer in [container, color, textClip, text] { layer.anchorPoint = CGPoint(x: 0, y: 0.5) }
            for layer in [icon, whiteIcon] { layer.contentsGravity = .center }
            text.contentsGravity = .left
            textClip.addSublayer(text)
            for layer in [color, icon, whiteIcon, textClip] { container.addSublayer(layer) }
        }
    }

    /// One animated value of one layer, as a function of the strip's pose.
    private struct Track {
        let layer: CALayer
        let key: String
        let value: (StripPose, StripLayout) -> Any
    }

    private let strip = CALayer()
    private let edges = CAGradientLayer()
    private let more = PillLayers()
    private var pills: [UUID: PillLayers] = [:]
    private var content: StripContent?
    private weak var switcher: WorkspaceSwitcher?

    override init(frame: CGRect) {
        super.init(frame: frame)
        #if os(iOS)
        isUserInteractionEnabled = false
        layer.addSublayer(strip)
        #else
        wantsLayer = true
        layer?.addSublayer(strip)
        #endif
        strip.anchorPoint = .zero
        strip.mask = edges
        strip.addSublayer(more.container)
        edges.anchorPoint = .zero
        edges.startPoint = CGPoint(x: 0, y: 0.5)
        edges.endPoint = CGPoint(x: 1, y: 0.5)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    #endif

    func update(_ content: StripContent, switcher: WorkspaceSwitcher) {
        if self.switcher !== switcher {
            self.switcher = switcher
            switcher.add(self)
        } else if self.content == content { return }
        self.content = content
        withoutActions { draw(content) }
        move()
    }

    func setPressed(_ id: UUID, _ isPressed: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(isPressed ? 0.05 : 0.2)
        pills[id]?.container.opacity = isPressed ? 0.7 : 1
        CATransaction.commit()
    }

    private func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    // MARK: Drawing

    private func draw(_ content: StripContent) {
        let height = StripMetrics.height, width = max(content.width, 1)
        strip.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        edges.bounds = strip.bounds
        edges.locations = [0, 14 / width, 1 - 14 / width, 1].map { NSNumber(value: Double($0)) }
        for (id, old) in pills where !content.pills.contains(where: { $0.id == id }) {
            old.container.removeFromSuperlayer()
            pills[id] = nil
        }
        let iconSize = CGSize(width: StripMetrics.iconWidth + 8, height: height)
        for pill in content.pills {
            let layers = pills[pill.id] ?? PillLayers()
            if pills[pill.id] == nil {
                pills[pill.id] = layers
                strip.addSublayer(layers.container)
            }
            layers.container.backgroundColor = content.fill.cgColor
            layers.color.backgroundColor = pill.color.cgColor
            for (layer, tint) in [(layers.icon, Color(content.secondary)), (layers.whiteIcon, .white)] {
                set(layer, StripImages.icon(pill.symbol, isUnread: pill.isUnread, tint: tint, size: iconSize, scale: content.scale), content.scale)
                layer.bounds.size = iconSize
            }
            set(layers.text, StripImages.text(pill.name, width: pill.textWidth, fontSize: content.fontSize, scale: content.scale), content.scale)
            layers.text.bounds.size = CGSize(width: pill.textWidth, height: height)
            layers.text.position = CGPoint(x: 0, y: height / 2)
        }
        more.container.backgroundColor = content.fill.cgColor
        more.container.bounds.size = CGSize(width: StripMetrics.collapsed, height: height)
        more.icon.bounds.size = iconSize
        more.icon.position = CGPoint(x: StripMetrics.collapsed / 2, y: height / 2)
        set(more.icon, StripImages.icon("ellipsis", isUnread: false, tint: Color(content.secondary), size: iconSize, scale: content.scale), content.scale)
    }

    private func set(_ layer: CALayer, _ image: CGImage?, _ scale: CGFloat) {
        layer.contents = image
        layer.contentsScale = scale
    }

    // MARK: Moving

    /// Puts every layer where the switcher is now, with the rest of its motion as keyframes. They have an
    /// absolute start, so the layers of a new window continue exactly where the old ones were.
    func move() {
        guard let content, let switcher, content.width > 0 else { return }
        let tracks = tracks(content)
        func layout(_ pose: StripPose) -> StripLayout {
            StripLayout(textWidths: content.pills.map(\.textWidth), expansions: content.pills.map { pose.expansion($0.id) }, width: content.width)
        }
        let motion = switcher.motion
        let isMoving = CACurrentMediaTime() < motion.end
        let final = switcher.pose(at: isMoving ? motion.end : CACurrentMediaTime())
        let finalLayout = layout(final)
        let steps = 60
        let poses = isMoving ? (0...steps).map { step -> (StripPose, StripLayout) in
            let pose = switcher.pose(at: motion.start + (motion.end - motion.start) * Double(step) / Double(steps))
            return (pose, layout(pose))
        } : []
        withoutActions {
            for track in tracks {
                track.layer.setValue(track.value(final, finalLayout), forKeyPath: track.key)
                guard isMoving else {
                    track.layer.removeAnimation(forKey: track.key)
                    continue
                }
                let animation = CAKeyframeAnimation(keyPath: track.key)
                animation.values = poses.map { track.value($0.0, $0.1) }
                animation.duration = motion.end - motion.start
                animation.beginTime = track.layer.convertTime(motion.start, from: nil)
                #if os(iOS)
                animation.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                #endif
                track.layer.add(animation, forKey: track.key)
            }
        }
    }

    private func tracks(_ content: StripContent) -> [Track] {
        typealias M = StripMetrics
        let middle = M.height / 2
        func point(_ x: CGFloat) -> Any {
            #if os(iOS)
            NSValue(cgPoint: CGPoint(x: x, y: middle))
            #else
            NSValue(point: CGPoint(x: x, y: middle))
            #endif
        }
        func rect(_ width: CGFloat) -> Any {
            let rect = CGRect(x: 0, y: 0, width: max(width, 0), height: M.height)
            #if os(iOS)
            return NSValue(cgRect: rect)
            #else
            return NSValue(rect: rect)
            #endif
        }
        var tracks: [Track] = []
        for (index, pill) in content.pills.enumerated() {
            guard let layers = pills[pill.id] else { continue }
            let id = pill.id, text = pill.textWidth
            func iconX(_ pose: StripPose, _ layout: StripLayout) -> CGFloat {
                let e = pose.expansion(id)
                return (layout.widths[index] - M.iconWidth - (M.spacing + text) * e) / 2
            }
            tracks += [
                Track(layer: layers.container, key: "position") { point($1.x[index] - $1.scroll + $0.pull) },
                Track(layer: layers.container, key: "bounds") { rect($1.widths[index]) },
                Track(layer: layers.color, key: "position") { _, _ in point(0) },
                Track(layer: layers.color, key: "bounds") { rect($1.widths[index]) },
                Track(layer: layers.color, key: "opacity") { pose, _ in Double(pose.expansion(id)) },
                Track(layer: layers.icon, key: "position") { point(iconX($0, $1) + M.iconWidth / 2) },
                Track(layer: layers.icon, key: "opacity") { pose, _ in Double(1 - pose.expansion(id)) },
                Track(layer: layers.whiteIcon, key: "position") { point(iconX($0, $1) + M.iconWidth / 2) },
                Track(layer: layers.whiteIcon, key: "opacity") { pose, _ in Double(pose.expansion(id)) },
                // The name keeps its size and is uncovered as the pill grows.
                Track(layer: layers.textClip, key: "position") { point(iconX($0, $1) + M.iconWidth + M.spacing * $0.expansion(id)) },
                Track(layer: layers.textClip, key: "bounds") { pose, _ in rect(text * pose.expansion(id)) },
                Track(layer: layers.textClip, key: "opacity") { pose, _ in Double(pose.expansion(id) * pose.expansion(id)) },
            ]
        }
        tracks.append(Track(layer: more.container, key: "position") { point($1.moreX - $1.scroll + $0.pull) })
        // Pills fade out where more of the strip continues.
        tracks.append(Track(layer: edges, key: "colors") { _, layout in
            func edge(_ hidden: CGFloat) -> CGColor { CGColor(gray: 0, alpha: 1 - min(max(hidden / 16, 0), 1)) }
            return [edge(layout.scroll), CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 1),
                    edge(layout.total - content.width - layout.scroll)]
        })
        return tracks
    }
}

/// Icons and names as images, kept so a new window's strip doesn't draw them again mid-switch.
@MainActor private enum StripImages {
    private struct Key: Hashable {
        let text: String, isUnread: Bool, tint: Color?, size: CGSize, fontSize: CGFloat, scale: CGFloat
        func hash(into hasher: inout Hasher) {
            hasher.combine(text)
            hasher.combine(size.width)
        }
    }
    private static var images: [Key: CGImage] = [:]

    static func icon(_ symbol: String, isUnread: Bool, tint: Color, size: CGSize, scale: CGFloat) -> CGImage? {
        image(Key(text: symbol, isUnread: isUnread, tint: tint, size: size, fontSize: 0, scale: scale)) {
            PillIcon(symbol: symbol, isUnread: isUnread).foregroundStyle(tint).frame(width: size.width, height: size.height)
        }
    }

    static func text(_ name: String, width: CGFloat, fontSize: CGFloat, scale: CGFloat) -> CGImage? {
        guard width > 0 else { return nil }
        let size = CGSize(width: width, height: StripMetrics.height)
        return image(Key(text: name, isUnread: false, tint: nil, size: size, fontSize: fontSize, scale: scale)) {
            Text(name).font(.system(size: fontSize, weight: .medium)).lineLimit(1).foregroundStyle(.white)
                .frame(width: size.width, height: size.height, alignment: .leading)
        }
    }

    private static func image(_ key: Key, @ViewBuilder _ view: () -> some View) -> CGImage? {
        if let image = images[key] { return image }
        let renderer = ImageRenderer(content: view())
        renderer.scale = key.scale
        let image = renderer.cgImage
        // A resize draws shortened names at many widths.
        if images.count > 200 { images.removeAll() }
        images[key] = image
        return image
    }
}

#if os(iOS)
struct StripLayers: UIViewRepresentable {
    let content: StripContent
    let switcher: WorkspaceSwitcher
    func makeUIView(context: Context) -> StripLayersView { StripLayersView(frame: .zero) }
    func updateUIView(_ view: StripLayersView, context: Context) { view.update(content, switcher: switcher) }
}
#else
struct StripLayers: NSViewRepresentable {
    let content: StripContent
    let switcher: WorkspaceSwitcher
    func makeNSView(context: Context) -> StripLayersView { StripLayersView(frame: .zero) }
    func updateNSView(_ view: StripLayersView, context: Context) { view.update(content, switcher: switcher) }
}
#endif
