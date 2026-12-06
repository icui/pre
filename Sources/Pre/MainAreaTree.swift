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
        let geometry = SplitGeometry(root: model.layout.root, size: area.size,
                                     fractions: model.layout.splitFractionsCGFloat)
        let popup = popupState.popup
        let panes = geometry.panes.compactMap { pane -> Card? in
            guard let entryID = pane.entry else { return nil }
            return Card(id: entryID, entryID: entryID, pane: pane.id, frame: pane.frame.offsetBy(dx: area.minX, dy: area.minY))
        }
        let blankSlots = geometry.panes.compactMap { pane -> BlankSlot? in
            guard pane.entry == nil else { return nil }
            return BlankSlot(id: pane.id, frame: pane.frame.offsetBy(dx: area.minX, dy: area.minY))
        }
        let opening = reduceMotion || popup != nil ? nil : popupState.paneOpening
        let cards = panes.filter { popup?.keepsPane == true || $0.entryID != popup?.entry.id } + (popup.map { [popupCard($0, area: area)] } ?? [])
        let allowBackgroundHits = popup == nil || popup?.isDismissing == true || popup?.isDragging == true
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
            PopupEventOcclusionGuard(isActive: popup != nil && popup?.isDismissing != true && popup?.isDragging != true)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            if let popup {
                Color.black.opacity(popup.isDragging ? 0 : 0.12 * popup.floatFraction)
                    .contentShape(.rect)
                    .allowsHitTesting(popup.isPresented)
                    .onTapGesture { model.escape() }
                    .zIndex(popup.isDragging ? -2 : 1)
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
                let floating = card.pane == nil ? popup : nil
                let openingWithCA = !reduceMotion && floating?.isOpeningWithCA == true
                let openingPane = opening?.entry.id == card.entryID
                let draggingThisPopup = floating?.isDragging == true
                // Standard SwiftUI card motion drives docked panes, expanding a popup to a pane,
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
                    PaneLeaf(pane: card.pane, entry: floating?.entry ?? model.entry(id: card.entryID),
                             model: model, controller: controller, popup: animated,
                             fraction: reduceMotion ? 1 : min(max(animated?.fraction ?? 1, 0), 1),
                             paneFraction: animated?.paneFraction ?? 1,
                             deferNativeEditor: openingWithCA || openingPane)
                        .environment(\.isOccludedByPopup, floating == nil && !allowBackgroundHits)
                        // Fade the whole minimizing pane before it reaches the sidebar row.
                        .opacity(floating?.fixedTarget != nil ? PopupHandoff.ramp(fraction, Self.minimizeFadeEndFraction, 1) : 1)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                }
                    .opacity((draggingThisPopup || openingWithCA || openingPane) ? 0 : (reduceMotion ? min(floating?.fraction ?? 1, 1) : 1))
                    .allowsHitTesting(floating?.isPresented ?? allowBackgroundHits)
                    .transition(floating != nil || openingPane ? .identity : (reduceMotion ? .opacity : .scale(scale: Motion.paneInsertionScale).combined(with: .opacity)))
                    // Keep the focused destination above its neighbors as the popup lands; drop a dragged popup behind panes so every drop zone underneath is reachable.
                    .zIndex(draggingThisPopup ? -1 : (floating != nil ? 2 : (card.pane == model.layout.focusedPane ? 0.5 : 0)))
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
                .zIndex(2.5)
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
            let allowDividerHits = popup == nil || popup?.isDismissing == true || popup?.isDragging == true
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
        let frame: CGRect
    }

    private struct BlankSlot: Identifiable {
        let id: MainAreaLayout.PaneID
        let frame: CGRect
    }

    private func popupCard(_ popup: SwipeController.Popup, area: CGRect) -> Card {
        let cardID = popup.keepsPane ? "peek:\(popup.entry.id)" : popup.entry.id
        let target = controller.targetFrame(for: popup)
        if reduceMotion {
            return Card(id: cardID, entryID: popup.entry.id, pane: nil, frame: target)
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
        return Card(id: cardID, entryID: popup.entry.id, pane: nil, frame: frame)
    }

    private func projectedPaneFrame(in area: CGRect) -> CGRect? {
        guard !area.isEmpty else { return nil }
        var preview = model.area
        guard let pane = preview.expandPopup() else { return nil }
        let geometry = SplitGeometry(root: preview.layout.root, size: area.size,
                                     fractions: preview.layout.splitFractionsCGFloat)
        return geometry.panes.first(where: { $0.id == pane })?.frame.offsetBy(dx: area.minX, dy: area.minY)
    }

    private func interpolate(_ a: CGRect, _ b: CGRect, _ t: Double) -> CGRect {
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
        set {
            fraction = newValue.first
            paneFraction = newValue.second
        }
    }

    var body: some View { content(fraction, paneFraction) }
}

private struct PaneLeaf: View {
    let pane: MainAreaLayout.PaneID?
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
                      close: { if let pane { model.requestClosePane(pane) } else { controller.dismissPopup() } },
                      minimize: (!isFloatingPopup && entry != nil) ? { if let entry { controller.minimizePane(entry) } } : nil,
                      expand: isFloatingPopup ? { controller.expandPopup() } : nil,
                      beginDrag: isFloatingPopup ? { controller.beginPopupDrag() } : {},
                      endDrag: isFloatingPopup ? { controller.endPopupDrag() } : {})
                .overlay {
                    RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius)
                        .strokeBorder(Color.accentColor, lineWidth: 1)
                        .opacity(hasKeyFocus(in: proxy.frame(in: .global)) ? 0.65 : 0)
                        .allowsHitTesting(false)
                }
                .overlay {
                    if let entry {
                        PaneHistoryHint(entry: entry.id, hint: controller.historyHint)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .overlay { dropHighlight(size: proxy.size) }
                .onDrop(of: popup == nil ? [.preSmartEntry] : [], delegate: PaneDropDelegate(pane: pane, size: proxy.size, model: model, controller: controller))
        }
        .background(FocusOnClick {
            guard let pane, entry?.kind != .home,
                  controller.popup == nil || controller.popup?.isDismissing == true else { return false }
            model.focusPane(pane)
            return true
        } escape: { model.escape() })
    }

    /// The focused pane shows its ring only while it takes the keys, so the ring shows with a
    /// single pane too, and goes when Escape (or a click in the sidebar or the input box)
    /// moves the keys elsewhere.
    private func hasKeyFocus(in frame: CGRect) -> Bool {
        guard let pane, model.layout.focusedPane == pane, let key = model.keyResponderFrame else { return false }
        // The popup floats over the panes and takes the keys while it is up; its editor can
        // sit inside the focused pane's frame, which would otherwise light that pane's ring.
        if let popup = controller.popup, !popup.isDismissing { return false }
        return frame.contains(CGPoint(x: key.midX, y: key.midY))
    }

    @ViewBuilder
    private func dropHighlight(size: CGSize) -> some View {
        PaneDropHighlight(pane: pane, size: size, model: model)
    }
}

private struct BlankSlotLeaf: View {
    let pane: MainAreaLayout.PaneID
    let canRemove: Bool
    @ObservedObject var model: WorkspaceWindowModel
    let controller: SwipeController

    var body: some View {
        let isFocused = model.layout.focusedPane == pane
        let borderColor: Color = isFocused
            ? Color.accentColor.opacity(0.55)
            : Color(nsColor: .separatorColor).opacity(0.85)
        let restore = model.restorableEntry(for: pane)
        let recent = model.blankSlotRecentEntries(restorableID: restore?.entry.id, limit: 8)
        let canResetSplits = !model.layout.splitFractions.isEmpty
        let shortcuts = model.emptyPaneShortcuts
        GeometryReader { proxy in
            let size = proxy.size
            let showDirectSplits = size.width >= 290
            let showQuickCreate = size.width >= 200 && size.height >= 150
            let showRecent = !recent.isEmpty && size.width >= 240 && size.height >= 230
            let showHint = size.width >= 180 && size.height >= 90

            ZStack {
                RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius)
                    .strokeBorder(
                        borderColor,
                        style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                    )
                    .background(
                        RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius)
                            .fill(Color(nsColor: .quaternaryLabelColor).opacity(isFocused ? 0.08 : 0.04))
                    )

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
                                .frame(maxWidth: max(80, size.width - (showDirectSplits ? 170 : 100)), alignment: .leading)
                            }
                            .buttonStyle(FlatToolbarButtonStyle(flexibleWidth: true))
                            .help(restoreTooltip(restore))
                            .accessibilityLabel("Restore \(restore.entry.title)")
                        }

                        Spacer(minLength: 4)

                        if showDirectSplits {
                            Button {
                                model.splitBlank(.right, from: pane)
                            } label: {
                                Image(systemName: "rectangle.split.2x1")
                                    .font(.system(size: 12))
                            }
                            .buttonStyle(FlatToolbarButtonStyle())
                            .help("Split Right")
                            .accessibilityLabel("Split Right")

                            Button {
                                model.splitBlank(.bottom, from: pane)
                            } label: {
                                Image(systemName: "rectangle.split.1x2")
                                    .font(.system(size: 12))
                            }
                            .buttonStyle(FlatToolbarButtonStyle())
                            .help("Split Below")
                            .accessibilityLabel("Split Below")
                        }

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
                        .buttonStyle(FlatToolbarButtonStyle())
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
                        if showQuickCreate, !shortcuts.isEmpty {
                            CenteredFlowLayout(spacing: 8, lineSpacing: 8) {
                                ForEach(shortcuts, id: \.self) { shortcut in
                                    BlankSlotQuickButton(shortcut: shortcut, compact: size.width < 300) {
                                        model.runBlankSlotAction(shortcut, pane: pane)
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

                        if showHint {
                            Text("Drop an entry or press ⌘L")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: 340)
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

    /// Checkable list of the quick-create buttons, saved to Settings › General › Empty Pane.
    private var shortcutsMenu: some View {
        let chosen = Set(EmptyPaneShortcut.resolved(model.settings.stringArray(for: .emptyPaneShortcuts)))
        return Menu("Shortcuts") {
            ForEach(EmptyPaneShortcut.allCases, id: \.self) { shortcut in
                Toggle(shortcut.title, isOn: Binding(
                    get: { chosen.contains(shortcut) },
                    set: { _ in model.toggleEmptyPaneShortcut(shortcut) }
                ))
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

private struct BlankSlotQuickButton: View {
    @Environment(\.iconPack) private var iconPack
    let shortcut: EmptyPaneShortcut
    let compact: Bool
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                IconGlyphView(glyph: glyph, size: 12)
                    .foregroundStyle(.secondary)
                if !compact {
                    Text(shortcut.buttonTitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, compact ? 10 : 11)
            .frame(height: 28)
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(hover.isHovering ? 0.6 : 0.35), lineWidth: 0.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
        .help(shortcut.title)
        .accessibilityLabel(shortcut.title)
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

/// Wraps its children onto centered rows, for the empty pane's shortcut buttons.
private struct CenteredFlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(maxWidth: proposal.width ?? .greatestFiniteMagnitude, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + CGFloat(max(0, rows.count - 1)) * lineSpacing
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(maxWidth: bounds.width, subviews: subviews) {
            var x = bounds.minX + (bounds.width - row.width) / 2
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func rows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let added = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if !current.indices.isEmpty, added > maxWidth {
                rows.append(current)
                current = Row(indices: [index], width: size.width, height: size.height)
            } else {
                current.indices.append(index)
                current.width = added
                current.height = max(current.height, size.height)
            }
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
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
            if controller.popup?.entry.id == id { controller.clearPopup() }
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
                if controller.popup?.entry.id == id { controller.clearPopup() }
            }
        }
        return true
    }
}

/// Reports a left mouse-down inside its bounds without consuming it, so clicking in any
/// content (including AppKit text views) focuses the pane.
private struct FocusOnClick: NSViewRepresentable {
    /// Focuses the pane; false when the click belongs to something above it (the popup).
    let action: () -> Bool
    /// Escape while this pane holds the keys: closes a popup, or lets go of the keys.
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
                            // After the click is handled: if nothing inside the pane took the
                            // keys (Home, blank space), this pane takes them, so the pane shows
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
