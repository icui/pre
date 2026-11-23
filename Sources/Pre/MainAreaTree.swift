import AppKit
import EditorCore
import SwiftUI
import UniformTypeIdentifiers

/// Smart entries dragged from the sidebar to a view carry their ID under this type, which is
/// private to Pre: `NSTextView` accepts plain-text drops itself and would insert the ID.
extension UTType {
    static let preSmartEntry = UTType(exportedAs: "com.pre.smart-entry", conformingTo: .data)
}

/// Lay out stable sibling cards from the saved split tree. Splitting beside an editor
/// changes its rectangle without recreating its AppKit host.
struct MainAreaTree: View {
    @ObservedObject var model: WorkspaceWindowModel
    let controller: SwipeController
    @ObservedObject var popupState: SwipeController.PopupState
    @ObservedObject var layoutState: SwipeController.LayoutState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @StateObject private var sizes = DividerSizes()
    private static let minimizeFadeEndFraction = 0.55

    /// Avoid `CGRect.null` (`inf, inf`) before `mainAreaFrame` is measured or in tiny windows.
    private var innerArea: CGRect {
        let frame = layoutState.mainAreaFrame
        let side: CGFloat = 10, top: CGFloat = 6, bottom: CGFloat = 10
        guard frame.width > side * 2, frame.height > top + bottom else {
            return CGRect(origin: frame.origin, size: .zero)
        }
        return CGRect(x: frame.minX + side, y: frame.minY + top,
                      width: frame.width - side * 2, height: frame.height - top - bottom)
    }

    var body: some View {
        let area = innerArea
        let geometry = SplitGeometry(root: model.layout.root, size: area.size, fractions: sizes.fractions)
        let popup = popupState.popup
        let panes = geometry.panes.map {
            Card(id: $0.entry, entryID: $0.entry, view: $0.id, frame: $0.frame.offsetBy(dx: area.minX, dy: area.minY))
        }
        let opening = reduceMotion || popup != nil ? nil : popupState.paneOpening
        let cards = panes.filter { popup?.keepsView == true || $0.entryID != popup?.entry.id } + (popup.map { [popupCard($0, area: area)] } ?? [])
        ZStack(alignment: .topLeading) {
            let main = layoutState.mainAreaFrame
            Color.clear
                .frame(width: main.width, height: main.height)
                .contentShape(Rectangle())
                .onTapGesture { model.escape() }
                .position(x: main.midX, y: main.midY)
                .zIndex(-3)
            if geometry.panes.isEmpty, !area.isEmpty {
                MainArea(entry: nil, model: model)
                    .frame(width: area.size.width, height: area.size.height)
                    .contentShape(Rectangle())
                    .overlay {
                        if model.dropTarget != nil {
                            Rectangle().fill(ViewLeaf.dropFill).allowsHitTesting(false)
                        }
                    }
                    .onDrop(of: [.preSmartEntry], delegate: ViewDropDelegate(view: nil, size: area.size, model: model, controller: controller))
                    .position(x: area.midX, y: area.midY)
            }
            if let popup {
                Color.black.opacity(popup.isDragging ? 0 : 0.12 * popup.floatFraction)
                    .contentShape(.rect)
                    .allowsHitTesting(popup.isPresented)
                    .onTapGesture { model.escape() }
                    .zIndex(popup.isDragging ? -2 : 1)
            }
            ForEach(cards) { card in
                let floating = card.view == nil ? popup : nil
                let openingWithCA = !reduceMotion && floating?.isOpeningWithCA == true
                let openingPane = opening?.entry.id == card.entryID
                let draggingThisPopup = floating?.isDragging == true
                let allowBackgroundHits = popup == nil || popup?.isDismissing == true || popup?.isDragging == true
                // Standard SwiftUI card motion drives docked views, expanding a popup to a view,
                // pane-to-popup transitions, and settled popups. While opening from a sidebar row
                // via Core Animation (`openingWithCA`), hold the live SwiftUI card quietly at its
                // resting target frame so it is pre-warmed for a zero-flash handoff.
                PopupMotion(fraction: openingWithCA ? 1 : (floating?.fraction ?? 1),
                            paneFraction: openingWithCA ? 0 : (floating?.paneFraction ?? 1)) { fraction, paneFraction in
                    let animated = floating.map { popup -> SwipeController.Popup in
                        var popup = popup
                        popup.fraction = fraction
                        popup.paneFraction = paneFraction
                        return popup
                    }
                    let frame = animated.map { popupCard($0, area: area).frame } ?? card.frame
                    ViewLeaf(view: card.view, entry: floating?.entry ?? model.entry(id: card.entryID),
                             model: model, controller: controller, popup: animated,
                             fraction: reduceMotion ? 1 : min(max(animated?.fraction ?? 1, 0), 1),
                             paneFraction: animated?.paneFraction ?? 1,
                             deferNativeEditor: openingWithCA || openingPane)
                        // Fade the whole minimizing pane before it reaches the sidebar row.
                        .opacity(floating?.fixedTarget != nil ? PopupHandoff.ramp(fraction, Self.minimizeFadeEndFraction, 1) : 1)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                }
                    .opacity((draggingThisPopup || openingWithCA || openingPane) ? 0 : (reduceMotion ? min(floating?.fraction ?? 1, 1) : 1))
                    .allowsHitTesting(floating?.isPresented ?? allowBackgroundHits)
                    .transition(floating != nil || openingPane ? .identity : (reduceMotion ? .opacity : .scale(scale: Motion.paneInsertionScale).combined(with: .opacity)))
                    // Keep the focused destination above its neighbors as the popup lands; drop a dragged popup behind views so every drop zone underneath is reachable.
                    .zIndex(draggingThisPopup ? -1 : (floating != nil ? 2 : (card.view == model.layout.focusedView ? 0.5 : 0)))
            }
            if let popup, popup.isOpeningWithCA, !reduceMotion {
                let target = controller.targetFrame(for: popup)
                let visual = popupCard(popup, area: area).frame
                let presentation = PopupOpenPresentation(
                    popupID: popup.id,
                    sourceFrame: popup.sourceFrame,
                    restingFrame: target,
                    visualFrame: visual,
                    fraction: min(max(popup.fraction, 0), 1),
                    isTracking: popup.isTracking,
                    isDismissing: popup.isDismissing,
                    motion: popup.motion
                )
                CoreAnimationCardOpener(
                    entry: popup.entry,
                    presentation: presentation,
                    peekMode: popup.peekMode,
                    model: model,
                    controller: controller
                )
                .id(popup.id)
                .frame(width: target.width, height: target.height)
                .position(x: target.midX, y: target.midY)
                .transaction { $0.animation = nil }
                .allowsHitTesting(false)
                .zIndex(2.5)
            }
            if let opening, let pane = panes.first(where: { $0.entryID == opening.entry.id }) {
                let target = pane.frame
                let start = opening.startFrame(for: target)
                CoreAnimationCardOpener(entry: opening.entry, presentation: PopupOpenPresentation(
                    isPane: true, popupID: opening.id, sourceFrame: start, restingFrame: target,
                    visualFrame: target, fraction: 1, isTracking: false, isDismissing: false,
                    motion: .init(id: 1, kind: .paneOpen)
                ), model: model, controller: controller)
                .id(opening.id)
                .frame(width: target.width, height: target.height)
                .position(x: target.midX, y: target.midY)
                .transaction { $0.animation = nil }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.identity)
                .onChange(of: target) { controller.finishPaneOpening(id: opening.id) }
                .onDisappear { controller.finishPaneOpening(id: opening.id) }
                .zIndex(1)
            }
            if let popup, !reduceMotion, popup.hasRowSource, popup.fraction < 1 {
                PopupRowLabel(popup: popup, frame: popupCard(popup, area: area).frame, target: controller.targetFrame(for: popup))
                    .zIndex(3)
            }
            ForEach(geometry.dividers) { divider in
                Color.clear
                    .frame(width: divider.frame.width, height: divider.frame.height)
                    .contentShape(Rectangle())
                    .pointerStyle(divider.horizontal ? .columnResize : .rowResize)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("splitArea"))
                        .onChanged { drag in
                            let point = CGPoint(x: drag.location.x - area.minX, y: drag.location.y - area.minY)
                            sizes.fractions[divider.id] = divider.fraction(at: point)
                        })
                    .accessibilityElement()
                    .accessibilityLabel(divider.horizontal ? "Horizontal split divider" : "Vertical split divider")
                    .accessibilityAdjustableAction { direction in
                        let center = CGPoint(x: divider.frame.midX, y: divider.frame.midY)
                        sizes.fractions[divider.id] = divider.fraction(at: center) + (direction == .increment ? 0.05 : -0.05)
                    }
                    .position(x: area.minX + divider.frame.midX, y: area.minY + divider.frame.midY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(name: "splitArea")
        .animation(reduceMotion ? nil : (opening == nil ? Motion.layout : Motion.paneOpen), value: model.layout.root)
        .onChange(of: Dictionary(panes.map { ($0.entryID, $0.frame) }, uniquingKeysWith: { first, _ in first }), initial: true) { _, frames in

            controller.paneFrames = frames
        }
        .onChange(of: model.area) {
            if model.area.popup == nil {
                let live = Set(geometry.dividers.map(\.id))
                sizes.fractions = sizes.fractions.filter { live.contains($0.key) }
            }
        }
    }

    private struct Card: Identifiable {
        let id: String
        let entryID: SmartEntry.ID
        let view: MainAreaLayout.ViewID?
        let frame: CGRect
    }

    private func popupCard(_ popup: SwipeController.Popup, area: CGRect) -> Card {
        let cardID = popup.keepsView ? "peek:\(popup.entry.id)" : popup.entry.id
        let target = controller.targetFrame(for: popup)
        if reduceMotion {
            // Under Reduce Motion, avoid teleporting a pane mid-swipe before the gesture commits.
            if popup.startedFromPane, popup.isTracking, let pane = projectedPaneFrame(in: area) {
                return Card(id: cardID, entryID: popup.entry.id, view: nil, frame: pane)
            }
            return Card(id: cardID, entryID: popup.entry.id, view: nil, frame: target)
        }
        let source = popup.sourceFrame
        var frame = interpolate(source, target, popup.fraction)
        if popup.fixedTarget != nil {
            // Keep sliding toward the row, but finish the shrink when the pane becomes invisible.
            let progress = min(max((1 - popup.fraction) / (1 - Self.minimizeFadeEndFraction), 0), 1)
            let scale = 1 - 0.5 * progress
            let size = CGSize(width: target.width * scale, height: target.height * scale)
            frame = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                           width: size.width, height: size.height)
        }
        if popup.paneFraction > 0, let pane = projectedPaneFrame(in: area) {
            frame = interpolate(target, pane, popup.paneFraction)
        }
        return Card(id: cardID, entryID: popup.entry.id, view: nil, frame: frame)
    }

    private func projectedPaneFrame(in area: CGRect) -> CGRect? {
        guard !area.isEmpty else { return nil }
        var preview = model.area
        guard let view = preview.expandPopup() else { return nil }
        let geometry = SplitGeometry(root: preview.layout.root, size: area.size, fractions: sizes.fractions)
        return geometry.panes.first(where: { $0.id == view })?.frame.offsetBy(dx: area.minX, dy: area.minY)
    }

    /// Linear between the two frames; beyond 1 it keeps growing about the target's center.
    private func interpolate(_ a: CGRect, _ b: CGRect, _ t: Double) -> CGRect {
        if t > 1 {
            return b.insetBy(dx: -b.width * (t - 1) / 2, dy: -b.height * (t - 1) / 2)
        }
        func mix(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * t }
        return CGRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY),
                      width: mix(a.width, b.width), height: mix(a.height, b.height))
    }
}

/// Hands its content the animation's interpolated popup fractions on every frame, so the
/// content is laid out (not just drawn) at each intermediate size.
private struct PopupMotion<Content: View>: View, Animatable {
    var fraction: Double
    var paneFraction: Double
    @ViewBuilder let content: (Double, Double) -> Content

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(fraction, paneFraction) }
        set { fraction = newValue.first; paneFraction = newValue.second }
    }

    var body: some View { content(fraction, paneFraction) }
}

private final class DividerSizes: ObservableObject {
    @Published var fractions: [SplitGeometry.Divider.ID: CGFloat] = [:]
}

private struct ViewLeaf: View {
    let view: MainAreaLayout.ViewID?
    let entry: SmartEntry?
    @ObservedObject var model: WorkspaceWindowModel

    let controller: SwipeController
    let popup: SwipeController.Popup?
    let fraction: Double
    let paneFraction: Double
    var deferNativeEditor: Bool = false

    static let dropFill = Color.accentColor.opacity(0.22)

    var body: some View {
        let isFloatingPopup = popup != nil && popup?.fixedTarget == nil
        GeometryReader { proxy in
            EntryCard(entry: entry, isPopup: isFloatingPopup, fraction: fraction,
                      paneFraction: isFloatingPopup ? paneFraction : 1,
                      size: proxy.size,
                      fullSize: popup.flatMap { $0.paneFraction == 0 ? controller.targetFrame(for: $0).size : nil } ?? proxy.size,
                      deferNativeEditor: deferNativeEditor,
                      peekMode: popup?.peekMode,
                      close: { if let view { model.requestCloseView(view) } else { controller.dismissPopup() } },
                      minimize: (!isFloatingPopup && entry != nil) ? { if let entry { controller.minimizeView(entry) } } : nil,
                      expand: isFloatingPopup ? { controller.expandPopup() } : nil,
                      beginDrag: isFloatingPopup ? { controller.beginPopupDrag() } : {},
                      endDrag: isFloatingPopup ? { controller.endPopupDrag() } : {})
                .overlay {
                    RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius)
                        .strokeBorder(Color.accentColor, lineWidth: 1)
                        .opacity(hasKeyFocus(in: proxy.frame(in: .global)) ? 0.65 : 0)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .overlay { dropHighlight(size: proxy.size) }
                .onDrop(of: popup == nil ? [.preSmartEntry] : [], delegate: ViewDropDelegate(view: view, size: proxy.size, model: model, controller: controller))
        }
        .background(FocusOnClick {
            guard let view, entry?.kind != .home,
                  controller.popup == nil || controller.popup?.isDismissing == true else { return false }
            model.focusView(view)
            return true
        } escape: { model.escape() })
    }

    /// The focused view shows its ring only while it takes the keys, so the ring shows with a
    /// single view too, and goes when Escape (or a click in the sidebar or the input box)
    /// moves the keys elsewhere.
    private func hasKeyFocus(in frame: CGRect) -> Bool {
        guard let view, model.layout.focusedView == view, let key = model.keyResponderFrame else { return false }
        // The popup floats over the views and takes the keys while it is up; its editor can
        // sit inside the focused view's frame, which would otherwise light that view's ring.
        if let popup = controller.popup, !popup.isDismissing { return false }
        return frame.contains(CGPoint(x: key.midX, y: key.midY))
    }

    @ViewBuilder
    private func dropHighlight(size: CGSize) -> some View {
        if let view, let target = model.dropTarget, target.view == view {
            let bounds = CGRect(origin: .zero, size: size)
            let rect: CGRect = switch target.zone {
            case .replace: bounds
            case let .split(edge):
                // Top-left origin, so the top edge is `minYEdge`.
                bounds.divided(atDistance: edge == .left || edge == .right ? size.width / 2 : size.height / 2,
                               from: edge.rectEdge).slice
            }
            // Round only the corners the highlight shares with the view, so it follows the card's shape.
            let r = PopupMetrics.cornerRadius
            let shape: UnevenRoundedRectangle = switch target.zone {
            case .replace: UnevenRoundedRectangle(cornerRadii: .init(topLeading: r, bottomLeading: r, bottomTrailing: r, topTrailing: r))
            case .split(.left): UnevenRoundedRectangle(cornerRadii: .init(topLeading: r, bottomLeading: r))
            case .split(.right): UnevenRoundedRectangle(cornerRadii: .init(bottomTrailing: r, topTrailing: r))
            case .split(.top): UnevenRoundedRectangle(cornerRadii: .init(topLeading: r, topTrailing: r))
            case .split(.bottom): UnevenRoundedRectangle(cornerRadii: .init(bottomLeading: r, bottomTrailing: r))
            }
            shape
                .fill(Self.dropFill)
                .overlay { shape.strokeBorder(Color.accentColor, lineWidth: 2) }
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
        }
    }
}

private extension MainAreaLayout.Edge {
    var rectEdge: CGRectEdge {
        switch self {
        case .left: .minXEdge
        case .right: .maxXEdge
        case .top: .minYEdge
        case .bottom: .maxYEdge
        }
    }
}

private struct ViewDropDelegate: DropDelegate {
    let view: MainAreaLayout.ViewID?
    let size: CGSize
    let model: WorkspaceWindowModel
    let controller: SwipeController

    func validateDrop(info: DropInfo) -> Bool { return info.hasItemsConforming(to: [.preSmartEntry]) }

    /// The dragged entry, read from the drag pasteboard: the drop's item providers only load
    /// asynchronously, too late for the hover highlight.
    private var draggedEntry: SmartEntry.ID? {
        NSPasteboard(name: .drag).data(forType: .init(UTType.preSmartEntry.identifier))
            .flatMap { String(data: $0, encoding: .utf8) }
    }

    private func zone(_ info: DropInfo) -> DropZone {
        guard let view else { return DropZone.zone(at: info.location, in: size) }
        return DropZone.zone(dragging: draggedEntry, over: view, in: model.layout, at: info.location, size: size)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let zone = zone(info)
        if model.dropTarget?.view != view || model.dropTarget?.zone != zone {
            model.dropTarget = (view, zone)
        }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        if model.dropTarget?.view == view { model.dropTarget = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        let zone = zone(info)
        model.dropTarget = nil
        if let id = draggedEntry {
            let mode = controller.popup?.entry.id == id ? controller.popup?.peekMode : nil
            model.drop(entryID: id, on: view, zone: zone, committingMode: mode)
            if controller.popup?.entry.id == id { controller.clearPopup() }
            return true
        }
        guard let provider = info.itemProviders(for: [.preSmartEntry]).first else { return false }
        let view = view
        let model = model
        let controller = controller
        provider.loadDataRepresentation(forTypeIdentifier: UTType.preSmartEntry.identifier) { data, _ in
            guard let data, let id = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async {
                let mode = controller.popup?.entry.id == id ? controller.popup?.peekMode : nil
                model.drop(entryID: id, on: view, zone: zone, committingMode: mode)
                if controller.popup?.entry.id == id { controller.clearPopup() }
            }
        }
        return true
    }
}

/// Reports a left mouse-down inside its bounds without consuming it, so clicking in any
/// content (including AppKit text views) focuses the view.
private struct FocusOnClick: NSViewRepresentable {
    /// Focuses the view; false when the click belongs to something above it (the popup).
    let action: () -> Bool
    /// Escape while this view holds the keys: closes a popup, or lets go of the keys.
    var escape: () -> Void = {}

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.action = action
        view.escape = escape
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.action = action
        view.escape = escape
    }

    final class MonitorView: NSView {
        var action: (() -> Bool)?
        nonisolated(unsafe) private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated {
                    if let self, let window = self.window, event.window === window {
                        let point = self.convert(event.locationInWindow, from: nil)
                        if self.bounds.contains(point) {
                            guard self.action?() == true else { return }
                            // After the click is handled: if nothing inside the view took the
                            // keys (Home, blank space), this view takes them, so the view shows
                            // as focused and Escape works the same everywhere.
                            DispatchQueue.main.async { [weak self] in self?.takeKeysUnlessInside() }
                        }
                    }
                }
                return event
            }
        }

        private func takeKeysUnlessInside() {
            guard let window else { return }
            var responder = window.firstResponder
            if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
                responder = field
            }
            if let view = responder as? NSView, view !== self, view !== window.contentView {
                let rect = convert(view.convert(view.visibleRect, to: nil), from: nil)
                if bounds.contains(CGPoint(x: rect.midX, y: rect.midY)) { return }
            }
            window.makeFirstResponder(self)
        }

        override var acceptsFirstResponder: Bool { true }

        /// Escape gives the keys back to the window, so nothing in the main area takes them.
        var escape: (() -> Void)?
        override func cancelOperation(_ sender: Any?) { escape?() }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

/// The sides an entry can open beside the focused view, for the sidebar row's context menu.
/// The selected entry is always the focused view's, so there is no menu bar equivalent.
enum SplitSides {
    static let all: [(title: String, edge: MainAreaLayout.Edge)] = [
        ("Open to the Right", .right), ("Open to the Left", .left),
        ("Open Above", .top), ("Open Below", .bottom),
    ]
}
