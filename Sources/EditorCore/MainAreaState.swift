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
/// One place at a time: an entry shows in a pane or in the popup, never both, so a file's
/// single text view always has one owner. Opening the popup takes the entry out of its pane.
/// Closing the popup just closes it; expanding it turns it back into a pane, where it came
/// from if the layout hasn't changed meanwhile.
public struct MainAreaState: Equatable, Sendable, Codable {
    public private(set) var layout = MainAreaLayout()
    /// The entry shown as the popup. Not saved: a restored window has no popup.
    public private(set) var popup: Popup?
    /// When true, non-popup opens fill blank slots or replace the least recently used pane,
    /// and closing an occupied pane leaves its slot blank. Not saved (controlled by settings).
    public var fixedLayout = false

    public struct Popup: Equatable, Sendable {
        public var entry: String
        var kind: SmartEntry.Kind
        /// The layout before the entry left its pane, and right after. If nothing changed
        /// while the popup was open, closing it restores the first exactly (same pane IDs).
        var layoutBefore: MainAreaLayout?
        var layoutAfter: MainAreaLayout?
        /// True when peeking a read-only representation (such as a Git diff) over an
        /// already-open pane without taking that pane out of the layout.
        public var keepsPane = false
        var back: [String] = []
        var forward: [String] = []
        /// It left a pane to become the popup; expanding it goes back there.
        public var cameFromPane: Bool { layoutBefore != nil }
    }

    private enum CodingKeys: String, CodingKey { case layout }

    public init() {}

    public var focusedEntry: String? { layout.focusedEntry }

    /// Entries visible in the main area: every pane's entry and the popup's.
    public var shownEntries: Set<String> {
        Set(layout.leaves.map(\.entry) + [popup?.entry].compactMap { $0 })
    }

    /// What keyboard commands such as Save act on: the popup, else the focused pane's entry.
    public var activeEntry: String? { popup?.entry ?? layout.focusedEntry }

    /// Shows `entry` as the popup. When another popup is already open, replaces its entry in place
    /// and pushes the previous entry onto the popup's back history. Unless `keepsPane` is true (a
    /// read-only peek such as a Git diff), an entry shown in a pane leaves it: the split
    /// collapses and focus moves to its sibling.
    public mutating func openPopup(_ entry: SmartEntry, keepsPane: Bool = false) {
        if popup?.entry == entry.id && popup?.keepsPane == keepsPane { return }
        var back = popup?.back ?? []
        if let previous = popup?.entry, previous != entry.id {
            back.append(previous)
        }
        popup = nil
        var next = Popup(entry: entry.id, kind: entry.kind, keepsPane: keepsPane, back: back)
        if !keepsPane, let pane = layout.pane(containing: entry.id) {
            next.layoutBefore = layout
            layout.close(pane, fixedLayout: fixedLayout)
            next.layoutAfter = layout
        }
        popup = next
    }

    public func popupDestinations(forward: Bool) -> [String] {
        guard let popup else { return [] }
        return (forward ? popup.forward : popup.back).reversed()
    }

    @discardableResult
    public mutating func navigatePopup(offset: Int) -> String? {
        guard offset != 0, var current = popup else { return nil }
        let forward = offset > 0
        let stack = forward ? \Popup.forward : \Popup.back
        let opposite = forward ? \Popup.back : \Popup.forward
        guard offset.magnitude <= current[keyPath: stack].count else { return nil }
        let target = current[keyPath: stack][current[keyPath: stack].count - abs(offset)]
        guard layout.pane(containing: target) == nil else { return nil }
        for _ in 0..<abs(offset) {
            current[keyPath: opposite].append(current.entry)
            current.entry = current[keyPath: stack].removeLast()
        }
        current.keepsPane = false
        current.layoutBefore = nil
        current.layoutAfter = nil
        popup = current
        return current.entry
    }

    /// Closes the popup. Its entry stays out of the main area.
    public mutating func closePopup() { popup = nil }

    /// Expands the popup into a pane, which is focused and returned. An entry that came from a
    /// pane goes back exactly where it was if the layout hasn't changed meanwhile; otherwise
    /// (or for an entry that wasn't in a pane) it opens at `placement`, as a click on its row would.
    @discardableResult
    public mutating func expandPopup(placement: EntryPlacement = .currentPane) -> MainAreaLayout.PaneID? {
        guard let current = popup else { return nil }
        popup = nil
        if let before = current.layoutBefore, layout == current.layoutAfter,
           let pane = before.pane(containing: current.entry) {
            layout = before
            layout.focus(pane)
            return pane
        }
        if let existing = layout.pane(containing: current.entry) {
            layout.focus(existing)
            return existing
        }
        return fixedLayout ? layout.openFixed(current.entry) : place(current.entry, placement: placement)
    }

    /// A popup that never finished opening (a swipe let go early): an entry that came from a
    /// pane returns to it, as if nothing happened; otherwise it just closes.
    public mutating func cancelPopup() {
        if let before = popup?.layoutBefore, layout == popup?.layoutAfter {
            layout = before
            popup = nil
        } else if popup?.cameFromPane == true {
            expandPopup()
        } else {
            popup = nil
        }
    }

    public mutating func focus(_ pane: MainAreaLayout.PaneID) { layout.focus(pane) }

    public mutating func setSplitFraction(_ fraction: Double, for divider: SplitGeometry.Divider.ID) {
        layout.setSplitFraction(fraction, for: divider)
    }

    public mutating func resetSplitFraction(for divider: SplitGeometry.Divider.ID) {
        layout.resetSplitFraction(for: divider)
    }

    public mutating func resetAllSplitFractions() {
        layout.resetAllSplitFractions()
    }

    public mutating func collapseBlankSlots() {
        layout.collapseBlankSlots()
    }

    @discardableResult
    public mutating func splitBlank(from pane: MainAreaLayout.PaneID? = nil, edge: MainAreaLayout.Edge) -> MainAreaLayout.PaneID {
        layout.splitBlank(from: pane, edge: edge)
    }

    /// Opens an entry in the focused pane (or via fixed layout when enabled).
    @discardableResult
    public mutating func open(_ entry: SmartEntry) -> MainAreaLayout.PaneID {
        if popup?.entry == entry.id { popup = nil }
        return fixedLayout ? layout.openFixed(entry.id) : layout.open(entry.id)
    }

    /// Opens an entry according to its group's configured placement. An entry already in a pane
    /// is focused; an entry already in the popup expands into a pane. In fixed layout mode,
    /// all non-popup placements use the fixed layout.
    public mutating func open(_ entry: SmartEntry, placement: EntryPlacement) {
        if let existing = layout.pane(containing: entry.id) {
            layout.focus(existing)
            return
        }
        if popup?.entry == entry.id {
            expandPopup(placement: placement)
            return
        }
        if placement == .popup {
            openPopup(entry)
        } else if fixedLayout {
            layout.openFixed(entry.id)
        } else {
            place(entry.id, placement: placement)
        }
    }

    /// Opens an entry in the layout at a placement (`.popup` counts as the current pane).
    @discardableResult
    private mutating func place(_ entry: String, placement: EntryPlacement) -> MainAreaLayout.PaneID {
        switch placement {
        case .currentPane, .popup:
            return layout.open(entry)
        case .fullArea:
            let focused = layout.focusedPane
            for leaf in layout.leaves where leaf.pane != focused { layout.close(leaf.pane) }
            return layout.open(entry)
        case .leftPane: return layout.openOnSide(entry, edge: .left)
        case .rightPane: return layout.openOnSide(entry, edge: .right)
        case .topPane: return layout.openOnSide(entry, edge: .top)
        case .bottomPane: return layout.openOnSide(entry, edge: .bottom)
        }
    }

    /// Opens an entry at an explicit location (a drop or a directional menu command). An entry
    /// already in another pane moves there; dropped on its own pane it is only focused.
    @discardableResult
    public mutating func open(_ entry: SmartEntry, at location: MainAreaLayout.Location?) -> MainAreaLayout.PaneID {
        if popup?.entry == entry.id { popup = nil }
        if let existing = layout.pane(containing: entry.id) {
            guard let location, existing != location.pane, layout.contains(pane: location.pane) else {
                layout.focus(existing)
                return existing
            }
            if fixedLayout, case .replace = location {
                layout.empty(existing)
            } else {
                layout.removeSlot(existing)
            }
        }
        return layout.open(entry.id, at: location)
    }

    public mutating func navigate(in pane: MainAreaLayout.PaneID, offset: Int) {
        guard popup == nil else { return }
        _ = layout.navigate(in: pane, offset: offset)
    }

    /// Closes a pane. Pass `collapseSlot: true` for explicit layout-collapsing actions.
    public mutating func close(_ pane: MainAreaLayout.PaneID, collapseSlot: Bool = false) {
        if collapseSlot {
            layout.removeSlot(pane)
        } else {
            layout.close(pane, fixedLayout: fixedLayout)
        }
    }

    /// Takes an entry out of the main area wherever it shows, as a pane or the popup (a
    /// sidebar close).
    public mutating func remove(_ entry: String) {
        if popup?.entry == entry { popup = nil }
        layout.close(entry: entry, fixedLayout: fixedLayout)
    }

    /// Puts back the state from before a `remove`, given the state right after it: exactly
    /// (pane IDs, popup) if the split tree hasn't changed since, otherwise the entry reopens
    /// in the focused pane if it was showing.
    public mutating func restore(_ entry: SmartEntry, before: MainAreaState, after: MainAreaState) {
        if layout.root == after.layout.root, popup == nil {
            self = before
            return
        }
        let wasShown = before.layout.pane(containing: entry.id) != nil || before.popup?.entry == entry.id
        if wasShown { open(entry) }
    }

    /// An entry's file was renamed: its pane and popup follow it to the new ID.
    public mutating func rename(entry old: String, to new: String) {
        guard old != new else { return }
        layout.rename(entry: old, to: new)
        if var current = popup {
            if current.entry == old { current.entry = new }
            current.back = current.back.map { $0 == old ? new : $0 }
            current.forward = current.forward.map { $0 == old ? new : $0 }
            current.layoutBefore?.rename(entry: old, to: new)
            current.layoutAfter?.rename(entry: old, to: new)
            popup = current
        }
    }

    /// Drops every entry for which `isValid` is false from the layout (collapsing its split)
    /// and pane histories.
    public mutating func prune(keeping isValid: (String) -> Bool) {
        if var current = popup {
            if !isValid(current.entry) {
                self.popup = nil
            } else {
                current.back.removeAll { !isValid($0) }
                current.forward.removeAll { !isValid($0) }
                self.popup = current
            }
        }
        for leaf in layout.leaves where !isValid(leaf.entry) { layout.close(leaf.pane, fixedLayout: fixedLayout) }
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

        public init(state: MainAreaState, recentFiles: [String], recentFolders: [String] = [], hidden: [String] = [],
                    pinned: [String] = [], unpinned: [String] = [], persistentOrder: [String] = []) {
            self.state = state
            self.recentFiles = recentFiles
            self.recentFolders = recentFolders
            self.hidden = hidden.sorted()
            self.pinned = pinned
            self.unpinned = unpinned.sorted()
            self.persistentOrder = persistentOrder.isEmpty ? nil : persistentOrder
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
        file.pinned.removeAll { !exists($0, fileManager: fileManager) }
        file.unpinned.removeAll { !exists($0, fileManager: fileManager) }
        file.persistentOrder?.removeAll { !exists($0, fileManager: fileManager) }
        if file.persistentOrder?.isEmpty == true { file.persistentOrder = nil }
        return file
    }

    /// Writes nothing, and creates no `.pre/`, for an empty state that was never saved.
    public static func save(_ file: File, main: URL, keepOutOfGit: Bool = true) throws {
        let url = fileURL(main: main)
        if file.state.layout.isEmpty, file.recentFiles.isEmpty, file.recentFolders.isEmpty, file.hidden.isEmpty,
           file.pinned.isEmpty, file.unpinned.isEmpty, file.persistentOrder == nil,
           !FileManager.default.fileExists(atPath: url.path) { return }
        try PreFolder.prepare(main: main, keepOutOfGit: keepOutOfGit)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(file).write(to: url, options: .atomic)
    }
}
