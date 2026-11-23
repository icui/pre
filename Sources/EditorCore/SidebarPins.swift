import Foundation

/// User overrides that promote dynamic sidebar entries to persistent (pinned) or demote
/// default-persistent entries to dynamic (unpinned).
///
/// - Pinned entries sit in stable pin order at the end of the persistent section.
/// - Re-pinning a default-persistent entry clears its unpinned override so it returns to
///   its built-in persistent slot rather than moving to the end.
/// - Home is locked persistent while the window has no main folder.
public struct SidebarPins: Equatable, Sendable {
    /// Default-dynamic entry IDs explicitly pinned by the user, in pin order.
    public private(set) var pinned: [SmartEntry.ID]
    /// Default-persistent entry IDs explicitly unpinned by the user.
    public private(set) var unpinned: Set<SmartEntry.ID>

    public init(pinned: [SmartEntry.ID] = [], unpinned: Set<SmartEntry.ID> = []) {
        var seen: Set<SmartEntry.ID> = []
        var uniquePinned: [SmartEntry.ID] = []
        for id in pinned where !unpinned.contains(id) && seen.insert(id).inserted {
            uniquePinned.append(id)
        }
        self.pinned = uniquePinned
        self.unpinned = unpinned
    }

    public var isEmpty: Bool { pinned.isEmpty && unpinned.isEmpty }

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

    public mutating func pin(_ id: SmartEntry.ID, defaultPersistent: Bool) {
        unpinned.remove(id)
        if !defaultPersistent, !pinned.contains(id) {
            pinned.append(id)
        }
    }

    public mutating func unpin(_ id: SmartEntry.ID, defaultPersistent: Bool) {
        pinned.removeAll { $0 == id }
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

    /// Migrates pin state when a file or folder is renamed, keeping its pinned slot.
    public mutating func rename(entry old: SmartEntry.ID, to new: SmartEntry.ID) {
        guard old != new else { return }
        if let index = pinned.firstIndex(of: old) {
            pinned[index] = new
            var seen: Set<SmartEntry.ID> = []
            pinned.removeAll { !seen.insert($0).inserted }
        }
        if unpinned.remove(old) != nil {
            unpinned.insert(new)
        }
    }

    /// Drops any pin override for an entry that was deleted or removed.
    public mutating func remove(_ id: SmartEntry.ID) {
        pinned.removeAll { $0 == id }
        unpinned.remove(id)
    }

    /// Drops overrides whose entry is no longer valid (for example, missing files on disk).
    public mutating func prune(keeping isValid: (SmartEntry.ID) -> Bool) {
        pinned.removeAll { !isValid($0) }
        unpinned = unpinned.filter(isValid)
    }

    /// Applies pin/unpin overrides to raw sidebar entries:
    /// 1. Default-persistent entries that remain persistent (in original order).
    /// 2. User-pinned default-dynamic entries (in stable `pinned` order).
    /// 3. Remaining dynamic entries (including unpinned default-persistent entries, in original order).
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
        return defaultPersistent + orderedPinned + dynamic
    }
}
