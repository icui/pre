import Foundation

/// The ordered contents of one window's sidebar: persistent entries first in a stable
/// order, then non-persistent entries in the order the ranking supplies.
public struct SidebarList: Sendable, Equatable {
    public private(set) var persistent: [SmartEntry]
    public private(set) var recent: [SmartEntry]
    public private(set) var hiddenIDs: Set<SmartEntry.ID> = []

    /// The row of an entry just closed from the sidebar, kept in place (drawn empty) while a
    /// right swipe can still undo the close, so that swipe can't land on a neighbor.
    public private(set) var slotID: SmartEntry.ID?

    public init(entries: [SmartEntry]) {
        persistent = entries.filter(\.isPersistent)
        recent = entries.filter { !$0.isPersistent }
    }

    /// The rows left after sidebar closes: `hidden` entries are left out, and the slot of the
    /// latest close (if `close` still holds it) stays where its row was.
    public init(entries: [SmartEntry], close: SidebarClose) {
        self.init(entries: entries)
        let slot = close.holdsSlot ? close.last : nil
        for id in close.hidden where id != slot?.entry.id { hide(id) }
        guard let slot else { return }
        slotID = slot.entry.id
        if entry(id: slot.entry.id) != nil { return }
        if slot.entry.isPersistent {
            // Hidden rows keep their slots in `persistent`, so count only visible ones.
            var visible = 0
            var position = persistent.count
            for (offset, entry) in persistent.enumerated() where !hiddenIDs.contains(entry.id) {
                if visible == slot.index { position = offset; break }
                visible += 1
            }
            persistent.insert(slot.entry, at: position)
        } else {
            recent.insert(slot.entry, at: min(slot.index, recent.count))
        }
    }

    public var visiblePersistent: [SmartEntry] { persistent.filter { !hiddenIDs.contains($0.id) } }

    /// Every visible row, top to bottom.
    public var visibleEntries: [SmartEntry] { visiblePersistent + recent }

    public func entry(id: SmartEntry.ID) -> SmartEntry? {
        persistent.first { $0.id == id } ?? recent.first { $0.id == id }
    }

    /// Hiding keeps a persistent entry's slot so it returns to the same place.
    public mutating func hide(_ id: SmartEntry.ID) {
        if persistent.contains(where: { $0.id == id }) {
            hiddenIDs.insert(id)
        } else {
            recent.removeAll { $0.id == id }
        }
    }

    public mutating func unhide(_ id: SmartEntry.ID) {
        hiddenIDs.remove(id)
    }

    /// Replaces the non-persistent rows. Persistent rows never move.
    public mutating func setRecent(_ entries: [SmartEntry]) {
        recent = entries.filter { !$0.isPersistent }
    }
}
