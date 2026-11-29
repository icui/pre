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

/// Where each entry was last shown, so clicking it in the sidebar brings it back there.
public struct LocationMemory: Equatable, Sendable, Codable {
    /// What to fall back on when the remembered pane is gone.
    public enum Fallback: Equatable, Sendable, Codable {
        /// It was split off `entry` on this edge.
        case split(entry: String, edge: MainAreaLayout.Edge)
        /// It took over the pane that held `entry`.
        case replaced(entry: String)
    }

    public struct Record: Equatable, Sendable, Codable {
        public var pane: MainAreaLayout.PaneID
        public var fallback: Fallback?

        private enum CodingKeys: String, CodingKey { case pane = "view", fallback }
    }

    public private(set) var records: [String: Record] = [:]

    public init() {}

    public func record(for entry: String) -> Record? { records[entry] }

    public mutating func remember(_ entry: String, pane: MainAreaLayout.PaneID, fallback: Fallback?) {
        records[entry] = Record(pane: pane, fallback: fallback)
    }

    public mutating func forget(_ entry: String) { records[entry] = nil }

    /// Moves an entry's record, and fallbacks that name it, to a new ID.
    public mutating func rename(entry old: String, to new: String) {
        if let record = records.removeValue(forKey: old) { records[new] = record }
        for (entry, record) in records {
            switch record.fallback {
            case let .split(anchor, edge)? where anchor == old:
                records[entry]?.fallback = .split(entry: new, edge: edge)
            case let .replaced(anchor)? where anchor == old:
                records[entry]?.fallback = .replaced(entry: new)
            default: break
            }
        }
    }

    /// Remembered pane if it still exists (the entry replaces whatever shows there), else the
    /// fallback: split the anchor entry's pane on the same edge, or replace the entry it replaced
    /// if it is still open. `nil` means nothing usable is remembered.
    public func location(for entry: String, in layout: MainAreaLayout) -> MainAreaLayout.Location? {
        guard let record = records[entry] else { return nil }
        if case let .split(_, edge)? = record.fallback, case let .leaf(only, _)? = layout.root {
            // A surviving pane can now fill the window. Recreate the chosen edge.
            return .split(only, edge)
        }
        if layout.entry(in: record.pane) != nil { return .replace(record.pane) }
        switch record.fallback {
        case let .split(anchor, edge)?:
            if let pane = layout.pane(containing: anchor) ?? layout.focusedPane { return .split(pane, edge) }
        case let .replaced(old)?:
            if let pane = layout.pane(containing: old) { return .replace(pane) }
        case nil: break
        }
        return nil
    }
}

/// The layout plus its location memory: the whole persisted state of a window's main area.
///
/// One place at a time: an entry shows in a pane or in the popup, never both, so a file's
/// single text view always has one owner. Opening the popup takes the entry out of its pane
/// (keeping its memory). Closing the popup just closes it; expanding it turns it back into a
/// pane, where it came from if it left one.
public struct MainAreaState: Equatable, Sendable, Codable {
    public private(set) var layout = MainAreaLayout()
    public private(set) var memory = LocationMemory()
    /// The entry shown as the popup. Not saved: a restored window has no popup.
    public private(set) var popup: Popup?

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
        /// It left a pane to become the popup; expanding it goes back there.
        public var cameFromPane: Bool { layoutBefore != nil }
    }

    private enum CodingKeys: String, CodingKey { case layout, memory }

    public init() {}

    public var focusedEntry: String? { layout.focusedEntry }

    /// What keyboard commands such as Save act on: the popup, else the focused pane's entry.
    public var activeEntry: String? { popup?.entry ?? layout.focusedEntry }

    /// Shows `entry` as the popup, closing any other popup. Unless `keepsPane` is true (a
    /// read-only peek such as a Git diff), an entry shown in a pane leaves it: the split
    /// collapses and focus moves to its sibling.
    public mutating func openPopup(_ entry: SmartEntry, keepsPane: Bool = false) {
        if popup?.entry == entry.id && popup?.keepsPane == keepsPane { return }
        popup = nil
        var next = Popup(entry: entry.id, kind: entry.kind, keepsPane: keepsPane)
        if !keepsPane, let pane = layout.pane(containing: entry.id) {
            next.layoutBefore = layout
            layout.close(pane)
            next.layoutAfter = layout
        }
        popup = next
    }

    /// Closes the popup. Its entry stays out of the main area; its memory is kept, so opening
    /// it from the sidebar later brings it back where it was last shown.
    public mutating func closePopup() { popup = nil }

    /// Expands the popup into a pane, which is focused and returned. An entry that came from a
    /// pane goes back exactly where it was if the layout hasn't changed meanwhile; otherwise
    /// (or for an entry that wasn't in a pane) it opens at its remembered location or its
    /// kind's default, as a click on its row would.
    @discardableResult
    public mutating func expandPopup() -> MainAreaLayout.PaneID? {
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
        return openRemembered(current.entry, kind: current.kind)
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

    /// Opens an entry from the sidebar: an entry already in a pane is focused; otherwise it goes
    /// where it was last shown, else at its kind's default location.
    @discardableResult
    public mutating func open(_ entry: SmartEntry) -> MainAreaLayout.PaneID {
        if popup?.entry == entry.id { popup = nil }
        if let existing = layout.pane(containing: entry.id) {
            layout.focus(existing)
            return existing
        }
        return openRemembered(entry.id, kind: entry.kind)
    }

    /// Opens an entry at its group's Open … In setting without changing the remembered
    /// placement. An entry already in a pane or the popup opens as a click on its row would.
    public mutating func open(_ entry: SmartEntry, placement: EntryPlacement) {
        let isShown = layout.pane(containing: entry.id) != nil || popup?.entry == entry.id
        let edge: MainAreaLayout.Edge
        switch isShown ? .lastUsed : placement {
        case .lastUsed:
            if popup?.entry == entry.id { expandPopup() } else { open(entry) }
            return
        case .fullArea:
            let focused = layout.focusedPane
            for leaf in layout.leaves where leaf.pane != focused { layout.close(leaf.pane) }
            layout.open(entry.id)
            return
        case .popup:
            openPopup(entry)
            return
        case .splitLeft: edge = .left
        case .splitRight: edge = .right
        case .splitTop: edge = .top
        case .splitBottom: edge = .bottom
        }
        layout.open(entry.id, at: layout.focusedPane.map { .split($0, edge) })
    }

    /// Opens an entry at an explicit location (a drop or a menu command). An entry already in
    /// another pane moves there; dropped on its own pane it is only focused.
    @discardableResult
    public mutating func open(_ entry: SmartEntry, at location: MainAreaLayout.Location?) -> MainAreaLayout.PaneID {
        if popup?.entry == entry.id { popup = nil }
        if let existing = layout.pane(containing: entry.id) {
            guard let location, existing != location.pane, layout.entry(in: location.pane) != nil else {
                layout.focus(existing)
                return existing
            }
            layout.close(existing)
        }
        return place(entry.id, at: location)
    }

    public mutating func navigate(in pane: MainAreaLayout.PaneID, offset: Int) {
        guard popup == nil else { return }
        _ = layout.navigate(in: pane, offset: offset)
    }

    private func launcher(for entry: String) -> String? {
        if entry == SmartEntry.chatLauncherID || entry.hasPrefix(ChatSessions.idPrefix) { return SmartEntry.chatLauncherID }
        if entry == SmartEntry.terminalLauncherID || TerminalSessions.isTerminalID(entry) { return SmartEntry.terminalLauncherID }
        return nil
    }

    private mutating func openRemembered(_ entry: String, kind: SmartEntry.Kind) -> MainAreaLayout.PaneID {
        let shared = launcher(for: entry)
        if memory.record(for: entry) == nil, let shared, let pane = layout.pane(containing: shared) {
            return layout.open(entry, at: .replace(pane))
        }
        for key in [entry, shared].compactMap({ $0 }) {
            if let location = memory.location(for: key, in: layout), let record = memory.record(for: key) {
                let pane = layout.open(entry, at: location)
                // Track a recreated slot while keeping the original positioning choice.
                memory.remember(key, pane: pane, fallback: record.fallback)
                if let shared, key == entry, memory.record(for: shared) == record {
                    memory.remember(shared, pane: pane, fallback: record.fallback)
                }
                return pane
            }
        }
        return layout.open(entry, at: DefaultLocation.location(for: kind, in: layout))
    }

    private mutating func place(_ entry: String, at location: MainAreaLayout.Location?) -> MainAreaLayout.PaneID {
        var fallback: LocationMemory.Fallback?
        switch location {
        case let .replace(pane)?:
            fallback = layout.entry(in: pane).map { .replaced(entry: $0) }
        case let .split(pane, edge)?:
            fallback = layout.entry(in: pane).map { .split(entry: $0, edge: edge) }
        case nil: break
        }
        let pane = layout.open(entry, at: location)
        if let launcher = launcher(for: entry) {
            if case .replace = location, let position = layout.root?.splitPosition(of: pane) {
                fallback = position
            }
            memory.remember(launcher, pane: pane, fallback: fallback)
        }
        memory.remember(entry, pane: pane, fallback: fallback)
        return pane
    }

    /// Closes a pane. Its entry keeps its memory, so it reopens at the fallback.
    public mutating func close(_ pane: MainAreaLayout.PaneID) { layout.close(pane) }

    /// Takes an entry out of the main area wherever it shows, as a pane or the popup (a
    /// sidebar close). Its memory is kept, so reopening it brings it back where it was.
    public mutating func remove(_ entry: String) {
        if popup?.entry == entry { popup = nil }
        layout.close(entry: entry)
    }

    /// Puts back the state from before a `remove`, given the state right after it: exactly
    /// (pane IDs, popup) if the split tree hasn't changed since, otherwise the entry reopens
    /// at its remembered location if it was showing.
    public mutating func restore(_ entry: SmartEntry, before: MainAreaState, after: MainAreaState) {
        if layout.root == after.layout.root, popup == nil {
            self = before
            return
        }
        let wasShown = before.layout.pane(containing: entry.id) != nil || before.popup?.entry == entry.id
        if wasShown { open(entry) }
    }

    /// An entry's file was renamed: its pane, popup and memory follow it to the new ID.
    public mutating func rename(entry old: String, to new: String) {
        guard old != new else { return }
        layout.rename(entry: old, to: new)
        memory.rename(entry: old, to: new)
        if popup?.entry == old { popup?.entry = new }
        popup?.layoutBefore?.rename(entry: old, to: new)
        popup?.layoutAfter?.rename(entry: old, to: new)
    }

    /// Drops every entry for which `isValid` is false from the layout (collapsing its split),
    /// pane histories and memory, and forgets fallbacks that name them.
    public mutating func prune(keeping isValid: (String) -> Bool) {
        if let popup, !isValid(popup.entry) { self.popup = nil }
        for leaf in layout.leaves where !isValid(leaf.entry) { layout.close(leaf.pane) }
        layout.pruneHistories(keeping: isValid)
        for (entry, record) in memory.records {
            if !isValid(entry) { memory.forget(entry); continue }
            switch record.fallback {
            case let .replaced(anchor)? where !isValid(anchor):
                memory.remember(entry, pane: record.pane, fallback: nil)
            default: break
            }
        }
    }
}

/// The main folder's `.pre/main-area.json`: the layout (with pane IDs and split proportions),
/// the location memory and the recently opened files, so a window returns as it was.
/// Paths are absolute.
public enum MainAreaStore {
    public static func fileURL(main: URL) -> URL {
        PreFolder.url(main: main).appending(path: "main-area.json", directoryHint: .notDirectory)
    }

    public static let currentVersion = 1

    public struct File: Equatable, Codable, Sendable {
        public var version = MainAreaStore.currentVersion
        public var state: MainAreaState
        /// Absolute paths of recently opened files, newest first.
        public var recentFiles: [String]
        /// Absolute paths of folders opened as entries, newest first. Absent in older files.
        public var recentFolders: [String]?
        /// Entries hidden from the sidebar with a left swipe or Hide. Absent in older files.
        public var hidden: [String]?
        /// Default-dynamic entries pinned to the persistent section, in pin order. Absent in older files.
        public var pinned: [String]?
        /// Default-persistent entries unpinned to the dynamic section. Absent in older files.
        public var unpinned: [String]?
        /// Custom user sort order for persistent entries. Absent when default order is kept.
        public var persistentOrder: [String]?

        public init(state: MainAreaState, recentFiles: [String], recentFolders: [String] = [], hidden: [String] = [],
                    pinned: [String] = [], unpinned: [String] = [], persistentOrder: [String] = []) {
            self.state = state
            self.recentFiles = recentFiles
            self.recentFolders = recentFolders.isEmpty ? nil : recentFolders
            self.hidden = hidden.isEmpty ? nil : hidden.sorted()
            self.pinned = pinned.isEmpty ? nil : pinned
            self.unpinned = unpinned.isEmpty ? nil : unpinned.sorted()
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
        file.recentFolders?.removeAll { !exists("folder:" + $0, fileManager: fileManager) }
        if file.recentFolders?.isEmpty == true { file.recentFolders = nil }
        file.hidden?.removeAll { !exists($0, fileManager: fileManager) }
        if file.hidden?.isEmpty == true { file.hidden = nil }
        file.pinned?.removeAll { !exists($0, fileManager: fileManager) }
        if file.pinned?.isEmpty == true { file.pinned = nil }
        file.unpinned?.removeAll { !exists($0, fileManager: fileManager) }
        if file.unpinned?.isEmpty == true { file.unpinned = nil }
        file.persistentOrder?.removeAll { !exists($0, fileManager: fileManager) }
        if file.persistentOrder?.isEmpty == true { file.persistentOrder = nil }
        return file
    }

    /// Writes nothing, and creates no `.pre/`, for an empty state that was never saved.
    public static func save(_ file: File, main: URL, keepOutOfGit: Bool = true) throws {
        let url = fileURL(main: main)
        if file.state.layout.isEmpty, file.recentFiles.isEmpty, file.recentFolders == nil, file.hidden == nil,
           file.pinned == nil, file.unpinned == nil, file.persistentOrder == nil,
           !FileManager.default.fileExists(atPath: url.path) { return }
        try PreFolder.prepare(main: main, keepOutOfGit: keepOutOfGit)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(file).write(to: url, options: .atomic)
    }
}
