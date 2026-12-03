import AppKit
import QuartzCore
import Combine
import EditorCore
import SwiftUI

/// Layout metrics shared by `SwipeController` and `SidebarEntryRow`'s inline Save / Discard actions.
enum SwipeActionMetrics {
    static let saveWidth: Double = 46
    static let discardWidth: Double = 58
    static let buttonHeight: Double = 24
    static let cornerRadius: Double = 6
    static let buttonGap: Double = 5
    static let leadingGap: Double = 6
    static let hideWidth: Double = 50
    static let removeWidth: Double = 64
    static let terminateWidth: Double = 76

    /// The width of the buttons alone, then with the gap that separates them from the row.
    static func buttonsWidth(_ actions: SidebarSwipeActions) -> Double {
        switch actions {
        case .saveOrDiscard: saveWidth + buttonGap + discardWidth
        case let .confirm(title): title == "Remove" ? removeWidth : title == "Terminate" ? terminateWidth : hideWidth
        }
    }

    static func revealWidth(_ actions: SidebarSwipeActions) -> Double { leadingGap + buttonsWidth(actions) }
}

/// Per-window handling of two-finger swipes on sidebar entries, and the popup they open.
///
/// SwiftUI has no per-row horizontal scroll gesture, and the sidebar `List` owns scroll
/// events. A local event monitor sees each trackpad scroll event first, claims a gesture only
/// once `SwipeTracker` decides it is horizontal over a row, and lets everything else through
/// so vertical scrolling is untouched.
///
/// Published state is split across focused sub-objects (`RowState` per row, `SelectionState`,
/// `PopupState`, `LayoutState`, `CommandState`) so high-frequency trackpad tracking only
/// re-evaluates the single swiped row or popup rather than the whole window, every sidebar row,
/// main-area panes, and menu bar commands.
@MainActor
final class SwipeController: ObservableObject {
    struct Popup: Equatable {
        let id = UUID()
        var entry: SmartEntry
        /// Where the transform starts and ends, in window coordinates (top-left origin).
        var sourceFrame: CGRect
        /// True when `sourceFrame` is a visible sidebar row (used for the label handoff).
        var hasRowSource = true
        /// 0 at the row, 1 fully open. A right swipe sets it directly as the fingers move, so
        /// the entry itself turns into the popup; releases and buttons animate it.
        var fraction: Double
        /// True while the fingers drive the transform.
        var isTracking = false
        /// Interpolation from the floating card to its actual split destination.
        var paneFraction: Double = 0
        /// True when this popup originated from a pane (used under Reduce Motion).
        var startedFromPane = false
        /// Where it opens: the pointer at the row's or pane header's height. Without one it
        /// opens centered over the main area.
        var anchor: CGPoint?
        /// Leading edge beside the pointer for right-swipe / sidebar popups; trailing edge
        /// beside the pointer for left-swipe pane popups.
        var anchorEdge: PopupPlacement.Edge = .leading
        /// Non-nil when minimizing a pane straight from its pane frame into its sidebar row.
        var fixedTarget: CGRect? = nil
        /// How it was opened, which decides where it opens and how it moves there.
        var origin: Origin = .sidebar

        enum Origin: Equatable {
            /// A swipe or click on the sidebar row: grows out of the row beside the pointer.
            case sidebar
            /// A keyboard shortcut or menu command: centered in the upper third.
            case command
            /// Inside a pane (a Find result, a diff peek): beside the pane at `avoiding`, level
            /// with `source`. Both non-sidebar origins fade in with a small zoom and no travel.
            case pane(source: CGPoint, avoiding: CGRect?)
            /// A context menu in a list (the explorer): next to `source`, the right-clicked
            /// point, on the roomier side. Fades in like `.pane`.
            case pointer(source: CGPoint)
        }

        /// Set once it starts shrinking back into its row for good.
        var isDismissing = false
        /// True while the user is dragging the popup's title bar onto the main area.
        var isDragging = false
        /// True while opening from a sidebar row via Core Animation; clears once settled so the
        /// settled popup and expanding to a pane use the standard SwiftUI card and layout motion.
        var isOpeningWithCA = false
        /// Non-nil when peeking a file's Git diff without mutating `WorkspaceWindowModel.fileModes`.
        var peekMode: FileViewMode? = nil
        /// True when peeking over an already-open pane without removing that pane from the layout.
        var keepsPane = false
        /// Monotonic Core Animation command emitted whenever a spring or release animation starts.
        struct MotionSpec: Equatable {
            enum Kind: Equatable {
                case none
                case spring, paneOpen
                case release(rate: Double, from: Double, to: Double, duration: Double = Motion.releaseDuration)
            }
            var id: Int = 0
            var kind: Kind = .none
        }
        var motion = MotionSpec()
        var isPresented: Bool { fraction >= 1 && !isTracking && !isDismissing && !isDragging }
        /// 0 at the sidebar row or docked in a pane, 1 when floating as a popup.
        var floatFraction: Double {
            guard fixedTarget == nil else { return 0 }
            return min(max(fraction, 0), 1) * (1 - min(max(paneFraction, 0), 1))
        }
    }

    /// High-frequency swipe motion for a single sidebar row.
    @MainActor
    final class RowState: ObservableObject {
        @Published var offset: Double = 0
        @Published var progress: Double = 0
        @Published var isLeftSwiping = false
        @Published var isRevealed = false
        @Published var isClosing = false

        func update(offset: Double, progress: Double, isLeftSwiping: Bool,
                    isRevealed: Bool, isClosing: Bool) {
            if self.offset != offset { self.offset = offset }
            if self.progress != progress { self.progress = progress }
            if self.isLeftSwiping != isLeftSwiping { self.isLeftSwiping = isLeftSwiping }
            if self.isRevealed != isRevealed { self.isRevealed = isRevealed }
            if self.isClosing != isClosing { self.isClosing = isClosing }
        }
    }

    /// Observed only by the sidebar column to hide the stationary native selection pill while
    /// a selected row slides left.
    @MainActor
    final class SelectionState: ObservableObject {
        @Published var leftSwipingID: SmartEntry.ID?
    }

    struct PaneOpening {
        let id = UUID()
        let entry: SmartEntry
        let rowCenter: CGPoint

        func startFrame(for pane: CGRect) -> CGRect {
            let scaled = pane.insetBy(dx: pane.width * 0.04, dy: pane.height * 0.04)
            let dx = rowCenter.x - pane.midX, dy = rowCenter.y - pane.midY
            let distance = hypot(dx, dy)
            guard distance > 0 else { return scaled }
            // Follow the row's bearing, but keep the zoom local even across a wide window.
            let travel = min(distance, 32, min(pane.width, pane.height) * 0.08)
            return scaled.offsetBy(dx: dx / distance * travel, dy: dy / distance * travel)
        }
    }

    /// Transient card presentations, observed only by `MainAreaTree`.
    @MainActor
    final class PopupState: ObservableObject {
        @Published var popup: Popup?
        @Published var paneOpening: PaneOpening?
    }

    /// Observed only by views that position content over the main area (`MainAreaTree`, `TitlebarContent`).
    @MainActor
    final class LayoutState: ObservableObject {
        @Published var mainAreaFrame: CGRect = .zero
    }

    /// Observed only by `CloseAndSaveCommands` so menu bar items update only when a popup
    /// finishes opening or closes, never on trackpad scroll frames.
    @MainActor
    final class CommandState: ObservableObject {
        @Published var isPopupPresented = false
        weak var controller: SwipeController?
    }

    /// Observed only by the sidebar's drag-reorder overlay so dragging a persistent entry never
    /// rebuilds `WorkspaceWindow`, sidebar rows, `MainAreaTree`, or menu bar commands.
    @MainActor
    final class ReorderState: ObservableObject {
        @Published var draggedID: SmartEntry.ID?
        /// Local Y coordinate inside `SidebarReorderOverlay` for the active insertion line.
        @Published var indicatorLocalY: CGFloat?
        @Published var highlightsDynamic = false
    }

    let selectionState = SelectionState()
    let popupState = PopupState()
    let layoutState = LayoutState()
    let commandState = CommandState()
    let reorderState = ReorderState()

    private var rowStates: [SmartEntry.ID: RowState] = [:]
    private var activeRowIDs: Set<SmartEntry.ID> = []
    /// Rows currently sliding off-screen during immediate swipe-close removal.
    private var closingRowIDs: Set<SmartEntry.ID> = []
    private var closingGenerations: [SmartEntry.ID: Int] = [:]
    private static let slideOutOffset = -420.0

    private(set) var swipingID: SmartEntry.ID?
    /// Set throughout a left swipe (including spring-back and revealed actions) so the row's
    /// selection highlight moves with it instead of staying behind in the native List.
    private(set) var leftSwipingID: SmartEntry.ID? {
        didSet {
            if selectionState.leftSwipingID != leftSwipingID {
                selectionState.leftSwipingID = leftSwipingID
            }
        }
    }
    /// Non-nil while a dirty left-swiped row is latched open showing inline Save and Discard buttons.
    private(set) var revealedCloseID: SmartEntry.ID?
    private(set) var offset: Double = 0
    private(set) var progress: Double = 0

    var popup: Popup? {
        get { popupState.popup }
        set {
            if popupState.popup != newValue { popupState.popup = newValue }
            let presented = newValue?.isPresented == true
            if commandState.isPopupPresented != presented { commandState.isPopupPresented = presented }
        }
    }

    var mainAreaFrame: CGRect {
        get { layoutState.mainAreaFrame }
        set {
            if layoutState.mainAreaFrame != newValue { layoutState.mainAreaFrame = newValue }
        }
    }

    init() {
        commandState.controller = self
        // Remember when the menu opened by the last right-click closes, so its actions can open
        // popups level with the clicked row (`viewOrigin`).
        let center = NotificationCenter.default
        menuObservers = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // A submenu opening inside the context menu keeps the menu's click.
                    if self.contextMenuClick != nil, self.contextMenuEnded == nil { return }
                    self.contextMenuEnded = nil
                    self.contextMenuClick = self.contextClick.flatMap {
                        ProcessInfo.processInfo.systemUptime - $0.time < 1 ? $0.point : nil
                    }
                }
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.contextMenuClick != nil else { return }
                    self.contextMenuEnded = ProcessInfo.processInfo.systemUptime
                }
            },
        ]
    }

    /// Returns the per-row swipe motion state observed exclusively by `id`'s `SidebarEntryRow`.
    func rowState(for id: SmartEntry.ID) -> RowState {
        if let existing = rowStates[id] { return existing }
        let state = RowState()
        rowStates[id] = state
        return state
    }

    private func beginClosingRow(_ id: SmartEntry.ID) {
        let generation = (closingGenerations[id] ?? 0) + 1
        closingGenerations[id] = generation
        closingRowIDs.insert(id)
        revealedCloseID = nil
        offset = 0
        progress = 0
        swipingID = nil
        leftSwipingID = nil
        syncRowStates()
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.layoutDuration + 0.05) { [weak self] in
            guard let self, self.closingGenerations[id] == generation else { return }
            self.clearClosingRow(id)
        }
    }

    func clearClosingRow(_ id: SmartEntry.ID) {
        closingGenerations.removeValue(forKey: id)
        if closingRowIDs.remove(id) != nil {
            syncRowStates()
        }
    }

    func renamePopupEntry(from oldID: SmartEntry.ID, to entry: SmartEntry) {
        if var current = popup, current.entry.id == oldID {
            current.entry = entry
            popup = current
        }
    }

    private func syncRowStates() {
        var nextActive = closingRowIDs
        if let swipingID { nextActive.insert(swipingID) }
        if let leftSwipingID { nextActive.insert(leftSwipingID) }
        if let revealedCloseID { nextActive.insert(revealedCloseID) }

        for id in activeRowIDs.union(nextActive) {
            let isClosing = closingRowIDs.contains(id)
            let isSwiping = swipingID == id
            let isRevealed = revealedCloseID == id
            let isLeft = !isClosing && (leftSwipingID == id || isRevealed)
            let rowOffset = isClosing ? Self.slideOutOffset : (isSwiping ? offset : 0)
            let rowProgress = (!isClosing && isSwiping) ? progress : 0
            if let state = rowStates[id] {
                state.update(offset: rowOffset, progress: rowProgress,
                             isLeftSwiping: isLeft, isRevealed: isRevealed, isClosing: isClosing)
            } else if nextActive.contains(id) {
                let state = RowState()
                state.update(offset: rowOffset, progress: rowProgress,
                             isLeftSwiping: isLeft, isRevealed: isRevealed, isClosing: isClosing)
                rowStates[id] = state
            }
        }
        activeRowIDs = nextActive
        if activeRowIDs.isEmpty, rowStates.count > 64 {
            let mounted = Set(sidebarRows.allObjects.compactMap { $0.row?.entry.id })
            rowStates = rowStates.filter { mounted.contains($0.key) }
        }
    }

    /// Query mounted sidebar rows when a gesture needs them. A reused List cell can
    /// change entries without triggering a geometry change.
    let sidebarRows = NSHashTable<EntryDragPointer.PointerView>.weakObjects()
    /// Mounted hit views for the inline Save / Discard buttons so outside-click detection is exact.
    let revealedActionViews = NSHashTable<SwipeActionButton.HitView>.weakObjects()
    /// Mounted hit views for interactive Git status badges so right-swipes on a badge open a diff peek
    /// and clicks in the row pill's trailing margin past SwiftUI's cell host reach the badge.
    let gitBadgeViews = NSHashTable<GitBadgeHitRepresentable.HitView>.weakObjects()
    /// Mounted hit views for leading hover pin/unpin buttons so direct button hover swaps the
    /// icon with its pill and clicks in the leading pill margin reach the button.
    let pinButtonViews = NSHashTable<PinButtonHitRepresentable.HitView>.weakObjects()
    nonisolated(unsafe) private var overflowPressMonitor: Any?
    private weak var trackedOverflowView: (any SidebarOverflowPressView)?
    private weak var hoveredBadgeView: GitBadgeHitRepresentable.HitView?
    private weak var hoveredPinView: PinButtonHitRepresentable.HitView?
    /// Cached sidebar `NSTableView` so focus checks are O(1) and focus refresh only runs once per mount.
    private weak var sidebarTable: NSView?

    private var rowFrames: [SmartEntry.ID: CGRect] {
        guard let content = window?.contentView else { return [:] }
        var frames: [SmartEntry.ID: CGRect] = [:]
        for row in sidebarRows.allObjects where row.window === window && !row.visibleRect.isEmpty {
            guard let id = row.row?.entry.id, !closingRowIDs.contains(id) else { continue }
            var frame = row.convert(row.bounds, to: content)
            if !content.isFlipped { frame.origin.y = content.bounds.height - frame.maxY }
            frames[id] = frame
        }
        return frames
    }
    func preparePaneOpening(_ entry: SmartEntry, in model: WorkspaceWindowModel) {
        guard model.layout.pane(containing: entry.id) == nil, popup == nil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              !mainAreaFrame.isEmpty, let frame = rowFrames[entry.id], !frame.isEmpty else { return }
        popupState.paneOpening = PaneOpening(entry: entry, rowCenter: CGPoint(x: frame.midX, y: frame.midY))
    }

    func finishPaneOpening(id: UUID) {
        guard popupState.paneOpening?.id == id else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { popupState.paneOpening = nil }
    }

    var entryLookup: (SmartEntry.ID) -> SmartEntry? = { _ in nil }
    /// The main area's one-place rule: a popup takes its entry out of its pane. Dismissing
    /// it closes it (`false`); a swipe let go before it opened cancels it (`true`), which puts
    /// the entry back. Expanding turns it into a pane.
    var popupOpened: (SmartEntry, _ keepsPane: Bool) -> Void = { _, _ in }
    var popupDismissed: (_ cancelled: Bool) -> Void = { _ in }
    var popupExpanded: (_ peekMode: FileViewMode?) -> Void = { _ in }
    /// What a committed left swipe reveals instead of closing immediately: inline Save and
    /// Discard buttons on an edited file, or a Hide (Remove) button on a persistent entry.
    var swipeActions: (SmartEntry.ID) -> SidebarSwipeActions? = { _ in nil }
    /// A committed left swipe on a clean sidebar row: closes and collapses immediately.
    var closeEntry: (SmartEntry) -> Bool = { _ in false }
    /// Inline Save / Discard actions for a dirty sidebar entry.
    var saveAndCloseEntry: (SmartEntry) -> Bool = { _ in false }
    var discardAndCloseEntry: (SmartEntry) -> Void = { _ in }
    /// The actions latched open on `revealedCloseID`.
    private(set) var revealedActions: SidebarSwipeActions?
    private var revealedWidth: Double { revealedActions.map(SwipeActionMetrics.revealWidth) ?? 0 }
    /// Refreshes whether the sidebar outline owns keyboard focus once the sidebar table mounts.
    var refreshSidebarFocus: () -> Void = {}

    weak var window: NSWindow? {
        didSet {
            if let window, window !== oldValue {
                if sidebarTable?.window !== window { sidebarTable = nil }
                cacheSidebarTableIfNeeded()
            }
            // `-PreSwipeDisabled YES` turns swipe handling off, as a control for testing.
            guard !UserDefaults.standard.bool(forKey: "PreSwipeDisabled") else { return }
            if monitor == nil, window != nil { installMonitor() }
        }
    }

    nonisolated(unsafe) private var monitor: Any?
    nonisolated(unsafe) private var revealMonitor: Any?
    nonisolated(unsafe) private var resignKeyObserver: Any?
    private var tracker: SwipeTracker?
    private var target: CardSwipeTarget?
    /// The pinch in progress, with the entry it started on (nil for the popup).
    private var pinch: (tracker: PinchTracker, entryID: SmartEntry.ID?)?
    private var gestureOrigin: CGPoint?
    private var lastTrackTime: TimeInterval?
    var paneFrames: [String: CGRect] = [:]
    private var swallowingMomentum = false
    private var wasPastCommit = false
    private var springGeneration = 0
    private var popupMotionSequence = 0

    private func nextPopupMotion(_ kind: Popup.MotionSpec.Kind) -> Popup.MotionSpec {
        popupMotionSequence += 1
        return Popup.MotionSpec(id: popupMotionSequence, kind: kind)
    }
    /// Events held back while the axis is undecided. The list's scroll view takes over a
    /// whole gesture once it sees `began` (responsive scrolling), so `began` can't be let
    /// through until we know the gesture is vertical; then the held events are replayed.
    private var heldEvents: [NSEvent] = []
    private weak var heldScrollView: NSScrollView?

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let revealMonitor { NSEvent.removeMonitor(revealMonitor) }
        if let overflowPressMonitor { NSEvent.removeMonitor(overflowPressMonitor) }
        if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
    }

    /// Registers a sidebar row's pointer view and caches its enclosing sidebar outline view
    /// once per mount so initial sidebar focus is refreshed without per-row dispatch churn.
    func registerSidebarRow(_ view: EntryDragPointer.PointerView) {
        sidebarRows.add(view)
        guard view.window === window, let table = view.enclosingScrollView?.documentView else { return }
        guard sidebarTable !== table else { return }
        sidebarTable = table
        DispatchQueue.main.async { [weak self] in
            self?.refreshSidebarFocus()
        }
    }

    private func cacheSidebarTableIfNeeded() {
        guard let window, sidebarTable?.window !== window else { return }
        guard let table = sidebarRows.allObjects.first(where: { $0.window === window })?.enclosingScrollView?.documentView else { return }
        sidebarTable = table
        DispatchQueue.main.async { [weak self] in
            self?.refreshSidebarFocus()
        }
    }

    /// True when `view` is (or sits inside) this window's sidebar outline view.
    func isSidebarResponder(_ view: NSView) -> Bool {
        if sidebarTable?.window !== window {
            sidebarTable = sidebarRows.allObjects.first(where: { $0.window === window })?.enclosingScrollView?.documentView
        }
        guard let sidebarTable else { return false }
        return view === sidebarTable || view.isDescendant(of: sidebarTable)
    }

    /// True when `locationInWindow` lands on one of the currently revealed Save / Discard buttons.
    func isRevealedActionHit(at locationInWindow: CGPoint, in window: NSWindow) -> Bool {
        guard let revealedID = revealedCloseID else { return false }
        for view in revealedActionViews.allObjects {
            guard view.window === window, view.entryID == revealedID, !view.isHiddenOrHasHiddenAncestor else { continue }
            if view.bounds.contains(view.convert(locationInWindow, from: nil)) { return true }
        }
        return false
    }

    // MARK: Inline Save / Discard actions

    func performSaveRevealedClose(_ entry: SmartEntry) {
        guard revealedCloseID == entry.id else { return }
        if saveAndCloseEntry(entry) {
            uninstallRevealMonitors()
            withAnimation(Motion.layout) { beginClosingRow(entry.id) }
        } else {
            cancelRevealedClose()
        }
    }

    /// The Hide (Remove) button on a persistent entry.
    func performConfirmRevealedClose(_ entry: SmartEntry) {
        guard revealedCloseID == entry.id else { return }
        uninstallRevealMonitors()
        var closed = false
        withAnimation(Motion.layout) {
            closed = closeEntry(entry)
            if closed { beginClosingRow(entry.id) }
        }
        if !closed { cancelRevealedClose() }
    }

    func performDiscardRevealedClose(_ entry: SmartEntry) {
        guard revealedCloseID == entry.id else { return }
        discardAndCloseEntry(entry)
        uninstallRevealMonitors()
        withAnimation(Motion.layout) { beginClosingRow(entry.id) }
    }

    /// Slides a revealed row back to `x = 0` and closes its Save / Discard buttons.
    @discardableResult
    func cancelRevealedClose() -> Bool {
        guard revealedCloseID != nil else { return false }
        uninstallRevealMonitors()
        revealedCloseID = nil
        syncRowStates()
        springBack()
        return true
    }

    private func openRevealedClose(_ id: SmartEntry.ID, actions: SidebarSwipeActions) {
        springGeneration += 1
        revealedActions = actions
        revealedCloseID = id
        swipingID = id
        leftSwipingID = id
        syncRowStates()
        installRevealMonitors()
        withAnimation(Motion.spring) {
            offset = -revealedWidth
            progress = 1
            syncRowStates()
        }
    }

    private func installRevealMonitors() {
        uninstallRevealMonitors()
        revealMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .keyDown]
        ) { [weak self] event in
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, let revealedID = self.revealedCloseID, let window = self.window else { return false }
                if event.type == .keyDown {
                    if event.window === window, event.keyCode == 53,
                       event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                        self.cancelRevealedClose()
                        return true
                    }
                    return false
                }
                if event.window !== window,
               [.leftMouseUp, .rightMouseUp, .leftMouseDown, .rightMouseDown, .keyDown].contains(event.type) {
                    self.cancelRevealedClose()
                    return false
                }
                if self.isRevealedActionHit(at: event.locationInWindow, in: window) {
                    return false
                }
                let hitSelf = event.type == .leftMouseDown
                    && self.rowID(at: event.locationInWindow, in: window) == revealedID
                self.cancelRevealedClose()
                return hitSelf
            }
            return consumed ? nil : event
        }
        if let window {
            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.cancelRevealedClose() }
            }
        }
    }

    private func uninstallRevealMonitors() {
        if let revealMonitor { NSEvent.removeMonitor(revealMonitor) }
        revealMonitor = nil
        if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
        resignKeyObserver = nil
    }

    // MARK: Popup

    /// The open popup's frame: just right of the pointer when swiping right, or just left of
    /// the pointer when swiping left, inside the window below the toolbar while leaving the
    /// sidebar's icon column uncovered.
    func targetFrame(for popup: Popup) -> CGRect {
        if let fixedTarget = popup.fixedTarget { return fixedTarget }
        let area = mainAreaFrame
        guard area.width > 0 else { return .zero }
        let size = CGSize(width: min(area.width - 80, 760), height: min(area.height - 80, 560))
        let iconTrailing = (rowFrames.values.first?.minX ?? 16) + PopupMetrics.sidebarIconWidth
        switch popup.origin {
        case .sidebar: break
        case .command:
            return PopupPlacement.commandFrame(
                size: size, bounds: PopupPlacement.bounds(forMainArea: area, sidebarIconTrailingEdge: iconTrailing),
                centerX: area.midX)
        case let .pointer(source):
            return PopupPlacement.besidePointerFrame(
                size: size, source: source,
                bounds: PopupPlacement.bounds(forMainArea: area, sidebarIconTrailingEdge: iconTrailing),
                headerHeight: PopupMetrics.headerHeight)
        case let .pane(source, avoiding):
            return PopupPlacement.besideFrame(
                size: size, source: source, avoiding: avoiding,
                bounds: PopupPlacement.bounds(forMainArea: area, sidebarIconTrailingEdge: iconTrailing),
                headerHeight: PopupMetrics.headerHeight, centerX: area.midX)
        }
        guard let anchor = popup.anchor else {
            return CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                          width: size.width, height: size.height)
        }
        let bounds = PopupPlacement.bounds(forMainArea: area, sidebarIconTrailingEdge: iconTrailing)
        return PopupPlacement.frame(size: size, pointer: anchor, bounds: bounds,
                                    headerHeight: PopupMetrics.headerHeight, edge: popup.anchorEdge)
    }

    private func currentPointerX(fallback: CGFloat) -> CGFloat {
        if let gestureOrigin { return gestureOrigin.x }
        if let window, let contentView = window.contentView {
            return contentView.convert(window.mouseLocationOutsideOfEventStream, from: nil).x
        }
        return fallback
    }

    /// The pointer's horizontal position at the row's height, in window coordinates.
    private func anchor(for row: CGRect) -> CGPoint {
        CGPoint(x: currentPointerX(fallback: row.minX + 48), y: row.midY)
    }

    /// The pointer's horizontal position at the pane title bar's height, in window coordinates.
    private func paneAnchor(for pane: CGRect) -> CGPoint {
        CGPoint(x: currentPointerX(fallback: pane.maxX), y: pane.minY + PopupMetrics.headerHeight / 2)
    }

    /// Opens `entry` as a popup: floats from its pane if open in one, else grows out of its
    /// sidebar row. When `peekMode` is non-nil, always grows out of the sidebar row as a diff peek
    /// without disturbing an already-open file pane.
    func presentPopup(_ entry: SmartEntry, from frame: CGRect? = nil, peekMode: FileViewMode? = nil,
                      origin: Popup.Origin = .sidebar) {
        cancelRevealedClose()
        clearAllSidebarHover()
        if let open = popup, open.entry.id == entry.id, open.peekMode == peekMode, !open.isDismissing { return }
        if origin != .sidebar, peekMode == nil || paneFrames[entry.id] == nil {
            presentPopupInPlace(entry, peekMode: peekMode, origin: origin)
            return
        }
        let row = frame ?? rowFrames[entry.id]
        let fromPane = peekMode == nil && paneFrames[entry.id] != nil
        let keepsPane = peekMode != nil && paneFrames[entry.id] != nil
        if let open = popup, !open.isDismissing { popupDismissed(false) }
        popupOpened(entry, keepsPane)
        var next = Popup(entry: entry, sourceFrame: row ?? .zero, hasRowSource: row != nil,
                         fraction: fromPane ? 1 : 0, paneFraction: fromPane ? 1 : 0,
                         startedFromPane: fromPane, anchor: row.map(anchor(for:)),
                         isOpeningWithCA: !fromPane, peekMode: peekMode, keepsPane: keepsPane)
        if row == nil { next.sourceFrame = targetFrame(for: next) }
        let id = next.id
        popup = next
        // Render once at the starting frame, then animate to the popup frame.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.popup?.id == id, self.popup?.isDismissing == false else { return }
            let motion = self.nextPopupMotion(.spring)
            withAnimation(Motion.spring) {
                if fromPane {
                    self.popup?.paneFraction = 0
                } else {
                    self.popup?.fraction = 1
                }
                self.popup?.motion = motion
            }
        }
    }

    /// Opens a popup that didn't come from the sidebar where it will rest, with no travel: it
    /// fades in while zooming from 96% about its center. An entry already open in a pane still
    /// floats out of that pane as before.
    private func presentPopupInPlace(_ entry: SmartEntry, peekMode: FileViewMode?, origin: Popup.Origin) {
        let keepsPane = peekMode != nil && paneFrames[entry.id] != nil
        if peekMode == nil, paneFrames[entry.id] != nil {
            presentPopup(entry, peekMode: peekMode)
            return
        }
        if let open = popup, !open.isDismissing { popupDismissed(false) }
        popupOpened(entry, keepsPane)
        var next = Popup(entry: entry, sourceFrame: .zero, hasRowSource: false, fraction: 0,
                         anchor: nil, origin: origin, isOpeningWithCA: true,
                         peekMode: peekMode, keepsPane: keepsPane)
        let target = targetFrame(for: next)
        next.sourceFrame = target.insetBy(dx: target.width * 0.02, dy: target.height * 0.02)
        let id = next.id
        popup = next
        DispatchQueue.main.async { [weak self] in
            guard let self, self.popup?.id == id, self.popup?.isDismissing == false else { return }
            let motion = self.nextPopupMotion(.spring)
            withAnimation(Motion.spring) {
                self.popup?.fraction = 1
                self.popup?.motion = motion
            }
        }
    }

    /// The last right-click (or Control-click) in this window, in window coordinates.
    private var contextClick: (point: CGPoint, time: TimeInterval)?
    /// The right-click point while the context menu it opened is open or just closed.
    private var contextMenuClick: CGPoint?
    private var contextMenuEnded: TimeInterval?
    private var menuObservers: [NSObjectProtocol] = []

    /// The origin for a popup opened from inside a pane: the right-click point when a context
    /// menu item opened it, the pointer when a mouse event in the window did, else the center of
    /// `fallbackEntry`'s pane, avoiding the pane under that point (unless it is the current
    /// popup, which the new one replaces). `.command` when there is none of these. With
    /// `besidePointer`, it opens next to that point instead of beside the whole pane.
    func viewOrigin(fallbackEntry: SmartEntry.ID? = nil, besidePointer: Bool = false) -> Popup.Origin {
        var point: CGPoint?
        let now = ProcessInfo.processInfo.systemUptime
        if let click = contextMenuClick, contextMenuEnded.map({ now - $0 < 1 }) ?? true {
            // A context-menu item, clicked or chosen with the keyboard: open level with the
            // right-clicked row, not wherever the pointer ended up in the menu.
            point = click
        } else if let event = NSApp.currentEvent, let window, event.window === window,
                  [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseUp].contains(event.type),
                  let content = window.contentView {
            var p = content.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if !content.isFlipped { p.y = content.bounds.height - p.y }
            point = p
        }
        if point == nil, let id = fallbackEntry, let pane = paneFrames[id] {
            point = CGPoint(x: pane.midX, y: pane.midY)
        }
        if SwipeDebug.enabled {
            SwipeDebug.log("viewOrigin event=\(NSApp.currentEvent?.type.rawValue ?? 0) inWindow=\(NSApp.currentEvent?.window === window) context=\(contextClick.map { "\($0.point)" } ?? "nil") point=\(point.map { "\($0)" } ?? "nil")")
        }
        guard let point, mainAreaFrame.contains(point) else { return .command }
        if besidePointer { return .pointer(source: point) }
        if let popup, !popup.isDismissing, targetFrame(for: popup).contains(point) {
            return .pane(source: point, avoiding: nil)
        }
        return .pane(source: point, avoiding: paneFrames.values.first(where: { $0.contains(point) }))
    }

    /// Minimizes an open pane directly into its sidebar row without closing its buffer or prompting.
    func minimizePane(_ entry: SmartEntry) {
        cancelRevealedClose()
        let pane = paneFrames[entry.id]
        let row = rowFrames[entry.id]
        if let open = popup, !open.isDismissing { popupDismissed(false) }
        popupOpened(entry, false)
        popupDismissed(false)
        guard let pane, let row else {
            popup = nil
            return
        }
        let next = Popup(entry: entry, sourceFrame: row, hasRowSource: true,
                         fraction: 1, paneFraction: 0, startedFromPane: true,
                         fixedTarget: pane, isDismissing: true)
        let id = next.id
        popup = next
        DispatchQueue.main.async { [weak self] in
            guard let self, self.popup?.id == id, self.popup?.isDismissing == true else { return }
            withAnimation(Motion.spring) { self.popup?.fraction = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + Motion.duration) { [weak self] in
                guard let self, self.popup?.id == id, self.popup?.isDismissing == true else { return }
                self.popup = nil
            }
        }
    }

    /// Shrinks the popup back into its row. `rate` is the transform's speed in fractions per
    /// second when a swipe lets go (negative while shrinking), so the spring continues it.
    func dismissPopup(rate: Double = 0, cancelled: Bool = false) {
        // Once only: the model ending the popup calls back here, and a second plain spring
        // would restart the shrink from rest, dropping a flick's speed.
        guard var current = popup, !current.isDismissing else { return }
        if SwipeDebug.enabled { SwipeDebug.log("dismiss rate=\(rate) cancelled=\(cancelled)") }
        if let frame = rowFrames[current.entry.id] {
            current.sourceFrame = frame
            current.hasRowSource = true
        } else {
            current.sourceFrame = targetFrame(for: current)
            current.hasRowSource = false
        }
        current.isTracking = false
        current.isDismissing = true
        let id = current.id
        popup = current
        popupDismissed(cancelled)
        let duration = Motion.duration
        let kind: Popup.MotionSpec.Kind = rate == 0 ? .spring : .release(rate: rate, from: current.fraction, to: 0, duration: duration)
        let animation = rate == 0 ? Motion.spring : Motion.release(rate: rate, from: current.fraction, to: 0, duration: duration)
        let motion = nextPopupMotion(kind)
        withAnimation(animation) {
            popup?.fraction = 0
            popup?.motion = motion
        }
        // The animation's completion callback didn't fire reliably here; remove the card
        // after the spring's duration instead, unless it was replaced meanwhile.
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, let popup = self.popup, popup.id == id, popup.isDismissing else { return }
            self.popup = nil
        }
    }

    /// Hands a popup (including a dismissing one) directly to the layout when its entry is open in a pane.
    func clearPopup() {
        popup = nil
    }

    func endPopupIfShownInLayout(_ layout: MainAreaLayout) {
        if let popup, !popup.keepsPane, layout.pane(containing: popup.entry.id) != nil {
            self.popup = nil
        }
    }

    func expandPopup() {
        guard let current = popup, current.isPresented else { return }
        popupExpanded(current.peekMode)
        popup = nil
    }

    /// Hands a finished (or interacted-with) Core Animation opening popup over to the live SwiftUI
    /// `EntryCard` on the same frame without triggering an implicit SwiftUI animation.
    func finishOpeningAnimation(id: UUID) {
        guard popup?.id == id, popup?.isOpeningWithCA == true else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            popup?.isOpeningWithCA = false
        }
    }

    // MARK: Swipe tracking

    private func installMonitor() {
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.scrollWheel, .magnify, .leftMouseDown, .rightMouseDown, .keyDown]
        ) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return consumed ? nil : event
        }
    }

    /// Returns true when the event belongs to a claimed horizontal swipe.
    private func handle(_ event: NSEvent) -> Bool {
        // Checked first: the rest of a pinch that opened a pane must not cut its animation short.
        if event.type == .magnify { return handlePinch(event) }
        if let opening = popupState.paneOpening, event.window === window {
            finishPaneOpening(id: opening.id)
        }
        if event.type != .scrollWheel {
            guard let window, event.window === window else { return false }
            if event.type == .rightMouseDown
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
                contextClick = (windowPoint(event.locationInWindow, in: window), event.timestamp)
            }
            if let popup, popup.isOpeningWithCA, popup.isPresented {
                if event.type == .leftMouseDown || event.type == .rightMouseDown {
                    if targetFrame(for: popup).contains(windowPoint(event.locationInWindow, in: window)) {
                        finishOpeningAnimation(id: popup.id)
                    }
                } else if event.type == .keyDown, event.keyCode != 53 {
                    // Non-Escape keys (typing, arrows, ⌘↩) hand off immediately; Escape reverses via CA.
                    finishOpeningAnimation(id: popup.id)
                }
            }
            if event.type == .leftMouseDown, beginOverflowSidebarButtonPress(for: event, in: window) {
                return true
            }
            return false
        }
        if SwipeDebug.enabled {
            SwipeDebug.log("event window=\(event.window === window) eventWin=\(event.window?.windowNumber ?? -1) mine=\(window?.windowNumber ?? -1) precise=\(event.hasPreciseScrollingDeltas) phase=\(event.phase.rawValue) momentum=\(event.momentumPhase.rawValue) dx=\(event.scrollingDeltaX) dy=\(event.scrollingDeltaY) inverted=\(event.isDirectionInvertedFromDevice) loc=\(event.locationInWindow)")
        }
        guard let window, event.window === window, event.hasPreciseScrollingDeltas else { return false }

        if !event.momentumPhase.isEmpty {
            // Inertia after a claimed swipe must not scroll the list.
            if swallowingMomentum {
                if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                    swallowingMomentum = false
                }
                return true
            }
            return false
        }

        let phase = event.phase
        if phase.contains(.began) {
            swallowingMomentum = false
            if SwipeDebug.enabled {
                SwipeDebug.log("began hit=\(String(describing: rowID(at: event.locationInWindow, in: window))) frames=\(rowFrames.sorted { $0.value.minY < $1.value.minY }.map { "\($0.key)@\(Int($0.value.minY))" })")
            }
            if SwipeDebug.enabled { SwipeDebug.log("began popup=\(popup.map { "\($0.entry.id) f=\($0.fraction) tracking=\($0.isTracking)" } ?? "nil")") }
            if let popup, !popup.isPresented { return false }
            let point = windowPoint(event.locationInWindow, in: window)
            // Left of the main area and below the title bar: the sidebar (empty when collapsed).
            let inSidebar = point.x < mainAreaFrame.minX && point.y >= mainAreaFrame.minY
            let nextTarget = CardSwipeTarget.at(point,
                                                popup: popup.map(targetFrame(for:)), panes: paneFrames,
                                                row: rowID(at: event.locationInWindow, in: window),
                                                headerHeight: PopupMetrics.headerHeight,
                                                inSidebar: inSidebar,
                                                revealedClose: revealedCloseID,
                                                gitBadge: gitBadgeHit(at: event.locationInWindow, in: window))
            if revealedCloseID != nil {
                if case .revealedClose = nextTarget {
                    clearTransientGesture()
                } else {
                    cancelRevealedClose()
                    resetTracking()
                }
            } else {
                resetTracking()
            }
            target = nextTarget
            guard target != nil else { return false }
            if case .popup = nextTarget, let popup, popup.isOpeningWithCA, popup.isPresented {
                finishOpeningAnimation(id: popup.id)
            }
            gestureOrigin = point
            lastTrackTime = event.timestamp
            tracker = SwipeTracker()
            heldEvents = [event]
            heldScrollView = scrollView(at: event.locationInWindow, in: window)
            return true
        }

        guard var current = tracker, let target else { return false }

        if phase.contains(.changed) {
            // Finger travel: with natural scrolling the deltas already follow the fingers.
            let sign: Double = event.isDirectionInvertedFromDevice ? 1 : -1
            let axis = current.move(dx: sign * event.scrollingDeltaX, dy: sign * event.scrollingDeltaY,
                                    time: event.timestamp)
            tracker = current
            switch axis {
            case .undecided:
                heldEvents.append(event)
                return true
            case .vertical:
                clearAllSidebarHover()
                if case .revealedClose = target { cancelRevealedClose() }
                heldEvents.append(event)
                releaseHeldEvents()
                resetTracking()
                return true
            case .horizontal:
                clearAllSidebarHover()
                heldEvents = []
                switch target {
                case .popup:
                    trackPopup(current)
                case let .revealedClose(id):
                    trackRevealedClose(current, id: id)
                case let .paneTitle(id):
                    trackPaneTitle(current, id: id)
                case let .sidebar(id, hasPane, peekMode):
                    let canOpen = !hasPane || peekMode != nil
                    if canOpen || current.travelX <= 0 || swipingID != nil {
                        track(current, id: id, canOpen: canOpen, peekMode: peekMode, time: event.timestamp)
                    }
                }
                return true
            }
        }

        if phase.contains(.ended) || phase.contains(.cancelled) {
            if current.axis == .horizontal {
                let outcome = phase.contains(.cancelled) ? .cancel : current.end()
                swallowingMomentum = true
                let speed = current.releaseSpeed(at: event.timestamp)
                self.target = nil
                gestureOrigin = nil
                lastTrackTime = nil
                tracker = nil
                wasPastCommit = false
                switch target {
                case .popup:
                    guard popup?.isTracking == true else { return true }
                    switch outcome {
                    case .openPopup:
                        popup?.isTracking = false
                        expandPopup()
                    case .close: dismissPopup(rate: min(current.closingRate(speed: speed), 0))
                    case .cancel: reopenPopup(rate: max(current.closingRate(speed: speed), 0))
                    }
                case .paneTitle:
                    if popup?.isTracking == true {
                        if outcome == .close { reopenPopup(paneRate: min(current.closingRate(speed: speed), 0)) }
                        else { cancelPaneSwipe() }
                    }
                case .revealedClose:
                    if !phase.contains(.cancelled)
                        && current.shouldDismissRevealedActions(revealWidth: revealedWidth) {
                        cancelRevealedClose()
                    } else if revealedCloseID != nil {
                        withAnimation(Motion.spring) {
                            offset = -revealedWidth
                            progress = 1
                            syncRowStates()
                        }
                    }
                case let .sidebar(id, _, _):
                    let rate: Double
                    if outcome == .openPopup, let currentFraction = popup?.fraction, currentFraction < 1 {
                        rate = max(speed / current.configuration.transformDistance, 0)
                    } else {
                        rate = current.transformRate(speed: speed)
                    }
                    finish(outcome, id: id, rate: rate)
                }
                return true
            }
            // A touch that never moved far enough: give the list the whole gesture.
            heldEvents.append(event)
            releaseHeldEvents()
            if case .revealedClose = target {
                clearTransientGesture()
            } else {
                resetTracking()
            }
            return true
        }
        return current.axis == .horizontal || !heldEvents.isEmpty
    }

    // MARK: Pinch

    /// Pinching in anywhere over a pane shrinks it into a popup and, further, into its sidebar
    /// row; over the popup, pinching in minimizes it and spreading expands it into its pane;
    /// spreading on a sidebar row not open in a pane grows it into a popup and, further, a pane.
    private func handlePinch(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        let phase = event.phase
        if phase.contains(.began) {
            endPinch(cancelled: true)
            guard tracker == nil, revealedCloseID == nil else { return false }
            let point = windowPoint(event.locationInWindow, in: window)
            if let popup {
                guard popup.isPresented, targetFrame(for: popup).contains(point) else { return false }
                finishOpeningAnimation(id: popup.id)
                pinch = (PinchTracker(start: .popup), nil)
            } else if let pane = paneFrames.first(where: { $0.value.contains(point) }) {
                pinch = (PinchTracker(start: .pane), pane.key)
            } else if point.x < mainAreaFrame.minX, let id = rowID(at: event.locationInWindow, in: window),
                      paneFrames[id] == nil {
                pinch = (PinchTracker(start: .row), id)
            } else {
                return false
            }
            return true
        }
        guard var current = pinch else { return false }
        if phase.contains(.changed) {
            current.tracker.move(event.magnification, time: event.timestamp)
            pinch = current
            trackPinch(current.tracker, entryID: current.entryID)
            return true
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            endPinch(cancelled: phase.contains(.cancelled), at: event.timestamp)
            return true
        }
        return true
    }

    private func trackPinch(_ tracker: PinchTracker, entryID: SmartEntry.ID?) {
        if tracker.start == .row, let id = entryID {
            if popup == nil {
                guard tracker.isActive, let entry = entryLookup(id), let frame = rowFrames[id] else { return }
                popupOpened(entry, false)
                popup = Popup(entry: entry, sourceFrame: frame, hasRowSource: true,
                              fraction: 0, isTracking: true, anchor: anchor(for: frame),
                              isOpeningWithCA: true)
            }
        } else if let paneID = entryID {
            if popup == nil {
                guard tracker.isActive, let pane = paneFrames[paneID], let entry = entryLookup(paneID) else { return }
                let row = rowFrames[paneID]
                popupOpened(entry, false)
                var next = Popup(entry: entry, sourceFrame: row ?? .zero, hasRowSource: row != nil,
                                 fraction: 1, isTracking: true, paneFraction: 1,
                                 startedFromPane: true, anchor: paneAnchor(for: pane), anchorEdge: .trailing)
                if row == nil { next.sourceFrame = targetFrame(for: next) }
                popup = next
            }
        } else if popup?.isTracking == false {
            guard tracker.isActive, var current = popup else { return }
            if let frame = rowFrames[current.entry.id] {
                current.sourceFrame = frame
                current.hasRowSource = true
            } else {
                current.sourceFrame = targetFrame(for: current)
                current.hasRowSource = false
            }
            current.startedFromPane = false
            current.isOpeningWithCA = false
            current.isTracking = true
            popup = current
        }
        guard let current = popup, current.isTracking, pinch != nil else { return }
        if !pinchStagesSet {
            pinchStagesSet = true
            setPinchStages(for: current)
        }
        guard let tracker = pinch?.tracker else { return }
        let fractions = tracker.fractions
        // Past the popup, the live card takes over from the Core Animation host to move into the pane.
        if fractions.pane > 0, current.isOpeningWithCA {
            finishOpeningAnimation(id: current.id)
        }
        popup?.paneFraction = fractions.pane
        popup?.fraction = fractions.popup
        if tracker.stage != pinchStage {
            pinchStage = tracker.stage
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }

    private var pinchStagesSet = false
    private var pinchStage: PinchTracker.Outcome = .cancel

    /// Sizes each stage from the frames the card moves between, so it scales with the fingers.
    private func setPinchStages(for popup: Popup) {
        guard var current = pinch else { return }
        let popupSize = targetFrame(for: popup).size
        let rowSize = rowFrames[popup.entry.id]?.size ?? .zero
        let paneSize = current.entryID.flatMap { paneFrames[$0]?.size } ?? mainAreaFrame.size
        let toRow = PinchTracker.stage(from: popupSize, to: rowSize)
        let toPane = PinchTracker.stage(from: popupSize, to: paneSize)
        switch current.tracker.start {
        case .pane: current.tracker.setStages(first: toPane, second: toRow)
        case .row: current.tracker.setStages(first: toRow, second: toPane)
        case .popup: current.tracker.setStages(first: toRow, second: toPane)
        }
        pinch = current
        if SwipeDebug.enabled {
            SwipeDebug.log("pinch stages popup=\(popupSize) row=\(rowSize) pane=\(paneSize) toPane=\(toPane) toRow=\(toRow)")
        }
    }

    private func endPinch(cancelled: Bool, at time: TimeInterval? = nil) {
        guard let current = pinch else { return }
        pinch = nil
        pinchStagesSet = false
        pinchStage = .cancel
        guard popup?.isTracking == true else { return }
        let outcome = cancelled ? .cancel : current.tracker.end(at: time)
        if SwipeDebug.enabled {
            SwipeDebug.log("pinch end \(outcome) logScale=\(current.tracker.logScale) p=\(current.tracker.progress) v=\(current.tracker.velocity)")
        }
        switch (current.tracker.start, outcome) {
        case (.row, .cancel): dismissPopup(cancelled: true)
        case (.pane, .cancel):
            // Settle back into the pane before handing it to the layout, instead of snapping.
            guard let id = popup?.id else { return }
            popup?.isTracking = false
            withAnimation(Motion.spring) {
                popup?.fraction = 1
                popup?.paneFraction = 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Motion.duration) { [weak self] in
                guard let self, self.popup?.id == id, self.popup?.isDismissing == false else { return }
                self.cancelPaneSwipe()
            }
        case (_, .popup), (.popup, .cancel): reopenPopup()
        case (_, .sidebar): dismissPopup()
        case (_, .pane):
            popup?.isTracking = false
            expandPopup()
        }
    }

    /// Replays held events to the list's scroll view, which then tracks the rest itself.
    /// Without one (a swipe that started outside an open popup), the window routes them.
    private func releaseHeldEvents() {
        let events = heldEvents
        heldEvents = []
        if let scrollView = heldScrollView {
            for held in events { scrollView.scrollWheel(with: held) }
        } else if let window {
            for held in events { window.sendEvent(held) }
        }
    }

    /// Left moves toward the sidebar row. Right moves toward the destination pane.
    private func trackPopup(_ tracker: SwipeTracker) {
        guard var current = popup else { return }
        if !current.isTracking {
            // The row may have moved (scrolling) since the popup opened.
            if let frame = rowFrames[current.entry.id] {
                current.sourceFrame = frame
                current.hasRowSource = true
            } else {
                current.sourceFrame = targetFrame(for: current)
                current.hasRowSource = false
            }
            current.startedFromPane = false
            current.isOpeningWithCA = false
            current.isTracking = true
        }
        current.fraction = tracker.closingFraction
        current.paneFraction = min(tracker.transformFraction, 1)
        popup = current
        if (tracker.isPastCloseCommit || tracker.isPastCommit) != wasPastCommit {
            wasPastCommit = tracker.isPastCloseCommit || tracker.isPastCommit
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }

    private func trackPaneTitle(_ tracker: SwipeTracker, id: String) {
        if popup == nil {
            guard tracker.travelX < 0, let pane = paneFrames[id], let entry = entryLookup(id) else { return }
            let row = rowFrames[id]
            popupOpened(entry, false)
            var next = Popup(entry: entry, sourceFrame: row ?? .zero, hasRowSource: row != nil,
                             fraction: 1, isTracking: true, paneFraction: tracker.closingFraction,
                             startedFromPane: true, anchor: paneAnchor(for: pane), anchorEdge: .trailing)
            if row == nil { next.sourceFrame = targetFrame(for: next) }
            popup = next
        } else {
            popup?.paneFraction = tracker.closingFraction
        }
        if tracker.isPastCloseCommit != wasPastCommit {
            wasPastCommit = tracker.isPastCloseCommit
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }

    private func trackRevealedClose(_ tracker: SwipeTracker, id: SmartEntry.ID) {
        springGeneration += 1
        swipingID = id
        leftSwipingID = id
        let nextOffset = tracker.revealedActionOffset(revealWidth: revealedWidth)
        offset = nextOffset
        progress = min(abs(nextOffset) / revealedWidth, 1)
        syncRowStates()
    }

    private func cancelPaneSwipe() {
        popupDismissed(true)
        popup = nil
    }

    /// Springs a popup back to fully open (from a partial dismiss or a committed pane-title swipe).
    private func reopenPopup(rate: Double = 0, paneRate: Double = 0) {
        popup?.isTracking = false
        let kind: Popup.MotionSpec.Kind
        let animation: Animation
        if paneRate != 0 {
            let from = popup?.paneFraction ?? 0
            kind = .release(rate: paneRate, from: from, to: 0)
            animation = Motion.release(rate: paneRate, from: from, to: 0)
        } else if rate != 0 {
            let from = popup?.fraction ?? 1
            kind = .release(rate: rate, from: from, to: 1)
            animation = Motion.release(rate: rate, from: from, to: 1)
        } else {
            kind = .spring
            animation = Motion.spring
        }
        let motion = nextPopupMotion(kind)
        withAnimation(animation) {
            popup?.fraction = 1
            popup?.paneFraction = 0
            popup?.motion = motion
        }
    }

    /// Converts a window location to the top-left coordinates the row and popup frames use.
    private func windowPoint(_ locationInWindow: CGPoint, in window: NSWindow) -> CGPoint {
        guard let contentView = window.contentView else { return locationInWindow }
        var point = contentView.convert(locationInWindow, from: nil)
        if !contentView.isFlipped { point.y = contentView.bounds.height - point.y }
        return point
    }

    private func scrollView(at locationInWindow: CGPoint, in window: NSWindow) -> NSScrollView? {
        guard let contentView = window.contentView,
              let superview = contentView.superview ?? Optional(contentView) else { return nil }
        let point = superview.convert(locationInWindow, from: nil)
        return contentView.hitTest(point)?.enclosingScrollView
    }

    /// Right: the entry grows out of its row toward the popup frame with the fingers.
    /// Left: the row (with its selection highlight) slides to reveal the close hint — or, for
    /// edited files, inline Save and Discard buttons.
    /// Maximum upward transform growth rate while fingers are down (fractions per second).
    /// Deliberate drags track 1:1, while very fast flicks cannot teleport straight to `1.0` in
    /// one event before release, guaranteeing a visible Core Animation zoom from the row.
    private static let maxTrackingGrowthRate: Double = 4.0

    private func track(_ tracker: SwipeTracker, id: SmartEntry.ID, canOpen: Bool,
                       peekMode: FileViewMode?, time: TimeInterval) {
        if canOpen && (tracker.travelX > 0 || popup != nil) {
            if popup == nil, let entry = entryLookup(id), let frame = rowFrames[id] {
                let keepsPane = peekMode != nil && paneFrames[id] != nil
                if peekMode != nil { clearGitBadgeHover(for: id) }
                popupOpened(entry, keepsPane)
                popup = Popup(entry: entry, sourceFrame: frame, hasRowSource: true,
                              fraction: 0, isTracking: true, anchor: anchor(for: frame),
                              isOpeningWithCA: true, peekMode: peekMode, keepsPane: keepsPane)
            }
            let dt = max(min(time - (lastTrackTime ?? time), 0.05), 1.0 / 120.0)
            let target = tracker.transformFraction
            let current = popup?.fraction ?? 0
            popup?.fraction = target > current
                ? min(target, current + dt * Self.maxTrackingGrowthRate)
                : target
            lastTrackTime = time
        }
        let actions = swipeActions(id)
        let revealWidth = actions.map(SwipeActionMetrics.revealWidth)
        let nextOffset = revealWidth.map { tracker.leftRevealOffset(revealWidth: $0) }
            ?? min(tracker.displayOffset, 0)
        springGeneration += 1
        swipingID = id
        if nextOffset < 0 {
            leftSwipingID = id
        } else if revealedCloseID != id {
            leftSwipingID = nil
        }
        offset = nextOffset
        progress = nextOffset < 0
            ? (revealWidth.map { min(abs(nextOffset) / $0, 1) } ?? tracker.commitProgress)
            : 0
        syncRowStates()

        // A tick when crossing the commit point, like the click into a Force Touch preview.
        let pastCommit = (canOpen && tracker.isPastCommit) || tracker.isPastCloseCommit
        if pastCommit != wasPastCommit {
            wasPastCommit = pastCommit
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }

    /// `rate`: the transform's speed when the fingers lifted, in fractions per second.
    private func finish(_ outcome: SwipeTracker.Outcome, id: SmartEntry.ID, rate: Double = 0) {
        wasPastCommit = false
        // A committed left swipe closes a clean entry immediately (gliding left as its row
        // collapses), or latches open inline Save / Discard buttons on an edited file.
        if outcome == .close, popup?.isTracking != true, let entry = entryLookup(id) {
            if let actions = swipeActions(id) {
                openRevealedClose(id, actions: actions)
                return
            }
            var closed = false
            withAnimation(Motion.layout) {
                closed = closeEntry(entry)
                if closed { beginClosingRow(id) }
            }
            if closed { return }
        }
        if popup?.isTracking == true {
            if outcome == .openPopup {
                let from = popup?.fraction ?? 0
                let motion = nextPopupMotion(.release(rate: rate, from: from, to: 1))
                withAnimation(Motion.release(rate: rate, from: from, to: 1)) {
                    popup?.isTracking = false
                    popup?.fraction = 1
                    popup?.motion = motion
                }
            } else {
                dismissPopup(rate: min(rate, 0), cancelled: true)
            }
        }
        springBack()
    }

    private func springBack() {
        springGeneration += 1
        let generation = springGeneration
        withAnimation(Motion.spring) {
            offset = 0
            progress = 0
            syncRowStates()
        }
        // Keep `leftSwipingID` until the spring settles so the moving highlight pill returns
        // all the way to x = 0 before handing back to the native List selection.
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.duration) { [weak self] in
            guard let self, self.springGeneration == generation,
                  self.offset == 0, self.revealedCloseID == nil else { return }
            self.swipingID = nil
            self.leftSwipingID = nil
            self.syncRowStates()
        }
    }

    func beginRowDrag(entry: SmartEntry) {
        cancelRevealedClose()
        clearAllSidebarHover()
        swallowingMomentum = false
        resetTracking()
        reorderState.draggedID = entry.isPersistent ? entry.id : nil
        reorderState.indicatorLocalY = nil
    }

    func endRowDrag() {
        if reorderState.draggedID != nil { reorderState.draggedID = nil }
        if reorderState.indicatorLocalY != nil { reorderState.indicatorLocalY = nil }
        refreshHoverAfterLayout()
    }

    /// Resolves a persistent-entry drag pointer in `window` to an insertion slot and overlay-local Y.
    func reorderTarget(
        for draggedID: SmartEntry.ID,
        at locationInWindow: CGPoint,
        in window: NSWindow,
        overlayView: NSView,
        visiblePersistentIDs: [SmartEntry.ID],
        firstDynamicID: SmartEntry.ID?
    ) -> (slot: SidebarReorderTarget.Slot, localY: CGFloat, dynamic: Bool)? {
        guard let content = window.contentView else { return nil }
        let frames = rowFrames
        let rows: [SidebarReorderTarget.Row] = visiblePersistentIDs.compactMap { id in
            guard let frame = frames[id] else { return nil }
            return SidebarReorderTarget.Row(id: id, minY: Double(frame.minY), maxY: Double(frame.maxY))
        }

        let separatorY: Double?
        if let firstDynamicID, let dynamicFrame = frames[firstDynamicID], let lastPersistent = rows.last {
            separatorY = (lastPersistent.maxY + Double(dynamicFrame.minY)) / 2
        } else {
            separatorY = nil
        }
        let point = windowPoint(locationInWindow, in: window)
        if visiblePersistentIDs.isEmpty, SmartEntry.isFileOrFolderID(draggedID) {
            let y = overlayView.convert(locationInWindow, from: nil).y
            let dynamic = y > SidebarReorderTarget.edgeReach
            return (.init(beforeID: nil, lineY: point.y), dynamic ? SidebarReorderTarget.edgeReach : 2, dynamic)
        }
        let boundary = separatorY ?? rows.last.map { $0.maxY + SidebarReorderTarget.edgeReach }
        if SmartEntry.isFileOrFolderID(draggedID), boundary.map({ point.y > $0 }) ?? true {
            let y = boundary ?? 0
            let contentY = content.isFlipped ? y : content.bounds.height - y
            let localY = overlayView.convert(CGPoint(x: 0, y: contentY), from: content).y
            return (.init(beforeID: nil, lineY: y), max(0, localY), true)
        }
        guard let resolved = SidebarReorderTarget.resolve(
            draggedID: draggedID,
            rows: rows,
            pointerY: Double(point.y),
            separatorY: separatorY
        ) else { return nil }

        // If the bottom-most persistent rows are scrolled offscreen, dropping after the last
        // visible persistent row inserts before the first offscreen persistent row rather than at end.
        let beforeID: SmartEntry.ID?
        if let resolvedBefore = resolved.beforeID {
            beforeID = resolvedBefore
        } else if let lastVisibleID = rows.last?.id,
                  let idx = visiblePersistentIDs.firstIndex(of: lastVisibleID),
                  idx + 1 < visiblePersistentIDs.count {
            beforeID = visiblePersistentIDs[idx + 1]
        } else {
            beforeID = nil
        }

        let contentY = content.isFlipped ? CGFloat(resolved.lineY) : content.bounds.height - CGFloat(resolved.lineY)
        let localY = overlayView.convert(CGPoint(x: 0, y: contentY), from: content).y
        return (SidebarReorderTarget.Slot(beforeID: beforeID, lineY: resolved.lineY), localY, false)
    }

    /// Temporarily hides the popup and scrim so the user can see and drop onto the panes behind it.
    func beginPopupDrag() {
        cancelRevealedClose()
        swallowingMomentum = false
        resetTracking()
        guard let id = popup?.id, popup?.isPresented == true else { return }
        if popup?.isOpeningWithCA == true { finishOpeningAnimation(id: id) }
        withAnimation(.easeInOut(duration: 0.14)) {
            popup?.isDragging = true
        }
    }

    /// Restores the popup if the drag was cancelled or dropped outside this window's main area.
    func endPopupDrag() {
        guard let id = popup?.id, popup?.isDragging == true else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.popup?.id == id, self.popup?.isDragging == true else { return }
            withAnimation(.easeInOut(duration: 0.14)) {
                self.popup?.isDragging = false
            }
        }
    }

    private func clearTransientGesture() {
        tracker = nil
        target = nil
        gestureOrigin = nil
        lastTrackTime = nil
        heldEvents = []
        heldScrollView = nil
        wasPastCommit = false
    }

    private func resetTracking() {
        let previousTarget = target
        clearTransientGesture()
        if popup?.isTracking == true {
            switch previousTarget {
            case .popup: reopenPopup()
            case .paneTitle: cancelPaneSwipe()
            default: dismissPopup(cancelled: true)
            }
        }
        if swipingID != nil, revealedCloseID == nil {
            if offset != 0 {
                springBack()
            } else {
                swipingID = nil
                leftSwipingID = nil
                syncRowStates()
            }
        }
    }

    private func clippedWindowFrame(of view: NSView, in window: NSWindow) -> CGRect? {
        guard let content = window.contentView else { return nil }
        var frame = view.convert(view.bounds, to: content)
        if !content.isFlipped { frame.origin.y = content.bounds.height - frame.maxY }
        if let clip = view.enclosingScrollView?.contentView {
            var clipRect = clip.bounds
            let clipInsets = clip.contentInsets
            clipRect.origin.x += clipInsets.left
            clipRect.size.width -= (clipInsets.left + clipInsets.right)
            clipRect.origin.y += (clip.isFlipped ? clipInsets.top : clipInsets.bottom)
            clipRect.size.height -= (clipInsets.top + clipInsets.bottom)
            var visible = clip.convert(clipRect, to: content)
            if !content.isFlipped { visible.origin.y = content.bounds.height - visible.maxY }
            frame = frame.intersection(visible)
        }
        return frame.isEmpty ? nil : frame
    }

    private func gitBadgeView(at locationInWindow: CGPoint, in window: NSWindow) -> GitBadgeHitRepresentable.HitView? {
        let point = windowPoint(locationInWindow, in: window)
        for view in gitBadgeViews.allObjects where view.window === window && view.isInteractive && !view.visibleRect.isEmpty {
            // The hit view spans the full row height and symmetric horizontal margins out to the
            // selection pill's trailing edge, so hover, click, and right-swipe share one rect.
            if let frame = clippedWindowFrame(of: view, in: window), frame.contains(point) {
                return view
            }
        }
        return nil
    }

    private func pinButtonView(at locationInWindow: CGPoint, in window: NSWindow) -> PinButtonHitRepresentable.HitView? {
        let point = windowPoint(locationInWindow, in: window)
        for view in pinButtonViews.allObjects where view.window === window && view.isInteractive && !view.visibleRect.isEmpty {
            if let frame = clippedWindowFrame(of: view, in: window), frame.contains(point) {
                return view
            }
        }
        return nil
    }

    func updateSidebarHover(at locationInWindow: CGPoint, in window: NSWindow) {
        guard window.isKeyWindow, window.attachedSheet == nil,
              popup == nil, swipingID == nil, revealedCloseID == nil,
              let content = window.contentView, let parent = content.superview,
              let hit = content.hitTest(parent.convert(locationInWindow, from: nil)),
              !(hit is NSScroller)
        else {
            clearAllSidebarHover()
            return
        }
        let nextBadge: GitBadgeHitRepresentable.HitView?
        if let candidate = gitBadgeView(at: locationInWindow, in: window),
           (hit === candidate || hit.isDescendant(of: candidate) || isSidebarResponder(hit)) {
            nextBadge = candidate
        } else {
            nextBadge = nil
        }
        let nextPin: PinButtonHitRepresentable.HitView?
        if let candidate = pinButtonView(at: locationInWindow, in: window),
           (hit === candidate || hit.isDescendant(of: candidate) || isSidebarResponder(hit)) {
            nextPin = candidate
        } else {
            nextPin = nil
        }

        if hoveredBadgeView !== nextBadge {
            hoveredBadgeView?.setHovered(false)
            hoveredBadgeView = nextBadge
            nextBadge?.setHovered(true)
            if SwipeDebug.enabled {
                let p = windowPoint(locationInWindow, in: window)
                SwipeDebug.log("badge hover -> \(nextBadge?.entryID ?? "nil") at (\(String(format: "%.1f", p.x)),\(String(format: "%.1f", p.y)))")
            }
        }
        if hoveredPinView !== nextPin {
            hoveredPinView?.setHovered(false)
            hoveredPinView = nextPin
            nextPin?.setHovered(true)
            if SwipeDebug.enabled {
                let p = windowPoint(locationInWindow, in: window)
                SwipeDebug.log("pin hover -> \(nextPin?.entryID ?? "nil") at (\(String(format: "%.1f", p.x)),\(String(format: "%.1f", p.y)))")
            }
        }
    }

    func clearAllSidebarHover() {
        if let hoveredBadgeView {
            hoveredBadgeView.setHovered(false)
            self.hoveredBadgeView = nil
            if SwipeDebug.enabled { SwipeDebug.log("badge hover -> nil (cleared)") }
        }
        if let hoveredPinView {
            hoveredPinView.setHovered(false)
            self.hoveredPinView = nil
            if SwipeDebug.enabled { SwipeDebug.log("pin hover -> nil (cleared)") }
        }
    }

    /// Re-evaluates sidebar hover after a pin/unpin layout animation settles so a row sliding
    /// under a stationary pointer updates cleanly.
    func refreshHoverAfterLayout() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.layoutDuration + 0.05) { [weak self] in
            guard let self, let window = self.window, window.isKeyWindow else { return }
            self.updateSidebarHover(at: window.mouseLocationOutsideOfEventStream, in: window)
        }
    }

    private func gitBadgeHit(at locationInWindow: CGPoint, in window: NSWindow) -> (entry: SmartEntry.ID, mode: FileViewMode)? {
        gitBadgeView(at: locationInWindow, in: window).map { ($0.entryID, $0.mode) }
    }

    /// SwiftUI's sidebar `List` cell host clips AppKit `hitTest(_:)` at the row content's
    /// leading and trailing insets (~6.5 pt short of the selection pill's edges). Route plain
    /// left-clicks inside those margins to the matching pin button or Git badge view.
    private func beginOverflowSidebarButtonPress(for event: NSEvent, in window: NSWindow) -> Bool {
        guard event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty,
              let content = window.contentView, let parent = content.superview,
              let hit = content.hitTest(parent.convert(event.locationInWindow, from: nil))
        else { return false }
        let target: (any SidebarOverflowPressView)? =
            pinButtonView(at: event.locationInWindow, in: window)
            ?? gitBadgeView(at: event.locationInWindow, in: window)
        guard let target else { return false }
        if hit === target || hit.isDescendant(of: target) { return false }
        guard !(hit is NSScroller), isSidebarResponder(hit) else { return false }

        endOverflowSidebarButtonPress(cancel: true)
        trackedOverflowView = target
        target.beginPress()
        overflowPressMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDragged, .leftMouseUp]
        ) { [weak self] next in
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, let view = self.trackedOverflowView else { return false }
                if next.type == .leftMouseDragged {
                    view.updatePress(at: next.locationInWindow)
                    return true
                }
                if next.type == .leftMouseUp {
                    let location = next.locationInWindow
                    self.endOverflowSidebarButtonPress(cancel: false)
                    view.endPress(at: location)
                    return true
                }
                return false
            }
            return consumed ? nil : next
        }
        return true
    }

    private func endOverflowSidebarButtonPress(cancel: Bool) {
        if let overflowPressMonitor {
            NSEvent.removeMonitor(overflowPressMonitor)
            self.overflowPressMonitor = nil
        }
        if cancel { trackedOverflowView?.resetInteraction(async: false) }
        trackedOverflowView = nil
    }

    private func clearGitBadgeHover(for entryID: SmartEntry.ID) {
        if hoveredBadgeView?.entryID == entryID { hoveredBadgeView = nil }
        for view in gitBadgeViews.allObjects where view.entryID == entryID {
            view.resetInteraction(async: false)
        }
    }

    private func rowID(at locationInWindow: CGPoint, in window: NSWindow) -> SmartEntry.ID? {
        guard let contentView = window.contentView else { return nil }
        let point = windowPoint(locationInWindow, in: window)
        if SwipeDebug.enabled {
            SwipeDebug.log("hit point=\(point) bounds=\(contentView.bounds) flipped=\(contentView.isFlipped) frames=\(rowFrames.values.sorted { $0.minY < $1.minY }.map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width))x\(Int($0.height))" }.joined(separator: " "))")
        }
        // Frames cover row content, not the whole row cell, so pick the nearest row center
        // within half a row instead of requiring the point to be inside the content.
        let candidates = rowFrames.filter { $0.value.minX - 12 <= point.x && point.x <= $0.value.maxX + 12 }
        guard let nearest = candidates.min(by: { abs($0.value.midY - point.y) < abs($1.value.midY - point.y) }),
              abs(nearest.value.midY - point.y) <= 16 else { return nil }
        return nearest.key
    }
}

/// Shared motion values. `-PreAnimationScale 8` slows animations down for inspection.
enum Motion {
    static var scale: Double {
        let value = UserDefaults.standard.double(forKey: "PreAnimationScale")
        return value > 0 ? value : 1
    }

    static var duration: Double { 0.42 * scale }
    /// No bounce anywhere: nothing overshoots its target.
    static var spring: Animation { .spring(duration: duration, bounce: 0) }
    /// Split layout changes: quicker and without bounce, so panes settle crisply.
    static var layout: Animation { .spring(duration: layoutDuration, bounce: 0) }
    static let paneInsertionScale: CGFloat = 0.94
    static var layoutDuration: Double { 0.2 * scale }
    static var paneOpenDuration: Double { 0.14 * scale }
    static var paneOpen: Animation { .spring(duration: paneOpenDuration, bounce: 0) }

    /// Settling after a swipe lets go: shorter, and starting at the fingers' speed so a quick
    /// swipe carries straight through instead of slowing down and restarting.
    static var releaseDuration: Double { 0.3 * scale }
    /// Critically damped (no bounce), so it never passes its target.
    static func release(rate: Double, from: Double, to: Double, duration: Double = releaseDuration) -> Animation {
        let distance = to - from
        // SwiftUI's initial velocity is in units of the remaining distance per second.
        // A critically damped spring still passes its target if it starts faster than its
        // natural frequency, 2π / duration, so cap the velocity there.
        let maxVelocity = 2 * .pi / (duration / scale)
        let velocity = abs(distance) > 0.01 ? min(max(rate / distance, 0), maxVelocity) : 0
        return .interpolatingSpring(duration: duration, bounce: 0, initialVelocity: velocity / scale)
    }

    /// Critically damped (`bounce = 0`) Core Animation spring matching SwiftUI's `Motion` curves.
    struct SpringParameters: Equatable {
        let duration: Double
        let mass: Double
        let stiffness: Double
        let damping: Double
        let initialVelocity: Double

        /// Closed-form progress in `[0, 1]` at elapsed time `t` for a critically damped spring.
        func progress(at time: Double) -> Double {
            guard time > 0, duration > 0 else { return 0 }
            let omega = 2 * .pi / duration
            let value = 1 - exp(-omega * time) * (1 + (omega - initialVelocity) * time)
            return min(max(value, 0), 1)
        }

        func makeAnimation(keyPath: String) -> CASpringAnimation {
            let animation = CASpringAnimation(keyPath: keyPath)
            animation.mass = mass
            animation.stiffness = stiffness
            animation.damping = damping
            animation.initialVelocity = initialVelocity
            animation.duration = animation.settlingDuration * 1.2
            return animation
        }
    }

    static func springParameters(
        for kind: SwipeController.Popup.MotionSpec.Kind,
        overrideFrom: Double? = nil
    ) -> SpringParameters? {
        switch kind {
        case .none:
            return nil
        case .spring, .paneOpen:
            let d = kind == .paneOpen ? paneOpenDuration : duration
            let omega = 2 * .pi / d
            return SpringParameters(duration: d, mass: 1, stiffness: omega * omega,
                                    damping: 2 * omega, initialVelocity: 0)
        case let .release(rate, from, to, d):
            let omega = 2 * .pi / d
            let distance = to - (overrideFrom ?? from)
            let maxVelocity = 2 * .pi / (d / scale)
            let velocity = abs(distance) > 0.01 ? min(max(rate / distance, 0), maxVelocity) : 0
            return SpringParameters(duration: d, mass: 1, stiffness: omega * omega,
                                    damping: 2 * omega, initialVelocity: velocity / scale)
        }
    }
}

/// Reports the hosting `NSWindow` so the swipe monitor can ignore other windows.
///
/// Only non-nil windows are reported. When SwiftUI rebuilds part of the tree (opening a folder
/// changes the window's title and proxy icon), the old reader view leaves the window after the
/// new one has joined it, and reporting that nil turned swipes off for good. The receiver
/// holds the window weakly, so it still clears when the window closes.
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        var onWindow: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}

/// `-PreSwipeDebug YES` appends swipe events to /tmp/pre-swipe.log.
enum SwipeDebug {
    static let enabled = UserDefaults.standard.bool(forKey: "PreSwipeDebug")
    static func log(_ line: String) {
        guard let data = (line + "\n").data(using: .utf8) else { return }
        let url = URL(fileURLWithPath: "/tmp/pre-swipe.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}
