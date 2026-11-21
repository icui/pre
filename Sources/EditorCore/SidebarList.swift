import Foundation

/// The ordered contents of one window's sidebar: persistent entries first in a stable
/// order, then non-persistent entries in the order the ranking supplies.
public struct SidebarList: Sendable, Equatable {
    public private(set) var persistent: [SmartEntry]
    public private(set) var recent: [SmartEntry]
    public private(set) var hiddenIDs: Set<SmartEntry.ID> = []

    public init(entries: [SmartEntry]) {
        persistent = entries.filter(\.isPersistent)
        recent = entries.filter { !$0.isPersistent }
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
