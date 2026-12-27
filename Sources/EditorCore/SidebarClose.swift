import Foundation

/// Closing an entry from the sidebar (a left swipe, or Close or Hide in its context menu),
/// and undoing that with ⌘Z (DESIGN.md §2). Closing takes the entry out of the main area,
/// then hides a persistent entry or dismisses a non-persistent one immediately.
public struct SidebarClose: Equatable, Sendable {
    public struct Record: Equatable, Sendable {
        public let entry: SmartEntry
        /// Where it was in the recently opened files, if it was one.
        let recentIndex: Int?
        let before: MainAreaState
        let after: MainAreaState
    }

    /// Entries left out of the sidebar. Opening one again (Go menu, input box) unhides it.
    public private(set) var hidden: Set<SmartEntry.ID>
    /// The latest close that ⌘Z undoes.
    public private(set) var last: Record?

    public init(hidden: Set<SmartEntry.ID> = []) { self.hidden = hidden }

    /// Closes `entry`, immediately removing its row from the sidebar and recording it for ⌘Z undo.
    public mutating func close(_ entry: SmartEntry, area: inout MainAreaState,
                               recents: inout RecentFiles) {
        let before = area
        area.remove(entry.id)
        let recentIndex = entry.isPersistent ? nil : recents.index(of: entry.id)
        if recentIndex != nil {
            recents.remove(entry.id)
        } else {
            hidden.insert(entry.id)
        }
        last = Record(entry: entry, recentIndex: recentIndex, before: before, after: area)
    }

    /// Undoes the latest close: the row returns to its place and the main area as it was
    /// (exactly, if nothing changed there since). Returns what was undone, for the app to
    /// restore anything it removed itself (a reference folder) and present a popup.
    @discardableResult
    public mutating func undo(area: inout MainAreaState, recents: inout RecentFiles,
                              preserving protected: Set<SmartEntry.ID> = []) -> Record? {
        guard let record = last else { return nil }
        last = nil
        hidden.remove(record.entry.id)
        if let index = record.recentIndex { recents.insert(record.entry, at: index, preserving: protected.union([record.entry.id])) }
        area.restore(record.entry, before: record.before, after: record.after)
        return record
    }

    /// Leaves the row out of the sidebar without closing anything (its switch in Settings › Sidebar).
    public mutating func hide(_ id: SmartEntry.ID) { hidden.insert(id) }

    /// The entry is shown again some other way: it is no longer hidden, and undoing its
    /// close would have nothing to bring back.
    public mutating func unhide(_ id: SmartEntry.ID) {
        hidden.remove(id)
        if last?.entry.id == id { last = nil }
    }

    /// Shows every hidden entry matching `shouldUnhide` again (Settings › Sidebar › Restore Default Entries),
    /// dropping a pending undo for any of them.
    public mutating func unhide(where shouldUnhide: (SmartEntry.ID) -> Bool) {
        hidden = hidden.filter { !shouldUnhide($0) }
        if let id = last?.entry.id, shouldUnhide(id), !hidden.contains(id) { last = nil }
    }

    /// Updates hidden IDs and any pending undo snapshot when a file or folder is renamed.
    public mutating func rename(entry old: SmartEntry.ID, to new: SmartEntry.ID, renamedEntry: SmartEntry? = nil) {
        guard old != new else { return }
        if hidden.remove(old) != nil { hidden.insert(new) }
        if let record = last {
            var before = record.before
            var after = record.after
            before.rename(entry: old, to: new)
            after.rename(entry: old, to: new)
            let updatedEntry = record.entry.id == old ? (renamedEntry ?? record.entry) : record.entry
            last = Record(entry: updatedEntry, recentIndex: record.recentIndex, before: before, after: after)
        }
    }

    /// Drops references to a permanently removed/trashed entry.
    public mutating func remove(_ id: SmartEntry.ID) {
        hidden.remove(id)
        if last?.entry.id == id { last = nil }
    }
}

/// What a committed left swipe on a sidebar row reveals instead of closing it straight
/// away: Save and Discard for an unsaved file, or one button confirming that a persistent
/// entry leaves the sidebar. Nil closes the row immediately (an ordinary recent file).
public enum SidebarSwipeActions: Equatable, Sendable {
    case saveOrDiscard
    /// One button with this title ("Hide", "Remove", "Unpin", "Terminate", or "Stop").
    case confirm(String)

    /// `isBusy`: a terminal command, chat turn or build task currently running. An idle terminal,
    /// an idle chat or an ad-hoc exited build closes without asking; a persistent configured
    /// workspace build and the Terminal and Chat entries (no session yet) ask Hide.
    /// `isKept`: the user pinned it (`SidebarPins.keeps`), so it can only be unpinned.
    public static func `for`(_ entry: SmartEntry, isUnsaved: Bool, isBusy: Bool = false, isKept: Bool = false) -> Self? {
        if isUnsaved { return .saveOrDiscard }
        if isKept { return .confirm("Unpin") }
        if entry.id == SmartEntry.terminalLauncherID || entry.id == SmartEntry.chatLauncherID { return .confirm("Hide") }
        if entry.kind == .terminal { return isBusy ? .confirm("Terminate") : nil }
        if entry.kind == .chat { return isBusy ? .confirm("Stop") : nil }
        if entry.kind == .build {
            if isBusy { return .confirm("Stop") }
            if SmartEntry.isConfiguredTaskID(entry.id), entry.isPersistent { return .confirm("Hide") }
            return nil
        }
        if entry.kind == .referenceFolder { return .confirm("Remove") }
        if entry.isPersistent { return .confirm("Hide") }
        return nil
    }
}
