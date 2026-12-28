import EditorCore
import Foundation
import SwiftUI

/// Fades and rect interpolation shared by popup and pane card transitions.
public enum PopupHandoff {
    /// 0 below `start`, 1 above `end`, smooth in between.
    public static func ramp(_ x: Double, _ start: Double, _ end: Double) -> Double {
        let t = min(max((x - start) / (end - start), 0), 1)
        return t * t * (3 - 2 * t)
    }

    public static func interpolate(_ a: CGRect, _ b: CGRect, _ t: Double) -> CGRect {
        func mix(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * t }
        return CGRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY),
                      width: mix(a.width, b.width), height: mix(a.height, b.height))
    }
}

/// Shared card metrics and stack layout geometry for Mac and iPad.
public enum PopupMetrics {
    public static let headerHeight: CGFloat = 44
    /// The header title's leading inset; the popup opens so the title lands on the row label.
    public static let titleInset: CGFloat = 12
    /// Header text and symbols keep the Mac's sizes on iPad, whose text styles are larger.
    public static let headerTitleFont = Font.system(size: 13, weight: .bold)
    public static let headerDetailFont = Font.system(size: 12)
    public static let headerControlFont = Font.system(size: 13)
    /// The open card's corner radius; at the row it starts near the selection pill's.
    public static let cornerRadius: CGFloat = 14
    /// Width of the sidebar row icon column (`SmartEntryRow` uses `.frame(width: 24)`).
    public static let sidebarIconWidth: CGFloat = 24
    /// Maximum number of recessed cards shown behind the active top popup (4 cards total).
    public static let maxVisibleRecessedDepth: Int = 3
    /// Fraction at which a minimizing pane finishes fading out while continuing to shrink.
    public static let minimizeFadeEndFraction: Double = 0.55

    /// Scale factor for a recessed popup at `depth >= 1` (`0.95^depth`).
    public static func stackScale(depth: Int, reduceMotion: Bool) -> CGFloat {
        (depth > 0 && !reduceMotion) ? CGFloat(pow(0.95, Double(depth))) : 1
    }

    /// Upward shift (negative Y) for a recessed popup at `depth >= 1`, clamped so the stack
    /// never clips above `bounds.minY + 6`.
    public static func stackYOffset(depth: Int, target: CGRect, bounds: CGRect) -> CGFloat {
        guard depth > 0 else { return 0 }
        let steps: [CGFloat] = [0, 16, 30, 42]
        let desired = depth < steps.count ? steps[depth] : steps.last!
        let availableAbove = max(0, target.minY - (bounds.minY + 6))
        if availableAbove >= desired { return -desired }
        return -(availableAbove * (desired / steps.last!))
    }

    /// Resting popup frame centered inside `bounds` with a comfortable margin.
    public static func popupFrame(
        in bounds: CGRect,
        margin: CGFloat = 24,
        maxWidth: CGFloat = 1120,
        maxHeight: CGFloat = 860
    ) -> CGRect {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        let width = max(0, min(bounds.width - 2 * margin, maxWidth))
        let height = max(0, min(bounds.height - 2 * margin, maxHeight))
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                      width: width, height: height)
    }

    /// Starting/ending inset frame for in-place popup zoom (96% of target).
    public static func inPlaceStartFrame(for target: CGRect) -> CGRect {
        target.insetBy(dx: target.width * 0.02, dy: target.height * 0.02)
    }

    /// Computes the animated card frame for floating popups, minimizing panes, and docked panes.
    public static func cardFrame(
        isFloatingPopup: Bool,
        isMinimizing: Bool,
        reduceMotion: Bool,
        fraction: Double,
        paneFraction: Double,
        sourceFrame: CGRect,
        targetFrame: CGRect,
        restingFrame: CGRect,
        sourcePaneFrame: CGRect?
    ) -> CGRect {
        guard isFloatingPopup || isMinimizing else { return restingFrame }
        if reduceMotion { return targetFrame }
        var rect = fraction == 1 ? targetFrame : PopupHandoff.interpolate(sourceFrame, targetFrame, fraction)
        if isMinimizing {
            let progress = min(max((1 - fraction) / (1 - minimizeFadeEndFraction), 0), 1)
            let scale = 1 - 0.5 * progress
            let size = CGSize(width: targetFrame.width * scale, height: targetFrame.height * scale)
            rect = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                          width: size.width, height: size.height)
        }
        if paneFraction > 0, let pane = sourcePaneFrame {
            rect = PopupHandoff.interpolate(targetFrame, pane, paneFraction)
        }
        return rect
    }
}

/// Monotonic spring command emitted when starting a Core Animation card transition.
public struct PopupMotionSpec: Equatable, Sendable {
    public var id: Int
    public var kind: Motion.SpringKind

    public init(id: Int = 0, kind: Motion.SpringKind = .none) {
        self.id = id
        self.kind = kind
    }
}

/// Minimal interface for computing recessed popup stack visibility and depth.
public protocol PopupStackItem: Identifiable where ID == UUID {
    var isDismissing: Bool { get }
    var floatFraction: Double { get }
}

/// Computes the visible popup stack (up to `maxRecessedDepth` cards behind the active top popup).
public enum PopupStackLayout {
    public struct VisibleItem<Item: PopupStackItem> {
        public let index: Int
        public let item: Item
        public let depth: Int

        public init(index: Int, item: Item, depth: Int) {
            self.index = index
            self.item = item
            self.depth = depth
        }
    }

    public static func visibleItems<Item: PopupStackItem>(
        from popups: [Item],
        maxRecessedDepth: Int = PopupMetrics.maxVisibleRecessedDepth
    ) -> (visible: [VisibleItem<Item>], top: Item?, backdropFloatFraction: Double) {
        let activePopups = popups.filter { !$0.isDismissing }
        let activeDepthByID: [UUID: Int] = Dictionary(uniqueKeysWithValues: activePopups.enumerated().map { index, item in
            (item.id, (activePopups.count - 1) - index)
        })
        let visible: [VisibleItem<Item>] = popups.enumerated().compactMap { index, item in
            if item.isDismissing { return VisibleItem(index: index, item: item, depth: 0) }
            let depth = activeDepthByID[item.id] ?? 0
            guard depth <= maxRecessedDepth else { return nil }
            return VisibleItem(index: index, item: item, depth: depth)
        }
        let backdropFloatFraction = popups.map(\.floatFraction).max() ?? 0
        return (visible, activePopups.last, backdropFloatFraction)
    }
}

/// Platform-specific decoration hook applied inside `CardMotionChrome` before outer scale/offset/position.
public protocol CardChromeDecorator {
    associatedtype Modifier: ViewModifier
    @MainActor func modifier(for size: CGSize) -> Modifier
}

public struct IdentityCardChromeDecorator: CardChromeDecorator {
    public init() {}

    @MainActor
    public func modifier(for size: CGSize) -> EmptyModifier {
        EmptyModifier()
    }
}

/// Animates card frame, radius, scale, shadow, and opacity around an opaque content child so
/// frame-driven animations (row-shrinking dismiss, pane minimize, pane-to-popup) never
/// re-evaluate the card's content per frame.
public struct CardMotionChrome<Decorator: CardChromeDecorator>: ViewModifier, Animatable {
    public var fraction: Double
    public var paneFraction: Double
    public let isFloatingPopup: Bool
    public let isMinimizing: Bool
    public let reduceMotion: Bool
    public let sourceFrame: CGRect
    public let targetFrame: CGRect
    public let restingFrame: CGRect
    public let sourcePaneFrame: CGRect?
    public let stackScale: CGFloat
    public let stackOffsetY: CGFloat
    public let depth: Int
    public let isDismissingInPlace: Bool
    public let isAnyPopupDragging: Bool
    public let hasFocusBorder: Bool
    public let accessibilityLabel: String
    public let onTapRecessed: (() -> Void)?
    public let decorator: Decorator

    public init(
        fraction: Double,
        paneFraction: Double,
        isFloatingPopup: Bool,
        isMinimizing: Bool,
        reduceMotion: Bool,
        sourceFrame: CGRect,
        targetFrame: CGRect,
        restingFrame: CGRect,
        sourcePaneFrame: CGRect?,
        stackScale: CGFloat,
        stackOffsetY: CGFloat,
        depth: Int,
        isDismissingInPlace: Bool,
        isAnyPopupDragging: Bool,
        hasFocusBorder: Bool,
        accessibilityLabel: String,
        onTapRecessed: (() -> Void)?,
        decorator: Decorator
    ) {
        self.fraction = fraction
        self.paneFraction = paneFraction
        self.isFloatingPopup = isFloatingPopup
        self.isMinimizing = isMinimizing
        self.reduceMotion = reduceMotion
        self.sourceFrame = sourceFrame
        self.targetFrame = targetFrame
        self.restingFrame = restingFrame
        self.sourcePaneFrame = sourcePaneFrame
        self.stackScale = stackScale
        self.stackOffsetY = stackOffsetY
        self.depth = depth
        self.isDismissingInPlace = isDismissingInPlace
        self.isAnyPopupDragging = isAnyPopupDragging
        self.hasFocusBorder = hasFocusBorder
        self.accessibilityLabel = accessibilityLabel
        self.onTapRecessed = onTapRecessed
        self.decorator = decorator
    }

    public nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(fraction, paneFraction) }
        set {
            fraction = newValue.first
            paneFraction = newValue.second
        }
    }

    public func body(content: Content) -> some View {
        let clampedFraction = reduceMotion ? 1 : min(max(fraction, 0), 1)
        let frame = PopupMetrics.cardFrame(
            isFloatingPopup: isFloatingPopup,
            isMinimizing: isMinimizing,
            reduceMotion: reduceMotion,
            fraction: fraction,
            paneFraction: paneFraction,
            sourceFrame: sourceFrame,
            targetFrame: targetFrame,
            restingFrame: restingFrame,
            sourcePaneFrame: sourcePaneFrame
        )
        let fullSize: CGSize = (isFloatingPopup || isMinimizing) && paneFraction == 0
            ? targetFrame.size
            : frame.size
        let radius = 6 + (PopupMetrics.cornerRadius - 6) * clampedFraction
        let rawScale = fullSize.width > 0 ? frame.width / fullSize.width : 1
        let contentScale = min(rawScale, 1)
        let surface = PopupHandoff.ramp(clampedFraction, 0, 0.25)
        let contentOpacity = PopupHandoff.ramp(clampedFraction, 0.1, 0.45)
        let floatWeight = isFloatingPopup ? (1 - min(max(paneFraction, 0), 1)) : 0
        let minimizeOpacity = isMinimizing ? PopupHandoff.ramp(fraction, PopupMetrics.minimizeFadeEndFraction, 1) : 1
        let cardScale: CGFloat = reduceMotion ? 1 : (isDismissingInPlace ? Motion.inPlacePopupScale : stackScale)
        let cardScaleAnchor: UnitPoint = isDismissingInPlace ? .center : .top

        let card = ZStack(alignment: .topLeading) {
            // Draw the drop shadow on a bare RoundedRectangle so Core Animation never
            // offscreen-renders or alpha-blurs the embedded content tree.
            RoundedRectangle(cornerRadius: radius)
                .fill(PaneColors.cardBackground.opacity(surface))
                .shadow(color: .black.opacity((0.10 + 0.12 * floatWeight) * clampedFraction),
                        radius: (3 + 13 * floatWeight) * clampedFraction,
                        y: (1 + 5 * floatWeight) * clampedFraction)
            content
                .frame(width: fullSize.width, height: fullSize.height)
                .scaleEffect(contentScale, anchor: .topLeading)
                .frame(width: frame.width, height: frame.height, alignment: rawScale > 1 ? .center : .topLeading)
                .opacity(contentOpacity)
                .clipShape(.rect(cornerRadius: radius))
            RoundedRectangle(cornerRadius: radius)
                .strokeBorder(PaneColors.separator, lineWidth: 0.5)
                .opacity(surface)
                .allowsHitTesting(false)
            RoundedRectangle(cornerRadius: radius)
                .strokeBorder(Color.accentColor, lineWidth: 1)
                .opacity(hasFocusBorder ? 0.65 : 0)
                .animation(reduceMotion ? nil : Motion.paneOpen, value: hasFocusBorder)
                .allowsHitTesting(false)
            if isFloatingPopup, depth > 0 {
                RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius)
                    .fill(Color.black.opacity(min(0.06 * Double(depth), 0.18)))
                    .allowsHitTesting(false)
                if !isAnyPopupDragging, let onTapRecessed {
                    RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius)
                        .fill(Color.clear)
                        .contentShape(RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius))
                        .onTapGesture(perform: onTapRecessed)
                }
            }
        }

        card
            .modifier(decorator.modifier(for: frame.size))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(accessibilityLabel)
            .scaleEffect(cardScale, anchor: cardScaleAnchor)
            .offset(y: isDismissingInPlace ? 0 : stackOffsetY)
            .animation(reduceMotion ? nil : Motion.spring, value: depth)
            .opacity(isDismissingInPlace ? 0 : minimizeOpacity)
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
    }
}

public extension CardMotionChrome where Decorator == IdentityCardChromeDecorator {
    init(
        fraction: Double,
        paneFraction: Double,
        isFloatingPopup: Bool,
        isMinimizing: Bool,
        reduceMotion: Bool,
        sourceFrame: CGRect,
        targetFrame: CGRect,
        restingFrame: CGRect,
        sourcePaneFrame: CGRect?,
        stackScale: CGFloat,
        stackOffsetY: CGFloat,
        depth: Int,
        isDismissingInPlace: Bool,
        isAnyPopupDragging: Bool = false,
        hasFocusBorder: Bool,
        accessibilityLabel: String,
        onTapRecessed: (() -> Void)?
    ) {
        self.init(
            fraction: fraction,
            paneFraction: paneFraction,
            isFloatingPopup: isFloatingPopup,
            isMinimizing: isMinimizing,
            reduceMotion: reduceMotion,
            sourceFrame: sourceFrame,
            targetFrame: targetFrame,
            restingFrame: restingFrame,
            sourcePaneFrame: sourcePaneFrame,
            stackScale: stackScale,
            stackOffsetY: stackOffsetY,
            depth: depth,
            isDismissingInPlace: isDismissingInPlace,
            isAnyPopupDragging: isAnyPopupDragging,
            hasFocusBorder: hasFocusBorder,
            accessibilityLabel: accessibilityLabel,
            onTapRecessed: onTapRecessed,
            decorator: IdentityCardChromeDecorator()
        )
    }
}
