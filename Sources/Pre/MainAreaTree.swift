import AppKit
import EditorCore
import SwiftUI
import UniformTypeIdentifiers

/// Smart entries dragged from the sidebar to a pane carry their ID under this type, which is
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

    fileprivate static let minimizeFadeEndFraction = 0.55
    /// Maximum number of recessed cards shown behind the active top popup (4 cards total).
    private static let maxVisibleRecessedDepth = 3

    /// Upward shift (negative Y) for a recessed popup at `depth >= 1`, clamped so the stack
    /// never clips above `bounds.minY + 6`.
    private static func stackYOffset(depth: Int, target: CGRect, bounds: CGRect) -> CGFloat {
        guard depth > 0 else { return 0 }
        let steps: [CGFloat] = [0, 16, 30, 42]
        let desired = depth < steps.count ? steps[depth] : steps.last!
        let availableAbove = max(0, target.minY - (bounds.minY + 6))
        if availableAbove >= desired { return -desired }
        return -(availableAbove * (desired / steps.last!))
    }

    /// Gap between the title bar and the panes; the title bar's drag strip covers it too.
    static let topInset: CGFloat = 6

    /// Avoid `CGRect.null` (`inf, inf`) before `mainAreaFrame` is measured or in tiny windows.
    private var innerArea: CGRect {
        let frame = layoutState.mainAreaFrame
        let side: CGFloat = 10, top = Self.topInset, bottom: CGFloat = 10
        guard frame.width > side * 2, frame.height > top + bottom else {
            return CGRect(origin: frame.origin, size: .zero)
        }
        return CGRect(x: frame.minX + side, y: frame.minY + top,
                      width: frame.width - side * 2, height: frame.height - top - bottom)
    }

    var body: some View {
        let area = innerArea
        let geometry = SplitGeometry(root: model.layout.root, size: area.size,
                                     fractions: model.layout.splitFractionsCGFloat)
        let popups = popupState.popups
        let activePopups = popups.filter { !$0.isDismissing }
        // A popup still waiting to zoom in doesn't push the stack back until its zoom starts.
        let stackedPopups = activePopups.filter { !$0.awaitsZoom }
        let activeDepthByID: [UUID: Int] = Dictionary(uniqueKeysWithValues: stackedPopups.enumerated().map { index, item in
            (item.id, (stackedPopups.count - 1) - index)
        })
        let visiblePopups: [(index: Int, popup: SwipeController.Popup, depth: Int)] = popups.enumerated().compactMap { index, item in
            if item.isDismissing { return (index, item, 0) }
            let depth = activeDepthByID[item.id] ?? 0
            guard depth <= Self.maxVisibleRecessedDepth else { return nil }
            return (index, item, depth)
        }
        let topPopup = activePopups.last
        let isAnyPopupDragging = topPopup?.isDragging == true
        let popupOwnedIDs = Set(popups.filter { !$0.keepsPane }.map(\.entry.id))
        let panes = geometry.panes.compactMap { pane -> Card? in
            guard let entryID = pane.entry else { return nil }
            return Card(id: entryID, entryID: entryID, pane: pane.id, popup: nil,
                        stackIndex: 0, stackDepth: 0,
                        frame: pane.frame.offsetBy(dx: area.minX, dy: area.minY))
        }
        let blankSlots = geometry.panes.compactMap { pane -> BlankSlot? in
            guard pane.entry == nil else { return nil }
            return BlankSlot(id: pane.id, frame: pane.frame.offsetBy(dx: area.minX, dy: area.minY))
        }
        let opening = reduceMotion || !popups.isEmpty ? nil : popupState.paneOpening
        let popupCards = visiblePopups.map { item in
            popupCard(item.popup, stackIndex: item.index, stackDepth: item.depth, area: area)
        }
        let cards = panes.filter { !popupOwnedIDs.contains($0.entryID) } + popupCards
        let allowBackgroundHits = topPopup == nil || isAnyPopupDragging
        let backdropFloatFraction = popups.map(\.floatFraction).max() ?? 0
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
                            Rectangle().fill(PaneLeaf.dropFill).allowsHitTesting(false)
                        }
                    }
                    .onDrop(of: [.preSmartEntry], delegate: PaneDropDelegate(pane: nil, size: area.size, model: model, controller: controller))
                    .position(x: area.midX, y: area.midY)
            }
            PopupEventOcclusionGuard(isActive: topPopup != nil && !isAnyPopupDragging)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            if !popups.isEmpty {
                Color.black.opacity(isAnyPopupDragging ? 0 : 0.12 * backdropFloatFraction)
                    .contentShape(.rect)
                    .allowsHitTesting(topPopup?.isPresented == true)
                    .onTapGesture { model.escape() }
                    .zIndex(isAnyPopupDragging ? -2 : 1)
            }
            ForEach(blankSlots) { slot in
                BlankSlotLeaf(
                    pane: slot.id,
                    canRemove: geometry.panes.count > 1,
                    model: model,
                    controller: controller
                )
                .frame(width: slot.frame.width, height: slot.frame.height)
                .position(x: slot.frame.midX, y: slot.frame.midY)
                .allowsHitTesting(allowBackgroundHits)
                .transition(reduceMotion ? .opacity : .scale(scale: Motion.paneInsertionScale).combined(with: .opacity))
                .zIndex(slot.id == model.layout.focusedPane ? 0.25 : 0)
            }
            ForEach(cards) { card in
                let floating = card.popup
                let depth = card.stackDepth
                let openingWithCA = !reduceMotion && floating?.isOpeningWithCA == true
                let openingPane = opening?.entry.id == card.entryID
                let hidingForDrag = floating != nil && isAnyPopupDragging
                let isFloatingPopup = floating != nil && floating?.fixedTarget == nil
                let isMinimizing = floating?.fixedTarget != nil
                let isDismissingInPlace = isFloatingPopup && floating?.isDismissing == true && floating?.hasRowSource == false
                let target = floating.map { controller.targetFrame(for: $0) } ?? card.frame
                let stackScale: CGFloat = (floating != nil && depth > 0 && !reduceMotion)
                    ? CGFloat(pow(0.95, Double(depth))) : 1
                let stackOffsetY: CGFloat = (floating != nil && depth > 0 && !reduceMotion)
                    ? Self.stackYOffset(depth: depth, target: target, bounds: main) : 0
                let entry = floating?.entry ?? model.entry(id: card.entryID)
                let motionFraction: Double = (openingWithCA || isDismissingInPlace) ? 1 : (floating?.fraction ?? 1)
                let motionPaneFraction: Double = openingWithCA ? 0 : (floating?.paneFraction ?? 1)
                let insertionAnchor = UnitPoint(
                    x: main.maxX > 0 ? target.midX / main.maxX : 0.5,
                    y: main.maxY > 0 ? target.midY / main.maxY : 0.5
                )
                let inPlaceOpenTransition: AnyTransition = reduceMotion
                    ? .opacity
                    : .asymmetric(
                        insertion: .scale(scale: 0.96, anchor: insertionAnchor).combined(with: .opacity),
                        removal: .identity
                    )
                let awaitsZoom = floating?.awaitsZoom == true
                let cardTransition: AnyTransition = if let floating {
                    (!openingWithCA && !awaitsZoom && floating.paneFraction == 0 && floating.fixedTarget == nil)
                        ? inPlaceOpenTransition : .identity
                } else if openingPane {
                    .identity
                } else {
                    reduceMotion ? .opacity : .scale(scale: Motion.paneInsertionScale).combined(with: .opacity)
                }

                // `CardMotionChrome` is an `Animatable` `ViewModifier`, so frame/opacity/scale
                // animations never re-evaluate `EntryCardContent` or `MainArea` per frame.
                EntryCardContent(
                    entry: entry,
                    isPopup: isFloatingPopup,
                    window: model,
                    deferNativeEditor: openingWithCA || openingPane,
                    peekMode: floating?.peekMode,
                    close: { if let pane = card.pane { model.requestClosePane(pane) } else { controller.dismissPopup() } },
                    closeSplit: (!isFloatingPopup && card.pane != nil) ? { if let pane = card.pane { model.requestCloseSplit(pane) } } : nil,
                    minimize: (!isFloatingPopup && entry != nil) ? { if let entry { controller.minimizePane(entry) } } : nil,
                    expand: isFloatingPopup ? { controller.expandPopup() } : nil,
                    beginDrag: isFloatingPopup ? { controller.beginPopupDrag() } : {},
                    endDrag: isFloatingPopup ? { controller.endPopupDrag() } : {}
                )
                .environment(\.isOccludedByPopup, (floating == nil && !allowBackgroundHits) || depth > 0)
                .allowsHitTesting(depth == 0 ? (floating?.isPresented ?? allowBackgroundHits) : false)
                .modifier(CardMotionChrome(
                    fraction: motionFraction,
                    paneFraction: motionPaneFraction,
                    isFloatingPopup: isFloatingPopup,
                    isMinimizing: isMinimizing,
                    reduceMotion: reduceMotion,
                    sourceFrame: floating?.sourceFrame ?? card.frame,
                    targetFrame: target,
                    restingFrame: card.frame,
                    sourcePaneFrame: floating?.sourcePaneFrame,
                    stackScale: stackScale,
                    stackOffsetY: stackOffsetY,
                    depth: depth,
                    isDismissingInPlace: isDismissingInPlace,
                    isAnyPopupDragging: isAnyPopupDragging,
                    hasFocusBorder: model.hasFocusBorder(pane: card.pane, controller: controller),
                    accessibilityLabel: "\(isFloatingPopup ? "Popup" : "Pane"): \(entry?.title ?? "Pane")",
                    pane: card.pane,
                    entryID: entry?.id,
                    model: model,
                    controller: controller,
                    onTapRecessed: floating.map { popup in { controller.popToPopup(id: popup.id) } }
                ))
                .opacity((hidingForDrag || openingWithCA || openingPane) ? 0 : (reduceMotion && !isDismissingInPlace ? min(floating?.fraction ?? 1, 1) : 1))
                .allowsHitTesting(hidingForDrag ? false : (floating != nil ? (depth > 0 ? !isAnyPopupDragging : floating!.isPresented) : allowBackgroundHits))
                .scaleEffect(awaitsZoom && !reduceMotion ? 0.96 : 1, anchor: insertionAnchor)
                .opacity(awaitsZoom ? 0 : 1)
                .transition(cardTransition)
                // Keep the focused destination above its neighbors as the popup lands; drop a dragged popup behind panes so every drop zone underneath is reachable.
                .zIndex(hidingForDrag ? -1 : (floating != nil ? (2.0 + Double(card.stackIndex) * 0.01) : (card.pane == model.layout.focusedPane ? 0.5 : 0)))
            }
            if !reduceMotion {
                ForEach(visiblePopups.filter { $0.popup.isOpeningWithCA }, id: \.popup.id) { item in
                    let popup = item.popup
                    let target = controller.targetFrame(for: popup)
                    let visual = popupCard(popup, stackIndex: item.index, stackDepth: item.depth, area: area).frame
                    let presentation = PopupOpenPresentation(
                        popupID: popup.id,
                        sourceFrame: popup.sourceFrame,
                        restingFrame: target,
                        visualFrame: visual,
                        fraction: min(max(popup.fraction, 0), 1),
                        isDismissing: popup.isDismissing,
                        motion: popup.motion,
                        fadesInPlace: popup.origin != .sidebar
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
                    .zIndex(2.0 + Double(item.index) * 0.01 + 0.005)
                }
            }
            if let opening, let pane = panes.first(where: { $0.entryID == opening.entry.id }) {
                let target = pane.frame
                let start = opening.startFrame(for: target)
                CoreAnimationCardOpener(entry: opening.entry, presentation: PopupOpenPresentation(
                    isPane: true, popupID: opening.id, sourceFrame: start, restingFrame: target,
                    visualFrame: target, fraction: 1, isDismissing: false,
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
            let allowDividerHits = allowBackgroundHits
            ForEach(geometry.dividers) { divider in
                Color.clear
                    .frame(width: divider.frame.width, height: divider.frame.height)
                    .contentShape(Rectangle())
                    .allowsHitTesting(allowDividerHits)
                    .pointerStyle(divider.horizontal ? .columnResize : .rowResize)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("splitArea"))
                        .onChanged { drag in
                            let point = CGPoint(x: drag.location.x - area.minX, y: drag.location.y - area.minY)
                            model.setSplitFraction(divider.fraction(at: point), for: divider.id, persist: false)
                        }
                        .onEnded { drag in
                            let point = CGPoint(x: drag.location.x - area.minX, y: drag.location.y - area.minY)
                            model.setSplitFraction(divider.fraction(at: point), for: divider.id, persist: true)
                        })
                    .accessibilityElement()
                    .accessibilityLabel(divider.horizontal ? "Horizontal split divider" : "Vertical split divider")
                    .accessibilityAdjustableAction { direction in
                        let center = CGPoint(x: divider.frame.midX, y: divider.frame.midY)
                        let updated = divider.fraction(at: center) + (direction == .increment ? 0.05 : -0.05)
                        model.setSplitFraction(updated, for: divider.id, persist: true)
                    }
                    .position(x: area.minX + divider.frame.midX, y: area.minY + divider.frame.midY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(name: "splitArea")
        .animation(reduceMotion ? nil : (opening == nil ? Motion.spring : Motion.paneOpen), value: model.layout.root)
        .onChange(of: Dictionary(panes.map { ($0.entryID, $0.frame) }, uniquingKeysWith: { first, _ in first }), initial: true) { _, frames in

            controller.paneFrames = frames
        }
    }

    private struct Card: Identifiable {
        let id: String
        let entryID: SmartEntry.ID
        let pane: MainAreaLayout.PaneID?
        let popup: SwipeController.Popup?
        let stackIndex: Int
        let stackDepth: Int
        let frame: CGRect
    }

    private struct BlankSlot: Identifiable {
        let id: MainAreaLayout.PaneID
        let frame: CGRect
    }

    private func popupCard(_ popup: SwipeController.Popup, stackIndex: Int, stackDepth: Int, area: CGRect) -> Card {
        let cardID = popup.keepsPane ? "peek:\(popup.entry.id)" : popup.entry.id
        let target = controller.targetFrame(for: popup)
        if reduceMotion {
            return Card(id: cardID, entryID: popup.entry.id, pane: nil, popup: popup,
                        stackIndex: stackIndex, stackDepth: stackDepth, frame: target)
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
        if popup.paneFraction > 0, let pane = popup.sourcePaneFrame {
            frame = interpolate(target, pane, popup.paneFraction)
        }
        return Card(id: cardID, entryID: popup.entry.id, pane: nil, popup: popup,
                    stackIndex: stackIndex, stackDepth: stackDepth, frame: frame)
    }

    private func interpolate(_ a: CGRect, _ b: CGRect, _ t: Double) -> CGRect {
        func mix(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * t }
        return CGRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY),
                      width: mix(a.width, b.width), height: mix(a.height, b.height))
    }
}

/// Animates card frame, radius, scale, shadow, and opacity around an opaque `EntryCardContent`
/// child so frame-driven animations (row-shrinking dismiss, pane minimize, pane-to-popup) never
/// re-evaluate `EntryCardContent` or `MainArea` per frame.
private struct CardMotionChrome: ViewModifier, Animatable {
    var fraction: Double
    var paneFraction: Double
    let isFloatingPopup: Bool
    let isMinimizing: Bool
    let reduceMotion: Bool
    let sourceFrame: CGRect
    let targetFrame: CGRect
    let restingFrame: CGRect
    let sourcePaneFrame: CGRect?
    let stackScale: CGFloat
    let stackOffsetY: CGFloat
    let depth: Int
    let isDismissingInPlace: Bool
    let isAnyPopupDragging: Bool
    let hasFocusBorder: Bool
    let accessibilityLabel: String
    let pane: MainAreaLayout.PaneID?
    let entryID: SmartEntry.ID?
    let model: WorkspaceWindowModel
    let controller: SwipeController
    let onTapRecessed: (() -> Void)?

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(fraction, paneFraction) }
        set {
            fraction = newValue.first
            paneFraction = newValue.second
        }
    }

    private func interpolate(_ a: CGRect, _ b: CGRect, _ t: Double) -> CGRect {
        func mix(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * t }
        return CGRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY),
                      width: mix(a.width, b.width), height: mix(a.height, b.height))
    }

    func body(content: Content) -> some View {
        let clampedFraction = reduceMotion ? 1 : min(max(fraction, 0), 1)
        let frame: CGRect = {
            guard isFloatingPopup || isMinimizing else { return restingFrame }
            if reduceMotion { return targetFrame }
            var rect = fraction == 1 ? targetFrame : interpolate(sourceFrame, targetFrame, fraction)
            if isMinimizing {
                let progress = min(max((1 - fraction) / (1 - MainAreaTree.minimizeFadeEndFraction), 0), 1)
                let scale = 1 - 0.5 * progress
                let size = CGSize(width: targetFrame.width * scale, height: targetFrame.height * scale)
                rect = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                              width: size.width, height: size.height)
            }
            if paneFraction > 0, let pane = sourcePaneFrame {
                rect = interpolate(targetFrame, pane, paneFraction)
            }
            return rect
        }()
        let fullSize: CGSize = (isFloatingPopup || isMinimizing) && paneFraction == 0
            ? targetFrame.size
            : frame.size
        let radius = 6 + (PopupMetrics.cornerRadius - 6) * clampedFraction
        let rawScale = fullSize.width > 0 ? frame.width / fullSize.width : 1
        let contentScale = min(rawScale, 1)
        let surface = PopupHandoff.ramp(clampedFraction, 0, 0.25)
        let contentOpacity = PopupHandoff.ramp(clampedFraction, 0.1, 0.45)
        let floatWeight = isFloatingPopup ? (1 - min(max(paneFraction, 0), 1)) : 0
        let minimizeOpacity = isMinimizing ? PopupHandoff.ramp(fraction, MainAreaTree.minimizeFadeEndFraction, 1) : 1
        let cardScale: CGFloat = reduceMotion ? 1 : (isDismissingInPlace ? 0.96 : stackScale)
        let cardScaleAnchor: UnitPoint = isDismissingInPlace ? .center : .top

        ZStack(alignment: .topLeading) {
            // Draw the drop shadow on a bare RoundedRectangle so Core Animation never
            // offscreen-renders or alpha-blurs the embedded AppKit/SwiftUI content tree.
            RoundedRectangle(cornerRadius: radius)
                .fill(Color(nsColor: .entryCardBackground).opacity(surface))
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
                .strokeBorder(.separator, lineWidth: 0.5)
                .opacity(surface)
                .allowsHitTesting(false)
            if hasFocusBorder {
                RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius)
                    .strokeBorder(Color.accentColor, lineWidth: 1)
                    .opacity(0.65)
                    .allowsHitTesting(false)
            }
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
        .overlay {
            if let entryID {
                PaneHistoryHint(entry: entryID, hint: controller.historyHint)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .overlay {
            if !isFloatingPopup && !isMinimizing {
                PaneDropHighlight(pane: pane, size: frame.size, model: model)
            }
        }
        .onDrop(of: (!isFloatingPopup && !isMinimizing) ? [.preSmartEntry] : [],
                delegate: PaneDropDelegate(pane: pane, size: frame.size, model: model, controller: controller))
        .background(FocusOnClick(
            isProvisional: pane.map(model.layout.isProvisional) ?? false,
            action: {
                guard let pane,
                      controller.popup == nil || controller.popup?.isDismissing == true else { return false }
                model.focusPane(pane)
                return true
            },
            onInteract: {
                guard let pane,
                      controller.popup == nil || controller.popup?.isDismissing == true else { return }
                model.commitProvisionalPane(pane)
            },
            escape: { model.escape() }
        ))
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

private enum PaneLeaf {
    static let dropFill = Color.accentColor.opacity(0.22)
}

private struct BlankSlotLeaf: View {
    let pane: MainAreaLayout.PaneID
    let canRemove: Bool
    @ObservedObject var model: WorkspaceWindowModel
    let controller: SwipeController

    var body: some View {
        let isFocused = model.hasFocusBorder(pane: pane, controller: controller)
        let borderColor: Color = Color(nsColor: .separatorColor).opacity(0.85)
        let restore = model.restorableEntry(for: pane)
        let recent = model.blankSlotRecentEntries(restorableID: restore?.entry.id, limit: 8)
        let canResetSplits = !model.layout.splitFractions.isEmpty
        let shortcuts = model.emptyPaneShortcuts
        let pinnedFolders = model.emptyPanePinnedFolders
        let totalTiles = shortcuts.count + pinnedFolders.count
        let configuredColumns = model.emptyPaneShortcutColumns
        GeometryReader { proxy in
            let size = proxy.size
            let showQuickCreate = size.width >= 180 && size.height >= 150
            let showRecent = !recent.isEmpty && size.width >= 240 && size.height >= 230
            let compactTiles = size.width < 220
            let tileSpacing: CGFloat = 8
            let activeColumns = min(configuredColumns, max(1, totalTiles))
            let launcherMaxWidth = max(340, CGFloat(activeColumns) * 79 + CGFloat(max(0, activeColumns - 1)) * tileSpacing)
            let availableWidth = min(launcherMaxWidth, max(0, size.width - 40))
            let minTileWidth: CGFloat = compactTiles ? 44 : 68
            let maxFittingColumns = max(1, Int((availableWidth + tileSpacing) / (minTileWidth + tileSpacing)))
            let gridColumns = min(activeColumns, maxFittingColumns)

            ZStack {
                RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius)
                    .strokeBorder(
                        borderColor,
                        style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                    )
                    .opacity(isFocused ? 0 : 1)
                    .background(
                        RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius)
                            .fill(Color(nsColor: .quaternaryLabelColor).opacity(isFocused ? 0.08 : 0.04))
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius)
                            .strokeBorder(Color.accentColor, lineWidth: 1)
                            .opacity(isFocused ? 0.65 : 0)
                            .allowsHitTesting(false)
                    }

                VStack(spacing: 0) {
                    // Zone A: Top utility bar (per-slot restore + layout controls + remove)
                    HStack(spacing: 4) {
                        if let restore {
                            Button {
                                model.restoreBlankSlot(pane)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(.system(size: 11, weight: .medium))
                                    if size.width >= 230 {
                                        Text(restore.entry.title)
                                            .font(.system(size: 12, weight: .medium))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    } else if size.width >= 170 {
                                        Text("Restore")
                                            .font(.system(size: 12, weight: .medium))
                                    }
                                }
                                .frame(maxWidth: max(80, size.width - 100), alignment: .leading)
                            }
                            .buttonStyle(FlatToolbarButtonStyle(flexibleWidth: true))
                            .help(restoreTooltip(restore))
                            .accessibilityLabel("Restore \(restore.entry.title)")
                        }

                        Spacer(minLength: 4)

                        Menu {
                            Button("Split Left") { model.splitBlank(.left, from: pane) }
                            Button("Split Right") { model.splitBlank(.right, from: pane) }
                            Button("Split Above") { model.splitBlank(.top, from: pane) }
                            Button("Split Below") { model.splitBlank(.bottom, from: pane) }
                            Divider()
                            Button("Reset Split Sizes") { model.resetSplitSizes() }
                                .disabled(!canResetSplits)
                            Divider()
                            shortcutsMenu
                            if canRemove {
                                Divider()
                                Button("Remove Empty Pane") { model.removeBlankSlot(pane) }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 12))
                        }
                        .menuStyle(.button)
                        .menuIndicator(.hidden)
                        .buttonStyle(FlatToolbarButtonStyle(elevatesWhenPressed: true))
                        .fixedSize()
                        .help("Layout Options")
                        .accessibilityLabel("Layout Options")

                        if canRemove {
                            Button {
                                model.removeBlankSlot(pane)
                            } label: {
                                Image(systemName: "xmark")
                            }
                            .buttonStyle(FlatToolbarButtonStyle())
                            .help("Remove Empty Pane")
                            .accessibilityLabel("Remove Empty Pane")
                        }
                    }
                    .padding(.horizontal, PopupMetrics.titleInset)
                    .frame(height: PopupMetrics.headerHeight)

                    // Zone B: Centered launcher (Quick Create + Recent)
                    Spacer(minLength: 8)
                    VStack(spacing: 16) {
                        if showQuickCreate, totalTiles > 0 {
                            let columns = Array(
                                repeating: GridItem(.flexible(minimum: minTileWidth), spacing: tileSpacing),
                                count: gridColumns
                            )
                            LazyVGrid(columns: columns, alignment: .leading, spacing: tileSpacing) {
                                ForEach(shortcuts, id: \.self) { shortcut in
                                    BlankSlotQuickButton(shortcut: shortcut, compact: compactTiles) {
                                        model.runBlankSlotAction(shortcut, pane: pane)
                                    }
                                }
                                ForEach(pinnedFolders) { folder in
                                    BlankSlotTileButton(
                                        title: folder.title,
                                        tooltip: model.emptyPanePinnedFolderTooltip(folder),
                                        glyph: .sfSymbol(folder.kind.symbolName),
                                        compact: compactTiles
                                    ) {
                                        model.openInBlankSlot(folder, pane: pane)
                                        model.saveArea()
                                    }
                                    .contextMenu {
                                        Button("Open") {
                                            model.openInBlankSlot(folder, pane: pane)
                                            model.saveArea()
                                        }
                                        if let url = folder.url {
                                            Button("Unpin from Empty Pane") {
                                                model.toggleEmptyPanePinnedFolder(url)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        if showRecent {
                            BlankSlotSection(title: "Recent") {
                                let maxCount = size.height >= 420 ? 8 : (size.height >= 320 ? 5 : 3)
                                let visibleRecent = Array(recent.prefix(maxCount))
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(visibleRecent) { entry in
                                        BlankSlotEntryRow(entry: entry) {
                                            model.openInBlankSlot(entry, pane: pane)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: launcherMaxWidth)
                    .padding(.horizontal, 20)
                    Spacer(minLength: 12)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius))
            .overlay { PaneDropHighlight(pane: pane, size: proxy.size, model: model) }
            .onDrop(of: [.preSmartEntry], delegate: PaneDropDelegate(pane: pane, size: proxy.size, model: model, controller: controller))
        }
        .background(FocusOnClick {
            guard controller.popup == nil || controller.popup?.isDismissing == true else { return false }
            model.focusPane(pane)
            return true
        } escape: { model.escape() })
        .contextMenu {
            if let restore {
                Button("Restore \(restore.entry.title)") { model.restoreBlankSlot(pane) }
                Divider()
            }
            Button("Split Left") { model.splitBlank(.left, from: pane) }
            Button("Split Right") { model.splitBlank(.right, from: pane) }
            Button("Split Above") { model.splitBlank(.top, from: pane) }
            Button("Split Below") { model.splitBlank(.bottom, from: pane) }
            Divider()
            Button("Reset Split Sizes") { model.resetSplitSizes() }
                .disabled(!canResetSplits)
            Divider()
            shortcutsMenu
            if canRemove {
                Divider()
                Button("Remove Empty Pane") { model.removeBlankSlot(pane) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Empty pane")
        .accessibilityHint("Restore the previous pane, choose a recent entry, or adjust the layout.")
    }

    /// Checkable list of the quick-create buttons and column count, saved to Settings › General › Empty Pane.
    private var shortcutsMenu: some View {
        let chosen = Set(EmptyPaneShortcut.resolved(model.settings.stringArray(for: .emptyPaneShortcuts)))
        let currentColumns = model.emptyPaneShortcutColumns
        return Menu("Shortcuts") {
            ForEach(EmptyPaneShortcut.allCases, id: \.self) { shortcut in
                Toggle(shortcut.title, isOn: Binding(
                    get: { chosen.contains(shortcut) },
                    set: { _ in model.toggleEmptyPaneShortcut(shortcut) }
                ))
            }
            Divider()
            Menu("Columns") {
                ForEach(Array(EmptyPaneShortcut.columnRange), id: \.self) { count in
                    Toggle("\(count) Columns", isOn: Binding(
                        get: { currentColumns == count },
                        set: { isOn in if isOn { model.setEmptyPaneShortcutColumns(count) } }
                    ))
                }
            }
        }
    }

    private func restoreTooltip(_ restore: WorkspaceWindowModel.BlankSlotRestoreTarget) -> String {
        if restore.wasMinimized {
            return "Restore minimized \(restore.entry.title)"
        }
        if restore.isLastClosedPane {
            return "Reopen \(restore.entry.title) (⇧⌘T)"
        }
        return "Reopen \(restore.entry.title)"
    }
}

private struct BlankSlotSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 6)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BlankSlotTileButton: View {
    let title: String
    let tooltip: String
    let glyph: IconGlyph
    let compact: Bool
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                IconGlyphView(glyph: glyph, size: compact ? 15 : 17)
                    .foregroundStyle(hover.isHovering ? .primary : .secondary)
                if !compact {
                    Text(title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .frame(height: compact ? 42 : 58)
            .background {
                RoundedRectangle(cornerRadius: 9)
                    .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(hover.isHovering ? 0.55 : 0.3), lineWidth: 0.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}

private struct BlankSlotQuickButton: View {
    @Environment(\.iconPack) private var iconPack
    let shortcut: EmptyPaneShortcut
    let compact: Bool
    let action: () -> Void

    var body: some View {
        BlankSlotTileButton(
            title: shortcut.buttonTitle,
            tooltip: shortcut.title,
            glyph: glyph,
            compact: compact,
            action: action
        )
    }

    private var glyph: IconGlyph {
        if let provider = shortcut.chatProvider { return iconPack.chatProviderIcon(for: provider) }
        let symbol: String = switch shortcut {
        case .newFile: "doc.badge.plus"
        case .newChat: SmartEntry.Kind.chat.symbolName
        case .newTerminal: SmartEntry.Kind.terminal.symbolName
        case .changes: SmartEntry.Kind.changes.symbolName
        case .worktrees: SmartEntry.Kind.worktrees.symbolName
        case .plan: SmartEntry.Kind.plan.symbolName
        case .home: SmartEntry.Kind.home.symbolName
        case .find: SmartEntry.Kind.find.symbolName
        case .history: SmartEntry.Kind.history.symbolName
        case .newClaudeChat, .newCodexChat, .newAntigravityChat: SmartEntry.Kind.chat.symbolName
        }
        return .sfSymbol(symbol)
    }
}

private struct BlankSlotEntryRow: View {
    let entry: SmartEntry
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: entry.kind.symbolName)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, alignment: .center)
                Text(entry.title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: 26)
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear))
            }
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
        .help(entry.title)
    }
}

private struct PaneDropHighlight: View {
    let pane: MainAreaLayout.PaneID?
    let size: CGSize
    @ObservedObject var model: WorkspaceWindowModel

    var body: some View {
        if let pane, let target = model.dropTarget, target.pane == pane {
            let bounds = CGRect(origin: .zero, size: size)
            let rect: CGRect = switch target.zone {
            case .replace: bounds
            case let .split(edge):
                // Top-left origin, so the top edge is `minYEdge`.
                bounds.divided(atDistance: edge == .left || edge == .right ? size.width / 2 : size.height / 2,
                               from: edge.rectEdge).slice
            }
            // Round only the corners the highlight shares with the pane, so it follows the card's shape.
            let r = PopupMetrics.cornerRadius
            let shape: UnevenRoundedRectangle = switch target.zone {
            case .replace: UnevenRoundedRectangle(cornerRadii: .init(topLeading: r, bottomLeading: r, bottomTrailing: r, topTrailing: r))
            case .split(.left): UnevenRoundedRectangle(cornerRadii: .init(topLeading: r, bottomLeading: r))
            case .split(.right): UnevenRoundedRectangle(cornerRadii: .init(bottomTrailing: r, topTrailing: r))
            case .split(.top): UnevenRoundedRectangle(cornerRadii: .init(topLeading: r, topTrailing: r))
            case .split(.bottom): UnevenRoundedRectangle(cornerRadii: .init(bottomLeading: r, bottomTrailing: r))
            }
            shape
                .fill(PaneLeaf.dropFill)
                .overlay { shape.strokeBorder(Color.accentColor, lineWidth: 2) }
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
        }
    }
}

private struct PaneHistoryHint: View {
    let entry: String
    @ObservedObject var hint: SwipeController.HistoryHint

    var body: some View {
        if hint.entry == entry {
            let back = hint.travel > 0
            Image(systemName: back ? "arrow.left" : "arrow.right")
                .font(.title3.bold())
                .padding(11)
                .background(.regularMaterial, in: Circle())
                .padding(.horizontal, 10)
                .opacity(min(1, abs(hint.travel) / 64))
                .frame(maxWidth: .infinity, alignment: back ? .leading : .trailing)
                .accessibilityHidden(true)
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

private struct PaneDropDelegate: DropDelegate {
    let pane: MainAreaLayout.PaneID?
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
        guard let pane else { return DropZone.zone(at: info.location, in: size) }
        return DropZone.zone(dragging: draggedEntry, over: pane, in: model.layout, at: info.location, size: size)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let zone = zone(info)
        if model.dropTarget?.pane != pane || model.dropTarget?.zone != zone {
            model.dropTarget = (pane, zone)
        }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        if model.dropTarget?.pane == pane { model.dropTarget = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        let zone = zone(info)
        model.dropTarget = nil
        if let id = draggedEntry {
            let mode = controller.popup?.entry.id == id ? controller.popup?.peekMode : nil
            model.drop(entryID: id, on: pane, zone: zone, committingMode: mode)
            if controller.popup?.entry.id == id || controller.popup?.isDragging == true { controller.clearPopup() }
            return true
        }
        guard let provider = info.itemProviders(for: [.preSmartEntry]).first else { return false }
        let pane = pane
        let model = model
        let controller = controller
        provider.loadDataRepresentation(forTypeIdentifier: UTType.preSmartEntry.identifier) { data, _ in
            guard let data, let id = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async {
                let mode = controller.popup?.entry.id == id ? controller.popup?.peekMode : nil
                model.drop(entryID: id, on: pane, zone: zone, committingMode: mode)
                if controller.popup?.entry.id == id || controller.popup?.isDragging == true { controller.clearPopup() }
            }
        }
        return true
    }
}

/// Reports a left mouse-down inside its bounds without consuming it, so clicking in any
/// content (including AppKit text views) focuses the pane. When the pane is provisional, also
/// reports scrolling or typing inside it so the pane is kept.
private struct FocusOnClick: NSViewRepresentable {
    var isProvisional: Bool = false
    /// Focuses the pane; false when the click belongs to something above it (the popup).
    let action: () -> Bool
    /// Called when the user scrolls or types inside a provisional pane.
    var onInteract: () -> Void = {}
    /// Escape while this pane holds the keys: closes a popup, or lets go of the keys.
    var escape: () -> Void = {}

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.isProvisional = isProvisional
        view.action = action
        view.onInteract = onInteract
        view.escape = escape
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.isProvisional = isProvisional
        view.action = action
        view.onInteract = onInteract
        view.escape = escape
    }

    final class MonitorView: NSView {
        var isProvisional = false
        var action: (() -> Bool)?
        var onInteract: (() -> Void)?
        nonisolated(unsafe) private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, event.window === window else { return }
                    switch event.type {
                    case .leftMouseDown:
                        let point = self.convert(event.locationInWindow, from: nil)
                        if self.bounds.contains(point) {
                            guard self.action?() == true else { return }
                            // After the click is handled: if nothing inside the pane took the
                            // keys (Home, blank space), this pane takes them, so the pane shows
                            // as focused and Escape works the same everywhere.
                            DispatchQueue.main.async { [weak self] in self?.takeKeysUnlessInside() }
                        }
                    case .scrollWheel:
                        guard self.isProvisional, event.momentumPhase == [],
                              abs(event.scrollingDeltaX) + abs(event.scrollingDeltaY) > 0 else { return }
                        let point = self.convert(event.locationInWindow, from: nil)
                        if self.bounds.contains(point) {
                            self.onInteract?()
                        }
                    case .keyDown:
                        // Typing, ⌃ keys (terminal input, text navigation) and Paste count as
                        // using the pane; other ⌘ shortcuts are commands, not interaction.
                        let isPaste = event.modifierFlags.intersection([.command, .control, .option]) == .command
                            && event.charactersIgnoringModifiers?.lowercased() == "v"
                        guard self.isProvisional, event.keyCode != 53,
                              isPaste || !event.modifierFlags.contains(.command),
                              self.isResponderInside(window) else { return }
                        self.onInteract?()
                    default:
                        break
                    }
                }
                return event
            }
        }

        private func isResponderInside(_ window: NSWindow) -> Bool {
            var responder = window.firstResponder
            if responder === self { return true }
            if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
                responder = field
            }
            if let view = responder as? NSView, view !== window.contentView, !self.isDescendant(of: view) {
                let rect = convert(view.convert(view.visibleRect, to: nil), from: nil)
                return !rect.isEmpty && bounds.contains(CGPoint(x: rect.midX, y: rect.midY))
            }
            return false
        }

        private func takeKeysUnlessInside() {
            guard let window, !isResponderInside(window) else { return }
            window.makeFirstResponder(self)
        }

        override var acceptsFirstResponder: Bool { true }

        /// Escape gives the keys back to the window, so nothing in the main area takes them.
        var escape: (() -> Void)?
        override func cancelOperation(_ sender: Any?) { escape?() }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
