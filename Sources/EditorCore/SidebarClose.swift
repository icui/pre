import Foundation

/// Closing an entry from the sidebar (a left swipe, or Close or Hide in its context menu),
/// and undoing that (DESIGN.md §2). Closing takes the entry out of the main area, then hides
/// a persistent entry or dismisses a non-persistent one. Only the latest close can be undone:
/// with ⌘Z, or with a right swipe immediately after (pointer unmoved on the held slot, or on
/// blank sidebar area).
public struct SidebarClose: Equatable, Sendable {
    public struct Record: Equatable, Sendable {
        public let entry: SmartEntry
        /// The row's position among the visible persistent rows, or among the recent rows.
        public let index: Int
        /// Where it was in the recently opened files, if it was one.
        let recentIndex: Int?
        let before: MainAreaState
        let after: MainAreaState
    }

    /// Entries left out of the sidebar. Opening one again (Go menu, input box) unhides it.
    public private(set) var hidden: Set<SmartEntry.ID>
    /// The close that ⌘Z undoes.
    public private(set) var last: Record?
    /// True straight after a swipe close until the pointer moves away or anything else happens:
    /// the closed row keeps its empty slot so an immediate right swipe can't land on a neighbor.
    public private(set) var holdsSlot = false
    /// True straight after a swipe close until another action (click, key, swipe, view change):
    /// a right swipe on the held slot or on blank sidebar area undoes the close.
    public private(set) var canSwipeUndo = false

    public init(hidden: Set<SmartEntry.ID> = []) { self.hidden = hidden }

    /// Closes `entry`, whose row is at `index` (see `Record.index`). A swipe holds the slot
    /// and opens the right-swipe undo window; a menu command doesn't.
    public mutating func close(_ entry: SmartEntry, index: Int, area: inout MainAreaState,
                               recents: inout RecentFiles, holdingSlot: Bool) {
        let before = area
        area.remove(entry.id)
        let recentIndex = entry.isPersistent ? nil : recents.index(of: entry.id)
        if recentIndex != nil {
            recents.remove(entry.id)
        } else {
            hidden.insert(entry.id)
        }
        last = Record(entry: entry, index: index, recentIndex: recentIndex, before: before, after: area)
        holdsSlot = holdingSlot
        canSwipeUndo = holdingSlot
    }

    /// Undoes the latest close: the row returns to its place and the main area as it was
    /// (exactly, if nothing changed there since). Returns what was undone, for the app to
    /// restore anything it removed itself (a reference folder) and present a popup.
    @discardableResult
    public mutating func undo(area: inout MainAreaState, recents: inout RecentFiles) -> Record? {
        guard let record = last else { return nil }
        last = nil
        holdsSlot = false
        canSwipeUndo = false
        hidden.remove(record.entry.id)
        if let index = record.recentIndex { recents.insert(record.entry, at: index) }
        area.restore(record.entry, before: record.before, after: record.after)
        return record
    }

    /// The pointer moved away: collapse the empty row slot, while still allowing a right swipe
    /// on blank sidebar area (and ⌘Z) until another action happens.
    public mutating func releaseSlot() { holdsSlot = false }

    /// The right-swipe undo window ends (another gesture, click, key or view change); ⌘Z can
    /// still undo while no text has focus.
    public mutating func endSwipeUndo() {
        holdsSlot = false
        canSwipeUndo = false
    }

    /// The entry is shown again some other way: it is no longer hidden, and undoing its
    /// close would have nothing to bring back.
    public mutating func unhide(_ id: SmartEntry.ID) {
        hidden.remove(id)
        if last?.entry.id == id {
            last = nil
            holdsSlot = false
            canSwipeUndo = false
        }
    }
}
