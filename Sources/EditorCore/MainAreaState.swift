import Foundation

/// Where a dragged entry lands on a pane: the middle replaces it, an edge band splits that side.
public enum DropZone: Equatable, Sendable {
    case replace
    case split(MainAreaLayout.Edge)

    /// Share of the width (or height) each edge band takes.
    public static let edgeBand = 0.25

    /// The zone under `point`, given in the pane's own coordinates (any origin convention for
    /// the vertical axis is fine as long as `top` is `y == 0`). Inside an edge band the nearest
    /// edge wins; at a corner the edge nearer in proportion to the pane's size wins, and a tie
    /// goes to left/right.
    public static func zone(at point: CGPoint, in size: CGSize, band: Double = edgeBand) -> DropZone {
        guard size.width > 0, size.height > 0 else { return .replace }
        let fx = min(max(point.x / size.width, 0), 1)
        let fy = min(max(point.y / size.height, 0), 1)
        let dx = min(fx, 1 - fx)
        let dy = min(fy, 1 - fy)
        if min(dx, dy) >= band { return .replace }
        if dx <= dy { return .split(fx < 0.5 ? .left : .right) }
        return .split(fy < 0.5 ? .top : .bottom)
    }

    /// The zone for dragging `entry` over `pane`. Its own pane is one zone: a drop there only
    /// focuses it, so offering edges would promise a split that never happens.
    public static func zone(dragging entry: String?, over pane: MainAreaLayout.PaneID,
                            in layout: MainAreaLayout, at point: CGPoint, size: CGSize) -> DropZone {
        if let entry, layout.entry(in: pane) == entry { return .replace }
        return zone(at: point, in: size)
    }

    public func location(in pane: MainAreaLayout.PaneID) -> MainAreaLayout.Location {
        switch self {
        case .replace: .replace(pane)
        case let .split(edge): .split(pane, edge)
        }
    }
}

/// The layout and popup state of a window's main area.
///
/// One place at a time: an entry shows in a pane or in the popup stack, never both, so a file's
/// single text view always has one owner. Opening a popup takes the entry out of its pane.
/// Closing pops the top popup; expanding turns the top popup into a pane (and dismisses the rest
/// of the stack), returning where it came from if the layout hasn't changed meanwhile.
public struct MainAreaState: Equatable, Sendable, Codable {
    public private(set) var layout = MainAreaLayout()
    /// Stacked popups, oldest at index 0 and active top popup at `last`. Not saved: a restored
    /// window has no popups.
    public private(set) var popups: [Popup] = []
    /// The active top popup, if any.
    public var popup: Popup? { popups.last }
    public var isLaunchingPopup: Bool { popup?.kind == .popupLauncher }

    public struct Popup: Equatable, Sendable {
        public var entry: String
        var kind: SmartEntry.Kind
        /// The layout before the entry left its pane, and right after. If nothing changed while
        /// the popup was open, going back to the pane restores the first exactly (same pane IDs).
        var layoutBefore: MainAreaLayout?
        var layoutAfter: MainAreaLayout?
        /// True when peeking a read-only representation (such as a Git diff) over an
        /// already-open pane without taking that pane out of the layout.
        public var keepsPane = false
        /// Opened on top of another popup, so closing it gives its entry back to its pane.
        var isStacked = false
        /// It left a pane to become the popup; expanding it goes back there.
        public var cameFromPane: Bool { layoutBefore != nil }
    }

    private enum CodingKeys: String, CodingKey { case layout }

    public init() {}

    public var focusedEntry: String? { layout.focusedEntry }

    /// Entries visible in the main area: every pane's entry and every stacked popup's.
    public var shownEntries: Set<String> {
        Set(layout.leaves.map(\.entry) + popups.map(\.entry))
    }

    /// What keyboard commands such as Save act on: the top popup, else the focused pane's entry.
    public var activeEntry: String? { popup?.entry ?? layout.focusedEntry }

    public mutating func drop(_ entry: SmartEntry, on pane: MainAreaLayout.PaneID?, zone: DropZone) {
        closeAllPopups()
        open(entry, at: pane.map { zone.location(in: $0) })
    }

    /// Pushes `entry` onto the popup stack. If `entry` is already earlier in the stack, pops back
    /// to it instead of duplicating. Unless `keepsPane` is true (a read-only peek such as a Git
    /// diff), an entry shown in a pane leaves it: the split collapses and focus moves to its
    /// sibling.
    public mutating func openPopup(_ entry: SmartEntry, keepsPane: Bool = false) {
        if popups.last?.entry == entry.id && popups.last?.keepsPane == keepsPane { return }
        if popups.contains(where: { $0.entry == entry.id }) {
            popPopups(to: entry.id)
            return
        }
        var next = Popup(entry: entry.id, kind: entry.kind, keepsPane: keepsPane, isStacked: !popups.isEmpty)
        if !keepsPane, let pane = layout.pane(containing: entry.id) {
            next.layoutBefore = layout
            layout.close(pane)
            next.layoutAfter = layout
        }
        popups.append(next)
    }

    /// Pops the top popup. A stacked popup's entry goes back to the pane it left, unless the
    /// layout changed meanwhile; otherwise the entry stays out of the main area.
    public mutating func closePopup() {
        guard let closed = popups.popLast() else { return }
        if closed.isStacked { returnToPane(closed) }
    }

    /// Launchers fill in place. Other popups only replace like-for-like sessions on request.
    public func canReplaceTopPopup(with entry: SmartEntry, replacingSameKind: Bool) -> Bool {
        guard let popup, !popup.keepsPane,
              isLaunchingPopup || (replacingSameKind && popup.kind == entry.kind) else { return false }
        return layout.pane(containing: entry.id) == nil && !popups.contains { $0.entry == entry.id }
    }

    /// Replaces the top popup's entry in place without adding another layer to the popup stack.
    /// The new entry also takes over the pane the popup came from, so expanding goes there,
    /// unless it already has a pane of its own to go back to.
    public mutating func replaceTopPopup(_ entry: SmartEntry) {
        guard !popups.isEmpty else {
            openPopup(entry)
            return
        }
        let top = popups.count - 1
        popups[top].entry = entry.id
        popups[top].kind = entry.kind
        guard let before = popups[top].layoutBefore, let after = popups[top].layoutAfter,
              // Not always the replaced entry: an earlier replacement may have kept its own pane.
              let left = before.leaves.first(where: { after.pane(containing: $0.entry) == nil })?.entry,
              !popups.contains(where: { $0.layoutBefore?.pane(containing: entry.id) != nil }) else { return }
        // Popups below compare with the layout this one restores, so theirs change too. Its own
        // `layoutAfter` must keep matching the current layout, which isn't renamed.
        popups[top].layoutBefore?.rename(entry: left, to: entry.id)
        for index in 0..<top {
            popups[index].layoutBefore?.rename(entry: left, to: entry.id)
            popups[index].layoutAfter?.rename(entry: left, to: entry.id)
        }
    }

    /// Undoes `popup`'s entry leaving its pane, if the layout hasn't changed since. Popups close
    /// last-in first-out, so each one finds the layout as it left it.
    private mutating func returnToPane(_ popup: Popup) {
        if let before = popup.layoutBefore, layout == popup.layoutAfter { layout = before }
    }

    /// Dismisses every popup in the stack.
    public mutating func closeAllPopups() {
        while !popups.isEmpty { closePopup() }
    }

    /// Pops every popup above the one showing `entryID`, bringing that popup to the top.
    public mutating func popPopups(to entryID: String) {
        guard popups.contains(where: { $0.entry == entryID }) else { return }
        while popups.last?.entry != entryID { closePopup() }
    }

    /// Expands the top popup into a pane, dismissing any remaining popups behind it. An entry that
    /// came from a pane goes back exactly where it was if the layout hasn't changed meanwhile; otherwise it opens in the fixed layout (blank slot or least recently
    /// used pane).
    @discardableResult
    public mutating func expandPopup() -> MainAreaLayout.PaneID? {
        guard !isLaunchingPopup else { return nil }
        guard let current = popups.popLast() else { return nil }
        returnToPane(current)
        closeAllPopups()
        if let existing = layout.pane(containing: current.entry) {
            layout.focus(existing)
            layout.commitProvisional(existing)
            return existing
        }
        return layout.open(current.entry)
    }

    /// A popup that never finished opening (a swipe let go early): an entry that came from a
    /// pane returns to it, as if nothing happened; otherwise it just pops.
    public mutating func cancelPopup() {
        guard let current = popups.popLast() else { return }
        if popups.isEmpty, let before = current.layoutBefore, layout == current.layoutAfter {
            layout = before
        } else if current.cameFromPane {
            _ = layout.open(current.entry)
        }
    }

    public mutating func focus(_ pane: MainAreaLayout.PaneID) { layout.focus(pane) }

    public mutating func commitProvisional(_ pane: MainAreaLayout.PaneID) { layout.commitProvisional(pane) }

    public mutating func setSplitFraction(_ fraction: Double, for divider: SplitGeometry.Divider.ID) {
        layout.setSplitFraction(fraction, for: divider)
    }

    public mutating func resetSplitFraction(for divider: SplitGeometry.Divider.ID) {
        layout.resetSplitFraction(for: divider)
    }

    public mutating func resetAllSplitFractions() {
        layout.resetAllSplitFractions()
    }

    @discardableResult
    public mutating func splitBlank(from pane: MainAreaLayout.PaneID? = nil, edge: MainAreaLayout.Edge, splitRoot: Bool = false) -> MainAreaLayout.PaneID {
        layout.splitBlank(from: pane, edge: edge, splitRoot: splitRoot)
    }

    /// Opens an entry in the fixed layout (blank slot, provisional pane, or least recently used pane).
    @discardableResult
    public mutating func open(_ entry: SmartEntry, provisional: Bool = false) -> MainAreaLayout.PaneID {
        popups.removeAll { $0.entry == entry.id }
        return layout.open(entry.id, provisional: provisional)
    }

    /// Opens an entry at an explicit location (a drop or a directional menu command). An entry
    /// already in another pane swaps when dropped onto the center of an occupied pane, moves when
    /// dropped onto a blank slot or split edge, and is only focused when dropped on its own pane.
    @discardableResult
    public mutating func open(_ entry: SmartEntry, at location: MainAreaLayout.Location?,
                              provisional: Bool = false) -> MainAreaLayout.PaneID {
        popups.removeAll { $0.entry == entry.id }
        if let existing = layout.pane(containing: entry.id) {
            guard let location, existing != location.pane, layout.contains(pane: location.pane) else {
                layout.focus(existing)
                return existing
            }
            if case let .replace(target) = location {
                if !layout.isBlank(target) {
                    layout.swap(existing, target)
                    return target
                }
                layout.empty(existing)
            } else {
                layout.removeSlot(existing)
            }
        }
        return layout.open(entry.id, at: location, provisional: provisional)
    }

    /// Where Back or Forward can go in a pane, nearest first, each with its `navigate` offset.
    /// Skips entries already in a pane and ones closed in the sidebar. A popup blocks navigation;
    /// `ignoringPopups` still lists the steps, so the header can keep its buttons while one is open.
    public func historySteps(in pane: MainAreaLayout.PaneID, forward: Bool,
                             hidden: Set<SmartEntry.ID>,
                             ignoringPopups: Bool = false) -> [(offset: Int, id: SmartEntry.ID)] {
        guard ignoringPopups || popups.isEmpty else { return [] }
        return layout.destinations(in: pane, forward: forward).enumerated().compactMap { index, id in
            guard layout.pane(containing: id) == nil, !hidden.contains(id) else { return nil }
            return ((index + 1) * (forward ? 1 : -1), id)
        }
    }

    public mutating func navigate(in pane: MainAreaLayout.PaneID, offset: Int) {
        guard popups.isEmpty else { return }
        _ = layout.navigate(in: pane, offset: offset)
    }

    /// Closes a pane. Pass `collapseSlot: true` for explicit layout-collapsing actions.
    public mutating func close(_ pane: MainAreaLayout.PaneID, collapseSlot: Bool = false) {
        if collapseSlot {
            layout.removeSlot(pane)
        } else {
            layout.close(pane)
        }
    }

    /// Takes an entry out of the main area wherever it shows, as a pane or in the popup stack
    /// (a sidebar close).
    public mutating func remove(_ entry: String) {
        popups.removeAll { $0.entry == entry }
        layout.close(entry: entry)
    }

    /// Puts back the state from before a `remove`, given the state right after it: exactly
    /// (pane IDs, popups) if the split tree hasn't changed since, otherwise the entry reopens
    /// in the focused pane if it was showing.
    public mutating func restore(_ entry: SmartEntry, before: MainAreaState, after: MainAreaState) {
        if layout.root == after.layout.root, popups.isEmpty {
            self = before
            return
        }
        let wasShown = before.layout.pane(containing: entry.id) != nil
            || before.popups.contains { $0.entry == entry.id }
        if wasShown { open(entry) }
    }

    /// An entry's file was renamed: its pane and any stacked popup follow it to the new ID.
    public mutating func rename(entry old: String, to new: String) {
        guard old != new else { return }
        layout.rename(entry: old, to: new)
        for index in popups.indices {
            if popups[index].entry == old { popups[index].entry = new }
            popups[index].layoutBefore?.rename(entry: old, to: new)
            popups[index].layoutAfter?.rename(entry: old, to: new)
        }
    }

    /// Replaces the tiled layout (for example when switching to another branch's saved panes).
    /// Any open popups stay open unless their entry now appears in the new layout, and their
    /// return-to-pane snapshots are cleared because the underlying layout changed.
    public mutating func replaceLayout(_ newLayout: MainAreaLayout) {
        layout = newLayout
        popups.removeAll { !$0.keepsPane && layout.pane(containing: $0.entry) != nil }
        for index in popups.indices {
            popups[index].layoutBefore = nil
            popups[index].layoutAfter = nil
        }
    }

    /// Drops every entry for which `isValid` is false from the layout (collapsing its split),
    /// popup stack, and pane histories.
    public mutating func prune(keeping isValid: (String) -> Bool) {
        popups.removeAll { !isValid($0.entry) }
        for leaf in layout.leaves where !isValid(leaf.entry) { layout.close(leaf.pane) }
        layout.pruneHistories(keeping: isValid)
    }
}

/// The main folder's `.pre/main-area.json`: the layout (with pane IDs and split proportions)
/// and the recently opened files, so a window returns as it was.
/// Paths are absolute.
public enum MainAreaStore {
    public static func fileURL(main: URL) -> URL {
        PreFolder.url(main: main).appending(path: "main-area.json", directoryHint: .notDirectory)
    }

    public static let currentVersion = 2

    public struct File: Equatable, Codable, Sendable {
        public var version = MainAreaStore.currentVersion
        public var state: MainAreaState
        /// Absolute paths of recently opened files, newest first.
        public var recentFiles: [String]
        /// Absolute paths of folders opened as entries, newest first.
        public var recentFolders: [String]
        /// Entries hidden from the sidebar with a left swipe or Hide.
        public var hidden: [String]
        /// Default-dynamic entries pinned to the persistent section, in pin order.
        public var pinned: [String]
        /// Default-persistent entries unpinned to the dynamic section.
        public var unpinned: [String]
        /// Custom user sort order for persistent entries. Absent when default order is kept.
        public var persistentOrder: [String]?
        /// Recent file and folder entries added by Open All and not yet opened, in selection order.
        /// Absent when there are none.
        public var unread: [String]?
        /// Last selected task label for the title bar Run Task button. Absent when none was selected.
        public var selectedTask: String?
        /// Per-branch pane layouts remembered when `mainArea.separatePanesPerBranch` is on.
        public var branchLayouts: BranchPaneLayouts?

        public init(state: MainAreaState, recentFiles: [String], recentFolders: [String] = [], hidden: [String] = [],
                    pinned: [String] = [], unpinned: [String] = [], persistentOrder: [String] = [], unread: [String] = [],
                    selectedTask: String? = nil, branchLayouts: BranchPaneLayouts? = nil) {
            self.state = state
            self.recentFiles = recentFiles
            self.recentFolders = recentFolders
            self.hidden = hidden.sorted()
            self.pinned = pinned
            self.unpinned = unpinned.sorted()
            self.persistentOrder = persistentOrder.isEmpty ? nil : persistentOrder
            self.unread = unread.isEmpty ? nil : unread
            self.selectedTask = selectedTask?.isEmpty == true ? nil : selectedTask
            self.branchLayouts = branchLayouts?.isEmpty == true ? nil : branchLayouts
        }
    }

    /// Entry IDs that name a file or folder are valid while it exists with the matching type;
    /// other IDs always are.
    public static func exists(_ id: String, fileManager: FileManager = .default) -> Bool {
        if id.hasPrefix("file:") {
            let path = String(id.dropFirst(5))
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDir) else { return false }
            if !isDir.boolValue { return true }
            let url = URL(filePath: path)
            return (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
        }
        if id.hasPrefix("folder:") {
            let path = String(id.dropFirst(7))
            var isDir: ObjCBool = false
            return fileManager.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        }
        return true
    }

    /// Entries whose file or folder no longer exists are dropped. `nil` when there is no file,
    /// or it is unreadable or from a newer version.
    public static func load(main: URL, fileManager: FileManager = .default) -> File? {
        guard let data = try? Data(contentsOf: fileURL(main: main)),
              var file = try? JSONDecoder().decode(File.self, from: data),
              file.version <= currentVersion else { return nil }
        file.state.prune { exists($0, fileManager: fileManager) }
        file.recentFiles.removeAll { !exists("file:" + $0, fileManager: fileManager) }
        file.recentFolders.removeAll { !exists("folder:" + $0, fileManager: fileManager) }
        file.hidden.removeAll { !exists($0, fileManager: fileManager) }
        let savedPanes = file.branchLayouts
        file.pinned.removeAll { !exists($0, fileManager: fileManager) && savedPanes?.containsPane($0) != true }
        file.unpinned.removeAll { !exists($0, fileManager: fileManager) }
        file.persistentOrder?.removeAll { !exists($0, fileManager: fileManager) && savedPanes?.containsPane($0) != true }
        if file.persistentOrder?.isEmpty == true { file.persistentOrder = nil }
        file.unread?.removeAll { !exists($0, fileManager: fileManager) }
        return file
    }

    /// Writes nothing, and creates no `.pre/`, for an empty state that was never saved.
    public static func save(_ file: File, main: URL, keepOutOfGit: Bool = true) throws {
        let url = fileURL(main: main)
        if file.state.layout.isEmpty, file.recentFiles.isEmpty, file.recentFolders.isEmpty, file.hidden.isEmpty,
           file.pinned.isEmpty, file.unpinned.isEmpty, file.persistentOrder == nil, file.selectedTask == nil,
           file.branchLayouts == nil,
           !FileManager.default.fileExists(atPath: url.path) { return }
        try PreFolder.prepare(main: main, keepOutOfGit: keepOutOfGit)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(file).write(to: url, options: .atomic)
    }
}
