import Foundation

/// User overrides that promote dynamic sidebar entries to persistent (pinned), demote
/// default-persistent entries to dynamic (unpinned), and record custom persistent sort order.
///
/// - Pinned entries sit in stable pin order at the end of the persistent section until sorted.
/// - Re-pinning a default-persistent entry clears its unpinned override; when no manual sort
///   order exists it returns to its built-in persistent slot, otherwise it appends to the order.
/// - Home is locked persistent while the window has no main folder.
public struct SidebarPins: Equatable, Sendable {
    /// Default-dynamic entry IDs explicitly pinned by the user, in pin order.
    public private(set) var pinned: [SmartEntry.ID]
    /// Default-persistent entry IDs explicitly unpinned by the user.
    public private(set) var unpinned: Set<SmartEntry.ID>
    /// User-sorted persistent entry IDs. Empty until the user drags or moves a persistent item.
    public private(set) var order: [SmartEntry.ID]

    public init(pinned: [SmartEntry.ID] = [], unpinned: Set<SmartEntry.ID> = [], order: [SmartEntry.ID] = []) {
        var seenPinned: Set<SmartEntry.ID> = []
        var uniquePinned: [SmartEntry.ID] = []
        for id in pinned where !unpinned.contains(id) && seenPinned.insert(id).inserted {
            uniquePinned.append(id)
        }
        var seenOrder: Set<SmartEntry.ID> = []
        var uniqueOrder: [SmartEntry.ID] = []
        for id in order where !unpinned.contains(id) && seenOrder.insert(id).inserted {
            uniqueOrder.append(id)
        }
        self.pinned = uniquePinned
        self.unpinned = unpinned
        self.order = uniqueOrder
    }

    public var isEmpty: Bool { pinned.isEmpty && unpinned.isEmpty && order.isEmpty }

    /// Whether `entry` can be pinned or unpinned. Home stays persistent while no folder is open.
    public static func canToggle(_ entry: SmartEntry, hasMainFolder: Bool) -> Bool {
        !(entry.kind == .home && !hasMainFolder)
    }

    /// Effective persistence for a raw (un-overridden) entry.
    public func isPersistent(_ rawEntry: SmartEntry, hasMainFolder: Bool) -> Bool {
        if !Self.canToggle(rawEntry, hasMainFolder: hasMainFolder) {
            return rawEntry.isPersistent
        }
        if rawEntry.isPersistent {
            return !unpinned.contains(rawEntry.id)
        }
        return pinned.contains(rawEntry.id)
    }

    /// Whether `entry` stays until it is unpinned, with no Close or Hide: the user pinned it, and
    /// closing it wouldn't end anything. `isLive`: an active chat or an open terminal.
    public func keeps(_ entry: SmartEntry, isLive: Bool, hasMainFolder: Bool) -> Bool {
        guard pinned.contains(entry.id), !isLive, Self.canToggle(entry, hasMainFolder: hasMainFolder) else { return false }
        return entry.kind != .build && entry.kind != .mainFolder && entry.kind != .referenceFolder
    }

    public mutating func pin(_ id: SmartEntry.ID, defaultPersistent: Bool) {
        unpinned.remove(id)
        if !defaultPersistent, !pinned.contains(id) {
            pinned.append(id)
        }
        if !order.isEmpty, !order.contains(id) {
            order.append(id)
        }
    }

    public mutating func unpin(_ id: SmartEntry.ID, defaultPersistent: Bool) {
        pinned.removeAll { $0 == id }
        order.removeAll { $0 == id }
        if defaultPersistent {
            unpinned.insert(id)
        }
    }

    public mutating func toggle(_ id: SmartEntry.ID, defaultPersistent: Bool) {
        let currentlyPersistent = defaultPersistent ? !unpinned.contains(id) : pinned.contains(id)
        if currentlyPersistent {
            unpin(id, defaultPersistent: defaultPersistent)
        } else {
            pin(id, defaultPersistent: defaultPersistent)
        }
    }

    /// Reorders `draggedID` within `currentPersistentIDs` so it sits immediately before `targetID`
    /// (or at the end of `currentPersistentIDs` when `targetID` is `nil`). Hidden persistent IDs
    /// present in `currentPersistentIDs` keep their relative slots. Returns `true` when the
    /// persistent order changed.
    @discardableResult
    public mutating func reorderPersistent(
        _ draggedID: SmartEntry.ID,
        before targetID: SmartEntry.ID?,
        in currentPersistentIDs: [SmartEntry.ID]
    ) -> Bool {
        guard draggedID != targetID, currentPersistentIDs.contains(draggedID) else { return false }
        if let targetID, !currentPersistentIDs.contains(targetID) { return false }

        var working: [SmartEntry.ID] = []
        var seen: Set<SmartEntry.ID> = []
        for id in order where seen.insert(id).inserted {
            working.append(id)
        }
        for id in currentPersistentIDs where seen.insert(id).inserted {
            working.append(id)
        }

        guard let fromIndex = working.firstIndex(of: draggedID) else { return false }
        working.remove(at: fromIndex)

        let insertIndex: Int
        if let targetID, let targetIndex = working.firstIndex(of: targetID) {
            insertIndex = targetIndex
        } else if let lastPeer = currentPersistentIDs.last(where: { $0 != draggedID }),
                  let peerIndex = working.firstIndex(of: lastPeer) {
            insertIndex = peerIndex + 1
        } else {
            insertIndex = working.endIndex
        }
        working.insert(draggedID, at: insertIndex)

        let currentSet = Set(currentPersistentIDs)
        let afterCurrent = working.filter { currentSet.contains($0) }
        guard afterCurrent != currentPersistentIDs else { return false }

        order = working
        return true
    }

    /// Restores a previously removed persistent entry (for example, an undone reference removal)
    /// into its former custom sort slot when a custom order is active.
    public mutating func restoreOrderPosition(_ id: SmartEntry.ID, at index: Int) {
        guard !order.isEmpty, !unpinned.contains(id) else { return }
        order.removeAll { $0 == id }
        let clamped = min(max(index, 0), order.count)
        order.insert(id, at: clamped)
    }

    /// Migrates pin and sort state when a file or folder is renamed, keeping its slot.
    public mutating func rename(entry old: SmartEntry.ID, to new: SmartEntry.ID) {
        guard old != new else { return }
        if let index = pinned.firstIndex(of: old) {
            pinned[index] = new
            var seen: Set<SmartEntry.ID> = []
            pinned.removeAll { !seen.insert($0).inserted }
        }
        if let index = order.firstIndex(of: old) {
            order[index] = new
            var seen: Set<SmartEntry.ID> = []
            order.removeAll { !seen.insert($0).inserted }
        }
        if unpinned.remove(old) != nil {
            unpinned.insert(new)
        }
    }

    /// Go › Restore Default Entries: built-in persistent entries the user unpinned become
    /// persistent again and the persistent section returns to its default order. Entries the
    /// user pinned stay pinned, after the built-in ones in pin order.
    public mutating func resetToDefaults() {
        unpinned = []
        order = []
    }

    /// Drops any pin or sort override for an entry that was deleted or removed.
    public mutating func remove(_ id: SmartEntry.ID) {
        pinned.removeAll { $0 == id }
        order.removeAll { $0 == id }
        unpinned.remove(id)
    }

    /// Drops overrides whose entry is no longer valid (for example, missing files on disk).
    public mutating func prune(keeping isValid: (SmartEntry.ID) -> Bool) {
        pinned.removeAll { !isValid($0) }
        order.removeAll { !isValid($0) }
        unpinned = unpinned.filter(isValid)
    }

    /// Applies pin/unpin and sort overrides to raw sidebar entries:
    /// - Persistent entries in custom `order` (if set), followed by any newly persistent entries
    ///   in default order (`defaultPersistent` then `pinned`).
    /// - Dynamic entries (including unpinned default-persistent entries) in original order.
    public func apply(to entries: [SmartEntry]) -> [SmartEntry] {
        let hasMainFolder = entries.contains { $0.kind == .mainFolder }
        var defaultPersistent: [SmartEntry] = []
        var pinnedDynamicByID: [SmartEntry.ID: SmartEntry] = [:]
        var dynamic: [SmartEntry] = []

        for entry in entries {
            let effectivePersistent = isPersistent(entry, hasMainFolder: hasMainFolder)
            var adjusted = entry
            adjusted.isPersistent = effectivePersistent
            if effectivePersistent {
                if entry.isPersistent {
                    defaultPersistent.append(adjusted)
                } else {
                    pinnedDynamicByID[entry.id] = adjusted
                }
            } else {
                dynamic.append(adjusted)
            }
        }

        let orderedPinned = pinned.compactMap { pinnedDynamicByID[$0] }
        let defaultOrderedPersistent = defaultPersistent + orderedPinned
        if order.isEmpty {
            return defaultOrderedPersistent + dynamic
        }

        var persistentByID: [SmartEntry.ID: SmartEntry] = [:]
        for entry in defaultOrderedPersistent {
            persistentByID[entry.id] = entry
        }
        var orderedPersistent: [SmartEntry] = []
        var placed: Set<SmartEntry.ID> = []
        for id in order {
            if let entry = persistentByID[id], placed.insert(id).inserted {
                orderedPersistent.append(entry)
            }
        }
        for entry in defaultOrderedPersistent where placed.insert(entry.id).inserted {
            orderedPersistent.append(entry)
        }
        return orderedPersistent + dynamic
    }
}

/// Geometry helper that maps a vertical drag pointer position over the sidebar's persistent rows
/// to an insertion slot and indicator line Y coordinate (top-left window coordinates).
public enum SidebarReorderTarget {
    public struct Row: Equatable, Sendable {
        public let id: SmartEntry.ID
        public let minY: Double
        public let maxY: Double

        public init(id: SmartEntry.ID, minY: Double, maxY: Double) {
            self.id = id
            self.minY = minY
            self.maxY = maxY
        }

        public var midY: Double { (minY + maxY) / 2 }
    }

    public struct Slot: Equatable, Sendable {
        /// Insert before this visible persistent entry ID, or at the end when `nil`.
        public let beforeID: SmartEntry.ID?
        /// Window-space Y coordinate for the horizontal insertion indicator line.
        public let lineY: Double

        public init(beforeID: SmartEntry.ID?, lineY: Double) {
            self.beforeID = beforeID
            self.lineY = lineY
        }
    }

    /// Vertical padding from a row's content box to the outer edge of its 32 pt selection pill.
    public static let rowPillVerticalPad: Double = 6
    /// Extra reach above the first row and below the last row (when no dynamic section follows).
    public static let edgeReach: Double = 14

    /// Computes the drop slot when dragging `draggedID` over visible persistent `rows` (sorted
    /// top to bottom). Returns `nil` when no persistent rows are visible, when the
    /// pointer is outside the persistent drop zone (e.g., past `separatorY` into the dynamic
    /// section), or when dropping would leave `draggedID` in its current position.
    public static func resolve(
        draggedID: SmartEntry.ID,
        rows: [Row],
        pointerY: Double,
        separatorY: Double? = nil
    ) -> Slot? {
        guard let first = rows.first, let last = rows.last else { return nil }
        let topBound = first.minY - edgeReach
        let bottomBound = separatorY ?? (last.maxY + edgeReach)
        guard pointerY >= topBound, pointerY <= bottomBound else { return nil }

        var slotIndex = rows.count
        for (index, row) in rows.enumerated() where pointerY < row.midY {
            slotIndex = index
            break
        }

        if let dragIndex = rows.firstIndex(where: { $0.id == draggedID }),
           slotIndex == dragIndex || slotIndex == dragIndex + 1 {
            return nil
        }

        let lineY: Double
        let beforeID: SmartEntry.ID?
        if slotIndex == 0 {
            lineY = first.minY - rowPillVerticalPad
            beforeID = first.id
        } else if slotIndex == rows.count {
            lineY = last.maxY + rowPillVerticalPad
            beforeID = nil
        } else {
            lineY = (rows[slotIndex - 1].maxY + rows[slotIndex].minY) / 2
            beforeID = rows[slotIndex].id
        }
        return Slot(beforeID: beforeID, lineY: lineY)
    }
}
