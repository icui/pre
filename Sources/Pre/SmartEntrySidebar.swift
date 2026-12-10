import AppKit
import EditorCore
import SwiftUI
import UniformTypeIdentifiers

extension SmartEntry {
    static func isFileOrFolderID(_ id: ID) -> Bool {
        id.hasPrefix("file:") || id.hasPrefix("folder:")
    }
}

/// The sidebar holds only smart entries. The unified input box lives in the main area's
/// title bar.
struct SmartEntrySidebar: View {
    let list: SidebarList
    @Binding var selection: SmartEntry.ID?
    let swipe: SwipeController
    @EnvironmentObject private var window: WorkspaceWindowModel
    @AppStorage(SidebarSeparator.defaultsKey) private var separatorName = SidebarSeparator.gapLine.rawValue
    /// Not observed here: the line's position changes every frame while scrolling, and only
    /// the line overlay should redraw then, not the list.
    @StateObject private var lineGeometry = SeparatorLineGeometry()

    private var separator: SidebarSeparator { SidebarSeparator(rawValue: separatorName) ?? .gapLine }

    private func persistentRow(_ entry: SmartEntry, selectedID: SmartEntry.ID?) -> SidebarEntryRow {
        SidebarEntryRow(entry: entry, isSelected: selectedID == entry.id,
                               swipe: swipe, rowSwipe: swipe.rowState(for: entry.id))
    }

    var body: some View {
        let selectedID = window.area.popup?.entry ?? window.selection
        let visiblePersistent = list.visiblePersistent
        let visiblePersistentIDs = visiblePersistent.map(\.id)
        let allPersistentIDs = list.persistent.map(\.id)
        let lastPersistentID = visiblePersistentIDs.last
        let firstRecentID = list.recent.first?.id
        let _ = lineGeometry.line.syncEdges(upperID: lastPersistentID, lowerID: firstRecentID)
        List(selection: $selection) {
            switch separator {
            case .gap, .gapLine:
                // Two sections: the system's section spacing separates them. Rows keep one
                // height; `.gapLine` draws its line in the gap from an overlay, since the list
                // clips anything drawn inside its rows.
                if !visiblePersistent.isEmpty {
                    Section {
                        ForEach(visiblePersistent) { entry in
                            let isEdge = entry.id == lastPersistentID
                            persistentRow(entry, selectedID: selectedID)
                                .onGeometryChange(for: CGFloat?.self) {
                                    isEdge ? $0.frame(in: .global).maxY : nil
                                } action: { y in
                                    if let y { lineGeometry.line.reportUpper(y, for: entry.id) }
                                }
                                .onDisappear { lineGeometry.line.clearUpper(for: entry.id) }
                        }
                    }
                }
                if !list.recent.isEmpty {
                    Section {
                        ForEach(list.recent) { entry in
                            let isEdge = entry.id == firstRecentID
                            SidebarEntryRow(entry: entry, isSelected: selectedID == entry.id,
                                            swipe: swipe, rowSwipe: swipe.rowState(for: entry.id))
                                .onGeometryChange(for: CGFloat?.self) {
                                    isEdge ? $0.frame(in: .global).minY : nil
                                } action: { y in
                                    if let y { lineGeometry.line.reportLower(y, for: entry.id) }
                                }
                                .onDisappear { lineGeometry.line.clearLower(for: entry.id) }
                        }
                    }
                }
            case .line:
                // The native row separator: no extra space, so every row keeps one height.
                ForEach(visiblePersistent) { entry in
                    let isLast = entry.id == lastPersistentID && !list.recent.isEmpty
                    persistentRow(entry, selectedID: selectedID)
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                        .listRowSeparator(isLast ? .visible : .hidden, edges: .bottom)
                }
                ForEach(list.recent) { entry in
                    SidebarEntryRow(entry: entry, isSelected: selectedID == entry.id,
                                    swipe: swipe, rowSwipe: swipe.rowState(for: entry.id))
                        .listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaPadding(.top, 6)
        .onChange(of: lastPersistentID) { lineGeometry.line.dropStaleUpperIfUnreported() }
        .onChange(of: firstRecentID) { lineGeometry.line.dropStaleLowerIfUnreported() }
        .onKeyPress { press in
            // Just type: typed text goes to the input box instead of the list's type-to-select,
            // which would select (and open) a matching row.
            if NSApp.currentEvent?.forwardToUnifiedInput() == true { return .handled }
            // Prevent the outline view from moving selection while a popup is presented,
            // while still letting Escape and command shortcuts through.
            guard window.area.popup != nil,
                  press.key != .escape,
                  press.modifiers.intersection([.command, .control, .option]).isEmpty
            else { return .ignored }
            return .handled
        }
        // Escape closes a popup first; otherwise the sidebar lets go of the keys, as a pane does.
        .onExitCommand { window.escape() }
        .overlay {
            ZStack {
                SidebarBlankClick(action: window.escape)
                    .allowsHitTesting(false)
                SidebarHoverTracker(swipe: swipe)
                    .allowsHitTesting(false)
                SidebarReorderOverlay(
                    swipe: swipe,
                    reorderState: swipe.reorderState,
                    visiblePersistentIDs: visiblePersistentIDs,
                    firstDynamicID: firstRecentID
                ) { draggedID, beforeID, dynamic in
                    if SmartEntry.isFileOrFolderID(draggedID) {
                        window.dropFileOrFolderInSidebar(draggedID, before: beforeID, dynamic: dynamic)
                        return
                    }
                    window.reorderPersistent(draggedID, before: beforeID, in: allPersistentIDs)
                }
                if separator == .gapLine, !visiblePersistent.isEmpty, !list.recent.isEmpty {
                    SeparatorLineOverlay(line: lineGeometry.line)
                }
            }
        }
    }
}

/// Handle empty list clicks before the native list can take keyboard focus.
private struct SidebarBlankClick: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.action = action }

    final class MonitorView: NSView {
        var action: (() -> Void)?
        nonisolated(unsafe) private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                let consumed = MainActor.assumeIsolated {
                    guard let self, let window = self.window, event.window === window,
                          self.bounds.contains(self.convert(event.locationInWindow, from: nil)),
                          !event.modifierFlags.contains(.control),
                          let content = window.contentView, let parent = content.superview,
                          let hit = content.hitTest(parent.convert(event.locationInWindow, from: nil)),
                          !(hit is NSScroller),
                          let table = hit.enclosingScrollView?.documentView as? NSTableView,
                          table.row(at: table.convert(event.locationInWindow, from: nil)) == -1 else { return false }
                    self.action?()
                    return true
                }
                return consumed ? nil : event
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

/// Tracks pointer motion across the full sidebar width so leading pin/unpin button hover
/// and trailing Git badge hover span the full selection pill past SwiftUI's cell host clip.
private struct SidebarHoverTracker: NSViewRepresentable {
    let swipe: SwipeController

    func makeNSView(context: Context) -> TrackerView {
        let view = TrackerView()
        view.swipe = swipe
        return view
    }

    func updateNSView(_ view: TrackerView, context: Context) {
        view.swipe = swipe
    }

    final class TrackerView: NSView {
        weak var swipe: SwipeController?
        private var trackingArea: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            guard let window else { return }
            swipe?.updateSidebarHover(at: event.locationInWindow, in: window)
        }

        override func mouseMoved(with event: NSEvent) {
            guard let window else { return }
            swipe?.updateSidebarHover(at: event.locationInWindow, in: window)
        }

        override func mouseExited(with event: NSEvent) {
            swipe?.clearAllSidebarHover()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { swipe?.clearAllSidebarHover() }
        }
    }
}

/// Accepts drag-to-sort drops over the sidebar's persistent section and draws a native-style
/// accent insertion indicator. Inert (`hitTest` returns `nil`) unless a file, folder, or persistent sidebar row
/// is actively being dragged, so clicks, hovers, swipes, and main-area drops stay untouched.
private struct SidebarReorderOverlay: View {
    let swipe: SwipeController
    @ObservedObject var reorderState: SwipeController.ReorderState
    let visiblePersistentIDs: [SmartEntry.ID]
    let firstDynamicID: SmartEntry.ID?
    let onReorder: (SmartEntry.ID, SmartEntry.ID?, Bool) -> Void

    var body: some View {
        ZStack {
            DropRepresentable(
                swipe: swipe,
                visiblePersistentIDs: visiblePersistentIDs,
                firstDynamicID: firstDynamicID,
                onReorder: onReorder
            )
            GeometryReader { proxy in
                if let y = reorderState.indicatorLocalY, y >= 0, y <= proxy.size.height {
                    if reorderState.highlightsDynamic {
                        Rectangle().fill(Color.accentColor.opacity(0.12))
                            .frame(height: proxy.size.height - y)
                            .offset(y: y)
                    } else {
                        HStack(spacing: -1) {
                            Circle()
                                .strokeBorder(Color.accentColor, lineWidth: 1.5)
                                .frame(width: 6, height: 6)
                            Capsule()
                                .fill(Color.accentColor)
                                .frame(height: 2)
                        }
                        .padding(.horizontal, 10)
                        .position(x: proxy.size.width / 2, y: y)
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }

    private struct DropRepresentable: NSViewRepresentable {
        let swipe: SwipeController
        let visiblePersistentIDs: [SmartEntry.ID]
        let firstDynamicID: SmartEntry.ID?
        let onReorder: (SmartEntry.ID, SmartEntry.ID?, Bool) -> Void

        func makeNSView(context: Context) -> DropView {
            let view = DropView()
            view.swipe = swipe
            return view
        }

        func updateNSView(_ view: DropView, context: Context) {
            view.swipe = swipe
            view.visiblePersistentIDs = visiblePersistentIDs
            view.firstDynamicID = firstDynamicID
            view.onReorder = onReorder
        }
    }

    final class DropView: NSView {
        weak var swipe: SwipeController?
        var visiblePersistentIDs: [SmartEntry.ID] = []
        var firstDynamicID: SmartEntry.ID?
        var onReorder: ((SmartEntry.ID, SmartEntry.ID?, Bool) -> Void)?

        override var isFlipped: Bool { true }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            registerForDraggedTypes([.init(UTType.preSmartEntry.identifier)])
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard EntryDragPointer.PointerView.fileOrFolderDragWindow === window && window != nil || swipe?.reorderState.draggedID != nil else { return nil }
            return super.hitTest(point)
        }

        private func draggedID(from sender: any NSDraggingInfo) -> SmartEntry.ID? {
            guard let data = sender.draggingPasteboard.data(forType: .init(UTType.preSmartEntry.identifier)),
                  let id = String(data: data, encoding: .utf8) else { return nil }
            if SmartEntry.isFileOrFolderID(id), EntryDragPointer.PointerView.fileOrFolderDragWindow === window { return id }
            return swipe?.reorderState.draggedID == id ? id : nil
        }

        private func updateIndicator(for sender: any NSDraggingInfo) -> NSDragOperation {
            guard let swipe, let window, let draggedID = draggedID(from: sender),
                  let resolved = swipe.reorderTarget(
                      for: draggedID,
                      at: sender.draggingLocation,
                      in: window,
                      overlayView: self,
                      visiblePersistentIDs: visiblePersistentIDs,
                      firstDynamicID: firstDynamicID
                  )
            else {
                if swipe?.reorderState.indicatorLocalY != nil { swipe?.reorderState.indicatorLocalY = nil }
                return []
            }
            if swipe.reorderState.highlightsDynamic != resolved.dynamic {
                swipe.reorderState.highlightsDynamic = resolved.dynamic
            }
            if swipe.reorderState.indicatorLocalY != resolved.localY {
                swipe.reorderState.indicatorLocalY = resolved.localY
            }
            return SmartEntry.isFileOrFolderID(draggedID) ? .copy : .move
        }

        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            updateIndicator(for: sender)
        }

        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
            updateIndicator(for: sender)
        }

        override func draggingExited(_ sender: (any NSDraggingInfo)?) {
            if swipe?.reorderState.indicatorLocalY != nil { swipe?.reorderState.indicatorLocalY = nil }
        }

        override func draggingEnded(_ sender: any NSDraggingInfo) {
            if swipe?.reorderState.indicatorLocalY != nil { swipe?.reorderState.indicatorLocalY = nil }
        }

        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            guard let swipe, let window, let draggedID = draggedID(from: sender),
                  let resolved = swipe.reorderTarget(
                      for: draggedID,
                      at: sender.draggingLocation,
                      in: window,
                      overlayView: self,
                      visiblePersistentIDs: visiblePersistentIDs,
                      firstDynamicID: firstDynamicID
                  )
            else {
                swipe?.reorderState.indicatorLocalY = nil
                return false
            }
            swipe.reorderState.indicatorLocalY = nil
            swipe.reorderState.draggedID = nil
            if SwipeDebug.enabled {
                SwipeDebug.log("reorder \(draggedID) before \(resolved.slot.beforeID ?? "end")")
            }
            onReorder?(draggedID, resolved.slot.beforeID, resolved.dynamic)
            return true
        }
    }
}

/// A smart entry as it sits in the sidebar: reports its frame for swipe hit-testing, follows
/// the fingers during a left swipe (a right swipe turns it into the popup card), and offers the menu equivalent of the swipe.
struct SidebarEntryRow: View {
    let entry: SmartEntry
    let isSelected: Bool
    let swipe: SwipeController
    @ObservedObject var rowSwipe: SwipeController.RowState
    @StateObject private var badgeInteraction = BadgeInteractionState()
    @StateObject private var pinInteraction = PinInteractionState()
    @StateObject private var buildActionInteraction = PinInteractionState()

    private func openChanges() {
        guard let mode = window.gitBadgeShortcutMode(for: entry) else { return }
        badgeInteraction.isHovered = false
        badgeInteraction.isPressed = false
        window.fileModes[entry.id] = mode
        swipe.preparePaneOpening(entry, in: window)
        window.open(entry)
    }

    private func togglePin() {
        swipe.cancelRevealedClose()
        pinInteraction.isHovered = false
        pinInteraction.isPressed = false
        swipe.clearAllSidebarHover()
        window.togglePin(entry)
        swipe.refreshHoverAfterLayout()
    }

    private func toggleConfiguredBuild() {
        swipe.cancelRevealedClose()
        buildActionInteraction.isHovered = false
        buildActionInteraction.isPressed = false
        swipe.clearAllSidebarHover()
        window.stopOrRunConfiguredTask(id: entry.id)
        swipe.refreshHoverAfterLayout()
    }
    @EnvironmentObject private var window: WorkspaceWindowModel
    @Environment(\.controlActiveState) private var controlActiveState

    private var offset: Double { rowSwipe.offset }
    private var progress: Double { rowSwipe.progress }
    /// Trailing gutter between a sidebar pill's right edge and the sidebar divider.
    private static let trailingGutter = 10.0

    var body: some View {
        let popupSelected = window.area.popup?.entry == entry.id
        let isRevealed = rowSwipe.isRevealed
        let isClosing = rowSwipe.isClosing
        let isLeftSwiping = rowSwipe.isLeftSwiping
        let swipeActions = window.swipeActions(entry.id) ?? (isRevealed ? swipe.revealedActions : nil)
        let shownActions = isLeftSwiping && !isClosing ? swipeActions : nil
        let showDirtyActions = shownActions != nil
        let isMovingHighlight = isSelected && !popupSelected && isLeftSwiping
        let movingEmphasized = controlActiveState == .key && window.isSidebarFocused
        // Already showing in a pane: a right swipe won't open a popup, so the icon fills in.
        let isInPane = window.area.layout.pane(containing: entry.id) != nil
        let canTogglePin = window.canTogglePin(entry)
        let isPinInteractive = canTogglePin && !isClosing && !isRevealed && !isLeftSwiping && window.area.popup == nil
        let changesMode = window.gitBadgeShortcutMode(for: entry)
        let gitBadge: (code: String, mode: FileViewMode)? = {
            guard let mode = changesMode, case .git(let code) = entry.badge else { return nil }
            return (code, mode)
        }()
        let isConfiguredBuild = entry.kind == .build && SmartEntry.isConfiguredTaskID(entry.id)
        let isBuildRunning = isConfiguredBuild && window.taskRuns.run(entry.id)?.isRunning == true
        let isBuildActionInteractive = isConfiguredBuild && !isClosing && !isRevealed && !isLeftSwiping && window.area.popup == nil
        SmartEntryRow(entry: entry, isSelected: isSelected,
                      selectionIsEmphasized: popupSelected ? false : (isMovingHighlight ? movingEmphasized : nil),
                      isInPane: isInPane,
                      badgeInteraction: gitBadge != nil ? badgeInteraction : nil,
                      pinInteraction: canTogglePin ? pinInteraction : nil,
                      buildActionInteraction: isConfiguredBuild ? buildActionInteraction : nil,
                      isBuildRunning: isBuildRunning)
            .accessibilityValue(isInPane ? "open in a pane" : "")
            .background {
                // Selection pill that moves with the row during a left swipe (and while Save /
                // Discard buttons are revealed) so the highlight doesn't stay behind it.
                RoundedRectangle(cornerRadius: 8)
                    .fill(movingEmphasized
                          ? Color.accentColor
                          : Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
                    .frame(minHeight: 32)
                    .padding(.horizontal, -6.5)
                    .padding(.vertical, -6)
                    .opacity(isMovingHighlight ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .offset(x: offset)
            .opacity(isClosing ? 0 : 1)
            .background(alignment: .trailing) {
                Image(systemName: "xmark")
                    .foregroundStyle(.secondary)
                    .opacity(offset < 0 && !isClosing && !showDirtyActions ? progress : 0)
            }
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
                    // Short labels still occupy a full native sidebar selection pill.
                    .frame(minHeight: 32)
                    .padding(.horizontal, -6.5)
                    .padding(.vertical, -6)
                    .opacity(popupSelected ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .animation(.easeInOut(duration: 0.14), value: popupSelected)
            .contentShape(Rectangle())
            .overlay {
                EntryDragPointer(entry: entry, isInteractionDisabled: isRevealed || isClosing,
                                 open: { window.openSidebarCommand(entry, nil) },
                                 beginDrag: { swipe.beginRowDrag(entry: entry) },
                                 endDrag: { swipe.endRowDrag() },
                                 sidebar: swipe)
                    .allowsHitTesting(!isClosing && !isRevealed)
            }
            .overlay(alignment: .leading) {
                if canTogglePin {
                    // Full-height leading hit target covering the selection pill's leading margin
                    // and the 24 pt icon slot, stopping cleanly before the title text.
                    Color.clear
                        .frame(width: 33, height: 32)
                        .overlay {
                            PinButtonHitRepresentable(
                                entryID: entry.id,
                                title: entry.isPersistent ? "Unpin \(entry.title)" : "Pin \(entry.title)",
                                tooltip: entry.isPersistent ? "Unpin" : "Pin",
                                isInteractive: isPinInteractive,
                                swipe: swipe,
                                interaction: pinInteraction,
                                action: { togglePin() }
                            )
                        }
                        .padding(.leading, -6.5)
                        .padding(.vertical, -6)
                        .allowsHitTesting(isPinInteractive)
                }
            }
            .overlay(alignment: .trailing) {
                if let gitBadge {
                    let isBadgeInteractive = !isClosing && !isRevealed && !isLeftSwiping
                    // Generous symmetric full-height (`32 pt`) hit/hover target (±12 pt horizontally,
                    // ~35×32 pt for single-letter `M`) reaching close to the sidebar divider while
                    // keeping `InteractiveGitBadge`'s visual hover pill compact (±4 pt).
                    GitStatusLabel(code: gitBadge.code)
                        .hidden()
                        .padding(.horizontal, 12)
                        .frame(minHeight: 32)
                        .overlay {
                            GitBadgeHitRepresentable(
                                entryID: entry.id,
                                mode: gitBadge.mode,
                                title: "\(gitBadge.mode.showChangesTitle) for \(entry.title)",
                                tooltip: gitBadge.mode.showChangesTitle,
                                isInteractive: isBadgeInteractive,
                                swipe: swipe,
                                interaction: badgeInteraction,
                                action: { openChanges() }
                            )
                        }
                        .padding(.trailing, -12)
                        .padding(.vertical, -6)
                        .allowsHitTesting(isBadgeInteractive)
                } else if isConfiguredBuild {
                    Color.clear
                        .frame(width: 28, height: 32)
                        .overlay {
                            PinButtonHitRepresentable(
                                entryID: entry.id,
                                title: isBuildRunning ? "Stop \(entry.title)" : "Run \(entry.title)",
                                tooltip: isBuildRunning ? "Stop \(entry.title)" : "Run \(entry.title)",
                                isInteractive: isBuildActionInteractive,
                                swipe: swipe,
                                interaction: buildActionInteraction,
                                action: { toggleConfiguredBuild() }
                            )
                        }
                        .padding(.trailing, -6.5)
                        .padding(.vertical, -6)
                        .allowsHitTesting(isBuildActionInteractive)
                }
            }
            .overlay(alignment: .trailing) {
                if let shownActions {
                    // Slide the buttons in alongside the row from just past the sidebar divider
                    // so none is clipped on the left or overlaps the entry pill.
                    let revealWidth = SwipeActionMetrics.revealWidth(shownActions)
                    let revealProgress = min(1, max(0, -offset / revealWidth))
                    let offscreenPad = max(0, Self.trailingGutter - SwipeActionMetrics.leadingGap) * (1 - revealProgress)
                    let buttonOffset = revealWidth + offset + offscreenPad
                    Group {
                        HStack(spacing: SwipeActionMetrics.buttonGap) {
                            switch shownActions {
                            case .saveOrDiscard:
                                SwipeActionButton(entryID: entry.id, title: "Save",
                                                  width: SwipeActionMetrics.saveWidth,
                                                  isInteractive: isRevealed, swipe: swipe) {
                                    swipe.performSaveRevealedClose(entry)
                                }
                                SwipeActionButton(entryID: entry.id, title: "Discard",
                                                  width: SwipeActionMetrics.discardWidth,
                                                  isInteractive: isRevealed, swipe: swipe) {
                                    swipe.performDiscardRevealedClose(entry)
                                }
                            case let .confirm(title):
                                SwipeActionButton(entryID: entry.id, title: title,
                                                  width: SwipeActionMetrics.buttonsWidth(shownActions),
                                                  isInteractive: isRevealed, swipe: swipe) {
                                    swipe.performConfirmRevealedClose(entry)
                                }
                            }
                        }
                    }
                    .frame(width: SwipeActionMetrics.buttonsWidth(shownActions), height: 32, alignment: .trailing)
                    .padding(.trailing, -6.5)
                    .padding(.vertical, -6)
                    .offset(x: buttonOffset)
                    .allowsHitTesting(isRevealed)
                }
            }
            // Only actions without a quicker gesture: click opens, the badge shows changes,
            // drags split and reorder, and the pin button pins.
            .contextMenu {
                Button(EditorCommand.peekEntry.descriptor.title) { window.runContextCommand(.peekEntry, entry: entry) }
                if let changesMode {
                    Button(changesMode.peekChangesTitle) { swipe.presentPopup(entry, peekMode: changesMode) }
                }
                if let segment = window.historySegment(for: entry) {
                    Button("Show All in History") { window.showHistory(segment) }
                } else if entry.kind == .commit {
                    Button("Show Commit History in Changes") { window.showCommitHistory() }
                }
                if entry.kind == .terminal, let session = window.terminals.session(entry.id),
                   session.command != nil, !session.isRunning {
                    Divider()
                    Button("Rerun") { window.rerunTerminal(entry.id) }
                }
                if entry.kind == .build {
                    let run = window.taskRuns.run(entry.id)
                    let configuredTask = window.configuredTask(for: entry.id)
                    if run != nil || configuredTask != nil {
                        Divider()
                        if let run {
                            if run.isRunning {
                                Button("Stop") { window.stopTaskRun(entry.id) }
                            } else {
                                Button("Rerun") { window.rerunTaskRun(entry.id) }
                            }
                            if run.problemCount > 0 {
                                Button("Show Problems") { window.showProblems() }
                            }
                        } else if let task = configuredTask {
                            Button("Run") { window.runTask(task) }
                        }
                        if let task = configuredTask {
                            Button("Edit Task…") {
                                window.showTasksEditor(scope: task.source, selectingLabel: task.label)
                            }
                        }
                    }
                }
                if entry.kind == .tasksEditor {
                    Divider()
                    if window.mainFolder != nil {
                        Button("Edit Workspace tasks.json Directly") { window.editWorkspaceTasks() }
                    }
                    Button("Edit Global tasks.json Directly") { window.editGlobalTasks() }
                }
                if entry.kind == .chat, let chat = window.chats.session(entry.id) {
                    Divider()
                    if chat.isRunning { Button("Stop") { window.stopChat(entry.id) } }
                    if chat.isFinished {
                        Button("Remove Chat") { window.removeChat(entry.id) }
                    } else {
                        Button("Finish Chat") { window.confirmStopChat(entry.id) { window.finishChat(entry.id) } }
                    }
                }
                if entry.id != SmartEntry.chatLauncherID, entry.id != SmartEntry.terminalLauncherID {
                    Divider()
                    AddToChatAction(window: window, title: "Add to Context") { await window.sidebarChatContext(entry) }
                }
                if entry.kind == .file, let url = entry.url {
                    Divider()
                    Button("New Chat with File") { window.newChat(with: url) }
                    if window.canMutateFileItem(url) {
                        Button(EditorCommand.renameFile.descriptor.title) { window.promptRename(url) }
                        Button(EditorCommand.duplicateFile.descriptor.title) { _ = window.duplicateItem(url) }
                        Button(EditorCommand.moveToTrash.descriptor.title, role: .destructive) { window.requestMoveToTrash(url) }
                    }
                    Button(EditorCommand.openContainingFolder.descriptor.title) { window.openContainingFolder(url) }
                        .disabled(!window.canOpenContainingFolder(url))
                    Button(EditorCommand.revealInFinder.descriptor.title) { window.revealInFinder(url) }
                        .disabled(!window.canRevealInFinder(url))
                    if let gitHubURL = window.gitHubFileURL(url) {
                        Button("Open on GitHub") { window.openOnGitHub(gitHubURL) }
                    }
                } else if entry.kind.showsExplorer, let url = entry.url {
                    Divider()
                    if window.canPinFolderToEmptyPane(url) {
                        Button(window.isFolderPinnedToEmptyPane(url) ? "Unpin from Empty Pane" : "Pin to Empty Pane") {
                            window.toggleEmptyPanePinnedFolder(url)
                        }
                    }
                    Button("New File…") { window.promptNewFile(in: url) }
                    Button(EditorCommand.newFolder.descriptor.title) { window.promptNewFolder(in: url) }
                    Button("Open Enclosing Folder") { window.openEnclosingFolder(url) }
                        .disabled(!window.canOpenEnclosingFolder(url))
                    Button(EditorCommand.revealInFinder.descriptor.title) { window.revealInFinder(url) }
                        .disabled(!window.canRevealInFinder(url))
                    if entry.kind == .mainFolder {
                        let pre = PreFolder.url(main: url)
                        // `.pre/` is hidden in the explorer; these are the ways to it.
                        Button("Open .pre Folder") { window.openFolder(pre) }
                            .disabled(!FileManager.default.fileExists(atPath: pre.path))
                        Button("Reveal .pre in Finder") { NSWorkspace.shared.activateFileViewerSelecting([pre]) }
                            .disabled(!FileManager.default.fileExists(atPath: pre.path))
                    }
                }
                Divider()
                // The left swipe's equivalent: a reference leaves the window, any other
                // persistent entry is hidden, and the rest are closed. ⌘Z undoes it.
                Button(entry.kind == .referenceFolder ? "Remove Reference"
                       : entry.kind == .terminal ? "Close Terminal"
                       : entry.kind == .chat && entry.id != SmartEntry.chatLauncherID ? "Close Chat"
                       : (entry.kind == .build && !SmartEntry.isConfiguredTaskID(entry.id)) ? "Close Build"
                       : entry.isPersistent ? "Hide" : "Close") {
                    window.closeFromSidebar(entry, bySwipe: false)
                }
            }
    }
}

/// A trailing button (Save, Discard, Hide or Remove) revealed by a left swipe on a sidebar row.
/// Uses an AppKit hit view so clicks don't let the sidebar `List` flash a selection highlight
/// on an unselected row, while reporting exact hit bounds for outside-click dismissal.
struct SwipeActionButton: View {
    let entryID: SmartEntry.ID
    let title: String
    let width: Double
    let isInteractive: Bool
    let swipe: SwipeController
    let action: () -> Void
    @StateObject private var press = PressState()

    final class PressState: ObservableObject {
        @Published var isPressed = false
    }

    var body: some View {
        Text(title)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.primary)
            .frame(width: width, height: SwipeActionMetrics.buttonHeight)
            // Neutral push buttons like Calendar's Decline / Maybe / Accept.
            .background(Color.primary.opacity(press.isPressed ? 0.2 : 0.12),
                        in: RoundedRectangle(cornerRadius: SwipeActionMetrics.cornerRadius))
            .contentShape(RoundedRectangle(cornerRadius: SwipeActionMetrics.cornerRadius))
            .overlay {
                HitRepresentable(entryID: entryID, title: title, isInteractive: isInteractive,
                                 swipe: swipe, press: press, action: action)
                    .allowsHitTesting(isInteractive)
            }
    }

    private struct HitRepresentable: NSViewRepresentable {
        let entryID: SmartEntry.ID
        let title: String
        let isInteractive: Bool
        let swipe: SwipeController
        let press: PressState
        let action: () -> Void

        func makeNSView(context: Context) -> HitView {
            let view = HitView()
            swipe.revealedActionViews.add(view)
            return view
        }

        func updateNSView(_ view: HitView, context: Context) {
            swipe.revealedActionViews.add(view)
            view.entryID = entryID
            view.isInteractive = isInteractive
            view.press = press
            view.action = action
            view.setAccessibilityLabel(title)
            view.setAccessibilityTitle(title)
        }
    }

    final class HitView: NSView {
        var entryID: SmartEntry.ID = ""
        var isInteractive = false
        weak var press: PressState?
        var action: (() -> Void)?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard isInteractive else { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard isInteractive else { return }
            press?.isPressed = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard isInteractive else { return }
            let inside = bounds.contains(convert(event.locationInWindow, from: nil))
            if press?.isPressed != inside { press?.isPressed = inside }
        }

        override func mouseUp(with event: NSEvent) {
            let wasPressed = press?.isPressed ?? false
            press?.isPressed = false
            guard isInteractive, wasPressed,
                  bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            action?()
        }

        override func accessibilityPerformPress() -> Bool {
            guard isInteractive else { return false }
            action?()
            return true
        }
    }
}

/// Shared press-tracking interface for sidebar row hit views whose bounds extend into
/// the selection pill's leading or trailing margin past SwiftUI's cell host `hitTest` clip.
@MainActor
protocol SidebarOverflowPressView: NSView {
    func beginPress()
    func updatePress(at locationInWindow: CGPoint)
    func endPress(at locationInWindow: CGPoint)
    func resetInteraction(async: Bool)
}

/// Hover and press state for a sidebar row's leading hover pin/unpin button.
@MainActor
final class PinInteractionState: ObservableObject {
    @Published var isHovered = false
    @Published var isPressed = false
}

/// Leading hit view over a sidebar row's icon: swaps the icon to pin/unpin with a subtle pill
/// when hovering the button directly, provides a tooltip and AXButton, and toggles persistence
/// without flashing `NSTableView` selection or stealing editor focus.
struct PinButtonHitRepresentable: NSViewRepresentable {
    let entryID: SmartEntry.ID
    let title: String
    let tooltip: String
    let isInteractive: Bool
    let swipe: SwipeController
    let interaction: PinInteractionState
    let action: () -> Void

    func makeNSView(context: Context) -> HitView {
        let view = HitView()
        view.swipe = swipe
        swipe.pinButtonViews.add(view)
        return view
    }

    func updateNSView(_ view: HitView, context: Context) {
        view.swipe = swipe
        swipe.pinButtonViews.add(view)
        view.entryID = entryID
        view.isInteractive = isInteractive
        view.interaction = interaction
        view.action = action
        view.toolTip = isInteractive ? tooltip : nil
        view.setAccessibilityLabel(title)
        view.setAccessibilityTitle(title)
        if !isInteractive { view.resetInteraction(async: true) }
    }

    static func dismantleNSView(_ view: HitView, coordinator: ()) {
        view.isInteractive = false
        view.resetInteraction(async: true)
    }

    final class HitView: NSView, SidebarOverflowPressView {
        var entryID: SmartEntry.ID = ""
        var isInteractive = false
        weak var swipe: SwipeController?
        weak var interaction: PinInteractionState?
        var action: (() -> Void)?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { resetInteraction(async: true) }
        }

        func setHovered(_ hovered: Bool) {
            guard let interaction else { return }
            let target = hovered && isInteractive
            if interaction.isHovered != target { interaction.isHovered = target }
        }

        func resetInteraction(async: Bool) {
            guard let interaction, interaction.isHovered || interaction.isPressed else { return }
            if async {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if interaction.isHovered { interaction.isHovered = false }
                        if interaction.isPressed { interaction.isPressed = false }
                    }
                }
            } else {
                if interaction.isHovered { interaction.isHovered = false }
                if interaction.isPressed { interaction.isPressed = false }
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard isInteractive else { return nil }
            if let event = NSApp.currentEvent {
                switch event.type {
                case .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .scrollWheel:
                    return nil
                case .leftMouseDown, .leftMouseUp, .leftMouseDragged:
                    if !event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty {
                        return nil
                    }
                default:
                    break
                }
            }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            beginPress()
        }

        override func mouseDragged(with event: NSEvent) {
            updatePress(at: event.locationInWindow)
        }

        override func mouseUp(with event: NSEvent) {
            endPress(at: event.locationInWindow)
        }

        func beginPress() {
            guard isInteractive, let interaction else { return }
            if !interaction.isPressed { interaction.isPressed = true }
        }

        func updatePress(at locationInWindow: CGPoint) {
            guard isInteractive, let interaction else { return }
            let inside = bounds.contains(convert(locationInWindow, from: nil))
            if interaction.isPressed != inside { interaction.isPressed = inside }
        }

        func endPress(at locationInWindow: CGPoint) {
            let wasPressed = interaction?.isPressed ?? false
            if interaction?.isPressed == true { interaction?.isPressed = false }
            guard isInteractive, wasPressed,
                  bounds.contains(convert(locationInWindow, from: nil)) else {
                if let window { swipe?.updateSidebarHover(at: locationInWindow, in: window) }
                return
            }
            action?()
        }

        override func accessibilityPerformPress() -> Bool {
            guard isInteractive else { return false }
            action?()
            return true
        }
    }
}

/// Hover and press state for an interactive trailing badge on a sidebar row.
@MainActor
final class BadgeInteractionState: ObservableObject {
    @Published var isHovered = false
    @Published var isPressed = false
}

/// Trailing hit view over a file row's Git status badge: tracks hover/press for the pill
/// background, provides a tooltip and AXButton, and opens the file's changes without flashing
/// `NSTableView` selection or blocking right-clicks, modifier clicks, or swipes.
struct GitBadgeHitRepresentable: NSViewRepresentable {
    let entryID: SmartEntry.ID
    let mode: FileViewMode
    let title: String
    let tooltip: String
    let isInteractive: Bool
    let swipe: SwipeController
    let interaction: BadgeInteractionState
    let action: () -> Void

    func makeNSView(context: Context) -> HitView {
        let view = HitView()
        swipe.gitBadgeViews.add(view)
        return view
    }

    func updateNSView(_ view: HitView, context: Context) {
        swipe.gitBadgeViews.add(view)
        view.entryID = entryID
        view.mode = mode
        view.isInteractive = isInteractive
        view.interaction = interaction
        view.action = action
        view.toolTip = isInteractive ? tooltip : nil
        view.setAccessibilityLabel(title)
        view.setAccessibilityTitle(title)
        if !isInteractive { view.resetInteraction(async: true) }
    }

    static func dismantleNSView(_ view: HitView, coordinator: ()) {
        view.isInteractive = false
        view.resetInteraction(async: true)
    }

    final class HitView: NSView, SidebarOverflowPressView {
        var entryID: SmartEntry.ID = ""
        var mode: FileViewMode = .unstaged
        var isInteractive = false
        weak var interaction: BadgeInteractionState?
        var action: (() -> Void)?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { resetInteraction(async: true) }
        }

        func setHovered(_ hovered: Bool) {
            guard let interaction else { return }
            let target = hovered && isInteractive
            if interaction.isHovered != target { interaction.isHovered = target }
        }

        func resetInteraction(async: Bool) {
            guard let interaction, interaction.isHovered || interaction.isPressed else { return }
            if async {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if interaction.isHovered { interaction.isHovered = false }
                        if interaction.isPressed { interaction.isPressed = false }
                    }
                }
            } else {
                if interaction.isHovered { interaction.isHovered = false }
                if interaction.isPressed { interaction.isPressed = false }
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard isInteractive else { return nil }
            if let event = NSApp.currentEvent {
                switch event.type {
                case .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .scrollWheel:
                    return nil
                case .leftMouseDown, .leftMouseUp, .leftMouseDragged:
                    if !event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty {
                        return nil
                    }
                default:
                    break
                }
            }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            beginPress()
        }

        override func mouseDragged(with event: NSEvent) {
            updatePress(at: event.locationInWindow)
        }

        override func mouseUp(with event: NSEvent) {
            endPress(at: event.locationInWindow)
        }

        /// Press tracking used when a click lands in the trailing margin past SwiftUI's row
        /// hosting view `hitTest` bounds (still inside the sidebar selection pill).
        func beginPress() {
            guard isInteractive, let interaction else { return }
            if !interaction.isPressed { interaction.isPressed = true }
        }

        func updatePress(at locationInWindow: CGPoint) {
            guard isInteractive, let interaction else { return }
            let inside = bounds.contains(convert(locationInWindow, from: nil))
            if interaction.isPressed != inside { interaction.isPressed = inside }
        }

        func endPress(at locationInWindow: CGPoint) {
            let wasPressed = interaction?.isPressed ?? false
            if interaction?.isPressed == true { interaction?.isPressed = false }
            guard isInteractive, wasPressed,
                  bounds.contains(convert(locationInWindow, from: nil)) else { return }
            if let list = enclosingScrollView?.documentView { window?.makeFirstResponder(list) }
            action?()
        }

        override func accessibilityPerformPress() -> Bool {
            guard isInteractive else { return false }
            action?()
            return true
        }
    }
}

/// Keep a press pending until AppKit distinguishes a click from a drag. The list
/// otherwise starts tracking selection and can sweep through rows on the way out.
struct EntryDragPointer: NSViewRepresentable {
    let entry: SmartEntry
    var isInteractionDisabled = false
    /// Leading width in points left transparent to mouse-down (e.g. an outline disclosure chevron).
    var leadingExclusion: CGFloat = 0
    /// When true, `⌘`/`⇧`/`⌥`-clicks are handled via `pressWithEvent` instead of passing through to a `List`.
    var handlesModifiers = false
    var open: () -> Void = {}
    var doubleClick: (() -> Void)? = nil
    /// Runs on the press itself, as a list selects on mouse-down (the explorer's rows).
    var press: () -> Void = {}
    var pressWithEvent: ((NSEvent) -> Void)? = nil
    var beginDrag: () -> Void = {}
    var endDrag: () -> Void = {}
    /// The files and folders a drag carries when it starts (an explorer multi-selection); the
    /// first is dropped like `entry`, the rest open in the background. Nil drags `entry` alone.
    var draggedURLs: (() -> [URL])? = nil

    var sidebar: SwipeController?
    /// Set inside a floating popup's content: dragging a row out hides the popup.
    @Environment(\.popupContentDrag) private var popupContentDrag

    func makeNSView(context: Context) -> PointerView {
        let view = PointerView()
        view.row = self
        sidebar?.registerSidebarRow(view)
        return view
    }

    func updateNSView(_ view: PointerView, context: Context) {
        view.row = self
        sidebar?.registerSidebarRow(view)
    }

    final class PointerView: NSView, NSDraggingSource {
        static weak var fileOrFolderDragWindow: NSWindow?
        /// The rest of a multi-item file drag, opened in the background where the first is dropped.
        private static var backgroundURLs: [URL] = []

        /// Takes the rest of the current multi-item drag, so a drop handles it once.
        static func takeBackgroundURLs() -> [URL] {
            defer { backgroundURLs = [] }
            return backgroundURLs
        }
        var row: EntryDragPointer?
        private var pressedAt: CGPoint?
        private var pressedClickCount = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                row?.sidebar?.registerSidebarRow(self)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard row?.isInteractionDisabled != true else { return nil }
            let local = convert(point, from: superview)
            if let exclusion = row?.leadingExclusion, exclusion > 0, local.x < exclusion {
                return nil
            }
            guard let event = NSApp.currentEvent, event.type == .leftMouseDown else { return nil }
            let modifiers = event.modifierFlags.intersection([.control, .shift, .command, .option])
            if modifiers.contains(.control) { return nil }
            if row?.handlesModifiers != true, !modifiers.isEmpty { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            pressedAt = event.locationInWindow
            pressedClickCount = event.clickCount
            if let list = enclosingScrollView?.documentView { window?.makeFirstResponder(list) }
            if let pressWithEvent = row?.pressWithEvent {
                pressWithEvent(event)
            } else {
                row?.press()
            }
        }

        override func mouseUp(with event: NSEvent) {
            defer {
                pressedAt = nil
                pressedClickCount = 0
            }
            guard pressedAt != nil, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            if pressedClickCount >= 2, let doubleClick = row?.doubleClick {
                doubleClick()
            } else {
                row?.open()
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let pressedAt, let row,
                  hypot(event.locationInWindow.x - pressedAt.x, event.locationInWindow.y - pressedAt.y) >= 4
            else { return }
            self.pressedAt = nil
            Self.fileOrFolderDragWindow = SmartEntry.isFileOrFolderID(row.entry.id) ? window : nil
            row.beginDrag()
            row.popupContentDrag?.begin()
            var dragged = row.entry
            var title = row.entry.title
            Self.backgroundURLs = []
            if let urls = row.draggedURLs?(), urls.count > 1, let first = urls.first {
                let isFolder = (try? first.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                dragged = isFolder ? .folder(first, relativeTo: nil) : .file(first, relativeTo: nil)
                title = "\(first.lastPathComponent) and \(urls.count - 1) more"
                Self.backgroundURLs = Array(urls.dropFirst())
            }
            let payload = NSPasteboardItem()
            payload.setData(Data(dragged.id.utf8), forType: .init(UTType.preSmartEntry.identifier))
            let item = NSDraggingItem(pasteboardWriter: payload)
            let label = NSTextField(labelWithString: title)
            label.sizeToFit()
            let image = label.bitmapImageRepForCachingDisplay(in: label.bounds)
            if let image { label.cacheDisplay(in: label.bounds, to: image) }
            let preview = NSImage(size: label.bounds.size)
            if let image { preview.addRepresentation(image) }
            item.setDraggingFrame(CGRect(origin: convert(pressedAt, from: nil), size: preview.size), contents: preview)
            let session = beginDraggingSession(with: [item], event: event, source: self)
            // AppKit reports a cancelled drag only after the image slides home; skip the slide
            // so a hidden popup comes back as soon as Esc is pressed.
            if row.popupContentDrag != nil { session.animatesToStartingPositionsOnCancelOrFail = false }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            guard context == .withinApplication else { return [] }
            return row?.entry.isPersistent == true ? [.move, .copy] : .copy
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            Self.fileOrFolderDragWindow = nil
            Self.backgroundURLs = []
            row?.endDrag()
            row?.popupContentDrag?.end()
        }
    }
}

struct SmartEntryRow: View {
    @EnvironmentObject private var window: WorkspaceWindowModel
    let entry: SmartEntry
    @Environment(\.backgroundProminence) private var prominence
    /// Explicit selection state when driven by `SmartEntrySidebar` so unfocused `List` cells
    /// still update font weight on selection changes.
    var isSelected: Bool?
    /// Floating popup labels use the same neutral selection colors as their sidebar row.
    var selectionIsEmphasized: Bool?
    /// Shown in a pane: the icon uses its filled variant.
    var isInPane = false
    /// Hover/press state when the trailing Git status badge is clickable.
    var badgeInteraction: BadgeInteractionState? = nil
    /// Hover/press state when the leading icon swaps to pin/unpin on button hover.
    var pinInteraction: PinInteractionState? = nil
    /// Hover/press state when a configured build row shows a trailing quick Run/Stop action.
    var buildActionInteraction: PinInteractionState? = nil
    var isBuildRunning = false

    var body: some View {
        let selected = isSelected ?? ((window.area.popup?.entry ?? window.selection) == entry.id)
        let emphasized = selected && (selectionIsEmphasized ?? (prominence == .increased))
        HStack(spacing: 5) {
            if let pinInteraction {
                LeadingEntryIcon(entry: entry, isInPane: isInPane,
                                 emphasized: emphasized,
                                 interaction: pinInteraction)
            } else {
                EntryIconView(entry: entry, isInPane: isInPane, size: 17)
                    .frame(width: 24)
                    .foregroundStyle(emphasized ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
            }
            HStack(spacing: 5) {
                Text(entry.title)
                    .font(.body.weight(selected ? .bold : .regular))
                    .foregroundStyle(emphasized ? Color.white : Color(nsColor: .labelColor))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(nonDefaultFileMode == nil ? 1 : 0)
                if entry.isUnread {
                    Circle()
                        .fill(emphasized ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.accentColor))
                        .frame(width: 7, height: 7)
                        .fixedSize()
                }
                if let mode = nonDefaultFileMode {
                    Image(systemName: mode.symbol)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(emphasized ? AnyShapeStyle(Color.white.opacity(0.75)) : AnyShapeStyle(.secondary))
                        .fixedSize()
                }
                if let inlineDetail {
                    Text(inlineDetail)
                        .font(.body)
                        .foregroundStyle(emphasized ? AnyShapeStyle(Color.white.opacity(0.75)) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .truncationMode(.head)
                        // Keep the nearest folder of an outside entry visible beside a long name.
                        .frame(minWidth: outsideLocation != nil ? 64 : nil, alignment: .leading)
                }
            }
            Spacer(minLength: 4)
            if let buildActionInteraction {
                TrailingBuildAction(badge: entry.badge, isRunning: isBuildRunning,
                                    emphasized: emphasized, interaction: buildActionInteraction)
            } else if let badge = entry.badge {
                SmartEntryBadge(badge: badge, emphasized: emphasized, interaction: badgeInteraction)
            }
        }
        .help(helpText)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }

    private var nonDefaultFileMode: FileViewMode? {
        guard entry.kind == .file, let mode = window.fileModes[entry.id], mode != .file else { return nil }
        return mode
    }

    /// Only kinds whose title is ambiguous without it show detail inline; the rest show it on hover.
    private var inlineDetail: String? {
        switch entry.kind {
        case .terminal: entry.detail.map { "· \($0)" }
        case .file, .referenceFolder, .folder: outsideLocation.map { "· \($0)" }
        default: nil
        }
    }

    /// Where a file or reference folder outside the main folder lives.
    private var outsideLocation: String? {
        guard entry.kind == .file || entry.kind == .referenceFolder || entry.kind == .folder,
              let url = entry.url else { return nil }
        return SmartEntry.outsideLocation(of: url, folders: [window.folders.main].compactMap { $0 })
    }

    private var rankingReason: String? {
        guard !entry.isPersistent else { return nil }
        guard let reason = window.sidebarRankingReason(for: entry.id), !reason.isEmpty else { return nil }
        if let detail = entry.detail, detail.caseInsensitiveCompare(reason) == .orderedSame { return nil }
        return reason
    }

    private var helpText: String {
        var base = (entry.detail ?? outsideLocation).map { "\(entry.title) — \($0)" } ?? entry.title
        if let modeLabel = nonDefaultFileMode?.sidebarLabel {
            base += " (\(modeLabel))"
        }
        if entry.isUnread { base += entry.kind == .chat ? " · Unread reply" : " · Not opened yet" }
        if let reason = rankingReason {
            base += " · \(reason)"
        }
        return base
    }

    private var accessibilityLabel: String {
        var parts = [entry.title]
        if let mode = nonDefaultFileMode?.sidebarLabel { parts.append(mode) }
        if let detail = entry.detail { parts.append(detail) }
        if let location = outsideLocation { parts.append(location) }
        if entry.isUnread { parts.append("Unread") }
        if let badge = entry.badge { parts.append(badge.accessibilityText(for: entry.kind)) }
        if let reason = rankingReason { parts.append(reason) }
        return parts.joined(separator: ", ")
    }
}

/// Leading sidebar icon that keeps the row's exact intrinsic metrics while swapping to
/// `pin` / `pin.slash` inside a subtle pill when hovering or pressing the button itself.
private struct LeadingEntryIcon: View {
    let entry: SmartEntry
    let isInPane: Bool
    let emphasized: Bool
    @ObservedObject var interaction: PinInteractionState

    private var showsPin: Bool {
        interaction.isHovered || interaction.isPressed
    }

    var body: some View {
        // Keep the entry's 17 pt kind icon as the layout anchor so swapping to the 14 pt pin
        // glyph never shifts row height or text baseline.
        EntryIconView(entry: entry, isInPane: isInPane, size: 17)
            .frame(width: 24)
            .foregroundStyle(emphasized ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
            .opacity(showsPin ? 0 : 1)
            .overlay {
                if showsPin {
                    Image(systemName: entry.isPersistent ? "pin.slash" : "pin")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(emphasized ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
                }
            }
            .background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(pillFill)
                    .frame(width: 24, height: 24)
            }
    }

    private var pillFill: Color {
        if emphasized {
            if interaction.isPressed { return .white.opacity(0.32) }
            if interaction.isHovered { return .white.opacity(0.20) }
            return .clear
        }
        if interaction.isPressed { return .primary.opacity(0.16) }
        if interaction.isHovered { return .primary.opacity(0.08) }
        return .clear
    }
}

/// Trailing quick Run/Stop button on configured workspace build rows: shows the run status badge
/// when active, and swaps to `play.fill` / `stop.fill` inside a subtle pill on hover or press
/// (or shows a quiet `play.fill` when idle).
private struct TrailingBuildAction: View {
    let badge: SmartEntry.Badge?
    let isRunning: Bool
    let emphasized: Bool
    @ObservedObject var interaction: PinInteractionState

    private var showsActionIcon: Bool {
        badge == nil || interaction.isHovered || interaction.isPressed
    }

    var body: some View {
        ZStack {
            if let badge, !showsActionIcon {
                SmartEntryBadge(badge: badge, emphasized: emphasized)
            } else {
                Image(systemName: isRunning ? "stop.fill" : "play.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(iconStyle)
            }
        }
        .frame(width: 22, height: 22)
        .background {
            RoundedRectangle(cornerRadius: 5)
                .fill(pillFill)
        }
    }

    private var iconStyle: AnyShapeStyle {
        if emphasized {
            return AnyShapeStyle(Color.white.opacity(interaction.isHovered || interaction.isPressed ? 1.0 : 0.85))
        }
        if interaction.isHovered || interaction.isPressed {
            return AnyShapeStyle(.primary)
        }
        return AnyShapeStyle(.secondary)
    }

    private var pillFill: Color {
        if emphasized {
            if interaction.isPressed { return .white.opacity(0.32) }
            if interaction.isHovered { return .white.opacity(0.20) }
            return .clear
        }
        if interaction.isPressed { return .primary.opacity(0.16) }
        if interaction.isHovered { return .primary.opacity(0.08) }
        return .clear
    }
}

struct SmartEntryBadge: View {
    let badge: SmartEntry.Badge
    var emphasized = false
    var interaction: BadgeInteractionState? = nil

    var body: some View {
        switch badge {
        case .count(let count):
            Text(count, format: .number)
                .font(.caption.monospacedDigit())
                .foregroundStyle(emphasized ? AnyShapeStyle(Color.white.opacity(0.8)) : AnyShapeStyle(.secondary))
        case .git(let status):
            if let interaction {
                InteractiveGitBadge(code: status, emphasized: emphasized, interaction: interaction)
            } else {
                GitStatusLabel(code: status, emphasized: emphasized)
            }
        case .modified:
            Text("M")
                .font(.caption.weight(.semibold).monospaced())
                .foregroundStyle(.orange)
        case .unsaved:
            Image(systemName: "circle.fill")
                .imageScale(.small)
                .font(.system(size: 7))
                .foregroundStyle(emphasized ? AnyShapeStyle(Color.white.opacity(0.85)) : AnyShapeStyle(.secondary))
        case .running:
            ProgressView().controlSize(.mini)
        case .backgroundWork:
            Image(systemName: "clock")
                .foregroundStyle(emphasized ? AnyShapeStyle(Color.white.opacity(0.8)) : AnyShapeStyle(.secondary))
        case .needsYou:
            Image(systemName: "exclamationmark.bubble.fill")
                .foregroundStyle(emphasized ? AnyShapeStyle(Color.white) : AnyShapeStyle(.tint))
        case .exited(let code):
            Image(systemName: code == 0 ? "checkmark.circle" : "xmark.octagon.fill")
                .foregroundStyle(code == 0 ? (emphasized ? Color.white.opacity(0.8) : Color.secondary) : Color.red)
        case .stopped:
            Image(systemName: "stop.circle")
                .foregroundStyle(emphasized ? AnyShapeStyle(Color.white.opacity(0.8)) : AnyShapeStyle(.secondary))
        case .review:
            Image(systemName: "plusminus.circle.fill")
                .foregroundStyle(emphasized ? AnyShapeStyle(Color.white) : AnyShapeStyle(.tint))
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(emphasized ? Color.white : Color.red)
        }
    }
}

private struct InteractiveGitBadge: View {
    let code: String
    let emphasized: Bool
    @ObservedObject var interaction: BadgeInteractionState

    var body: some View {
        GitStatusLabel(code: code, emphasized: emphasized)
            .background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(fill)
                    .padding(.horizontal, -4)
                    .padding(.vertical, -4)
            }
    }

    private var fill: Color {
        if emphasized {
            if interaction.isPressed { return .white.opacity(0.32) }
            if interaction.isHovered { return .white.opacity(0.20) }
            return .clear
        }
        if interaction.isPressed { return .primary.opacity(0.16) }
        if interaction.isHovered { return .primary.opacity(0.08) }
        return .clear
    }
}

extension SmartEntry.Badge {
    var accessibilityText: String { accessibilityText(for: .changes) }

    func accessibilityText(for kind: SmartEntry.Kind) -> String {
        switch self {
        case .count(let count):
            switch kind {
            case .worktrees: count == 1 ? "1 worktree" : "\(count) worktrees"
            case .github: count == 1 ? "1 unresolved comment" : "\(count) unresolved comments"
            case .problems: count == 1 ? "1 problem" : "\(count) problems"
            default: "\(count) changes"
            }
        case .git(let status): GitStatusColors.badge(for: status).accessibilityDescription
        case .modified: "modified"
        case .unsaved: "unsaved"
        case .running: "running"
        case .needsYou: "needs you"
        case .backgroundWork: "background work running"
        case .exited(let code): code == 0 ? "succeeded" : "failed with exit code \(code)"
        case .stopped: "stopped"
        case .review: "ready for review"
        case .failed: "failed"
        }
    }
}

extension SmartEntry.Kind {
    /// Every symbol that can show in a pane needs a `.fill` variant: the sidebar fills the
    /// icon of an entry that is open in a pane.
    var symbolName: String {
        switch self {
        case .home: "house"
        case .mainFolder: "square.grid.2x2"
        case .referenceFolder: "folder.badge.gearshape"
        case .changes: "plusminus.circle"
        case .worktrees: "square.stack.3d.up"
        case .github: "cloud"
        case .chat: "bubble.left.and.bubble.right"
        case .plan: "list.bullet.clipboard"
        case .terminal: "terminal"
        case .build: "hammer"
        case .tasksEditor: "wrench.and.screwdriver"
        case .problems: "exclamationmark.triangle"
        case .help: "book"
        case .settings: "gearshape"
        case .find: "magnifyingglass.circle"
        case .history: "clock"
        case .file: "doc.text"
        case .folder: "folder"
        case .diff: "rectangle.split.2x1"
        case .commit: "smallcircle.filled.circle"
        case .recentlyClosed: "clock.arrow.circlepath"
        }
    }
}

/// How persistent entries are set apart from the non-persistent ones below them.
enum SidebarSeparator: String, CaseIterable {
    /// The section gap alone.
    case gap
    /// The native row separator, with no extra space.
    case line
    /// A line drawn in the middle of the section gap, so it has room while every row keeps
    /// the same height.
    case gapLine
    static let defaultsKey = "PreSidebarSeparator"
}

/// Where the separator line goes, in global coordinates, from the rows on either side.
@MainActor
final class SeparatorLineGeometry: ObservableObject {
    /// Rows scrolled out of the list stop reporting and disappear; the line then follows the
    /// remaining one at the last known distance, and hides once both are gone. Tracks current
    /// boundary entry IDs so departing rows cannot corrupt the divider while animating out.
    @MainActor
    final class Line: ObservableObject {
        @Published private(set) var y: CGFloat?
        private var position = SidebarSeparatorPosition()

        func syncEdges(upperID: SmartEntry.ID?, lowerID: SmartEntry.ID?) {
            position.setEdges(upperID: upperID, lowerID: lowerID)
        }

        func reportUpper(_ value: CGFloat, for id: SmartEntry.ID) {
            if position.reportUpper(Double(value), for: id) { publishY() }
        }

        func clearUpper(for id: SmartEntry.ID) {
            if position.clearUpper(for: id) { publishY() }
        }

        func reportLower(_ value: CGFloat, for id: SmartEntry.ID) {
            if position.reportLower(Double(value), for: id) { publishY() }
        }

        func clearLower(for id: SmartEntry.ID) {
            if position.clearLower(for: id) { publishY() }
        }

        func dropStaleUpperIfUnreported() {
            if position.dropStaleUpperIfUnreported() { publishY() }
        }

        func dropStaleLowerIfUnreported() {
            if position.dropStaleLowerIfUnreported() { publishY() }
        }

        private func publishY() {
            let next = position.y.map { CGFloat($0) }
            if y != next { y = next }
        }
    }
    let line = Line()
}

/// Draws the separator line over the list, in the middle of the gap between the groups.
/// The list clips drawing inside rows, so the line lives above it and follows the rows'
/// reported frames as the list scrolls. It hides under the toolbar.
private struct SeparatorLineOverlay: View {
    @ObservedObject var line: SeparatorLineGeometry.Line

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            if let lineY = line.y {
                let y = lineY - frame.minY
                // The list's frame already starts below the toolbar (minY 40 in the window) yet
                // still reports the toolbar as a 40 pt top inset; counting both hid a line that sits
                // just under the first row. The toolbar's bottom is whichever of the two is lower.
                let toolbarBottom = max(frame.minY, proxy.safeAreaInsets.top)
                let visible = lineY > toolbarBottom && y < frame.height - proxy.safeAreaInsets.bottom
                Rectangle()
                    .fill(.separator)
                    .frame(height: 1 / (NSScreen.main?.backingScaleFactor ?? 2))
                    .padding(.horizontal, 16)
                    .position(x: frame.width / 2, y: y)
                    .opacity(visible ? 1 : 0)
            }
        }
        .allowsHitTesting(false)
    }
}

