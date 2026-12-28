import Foundation

/// The main area as a split tree. Each leaf is a pane holding one smart entry, and one leaf
/// has focus. An entry has at most one pane ("one place at a time", DESIGN.md §2).
public struct MainAreaLayout: Equatable, Sendable, Codable {
    public typealias PaneID = Int

    public enum Edge: String, Equatable, Sendable, Codable {
        case top, left, right, bottom

        public var axis: Axis {
            switch self {
            case .left, .right: .horizontal
            case .top, .bottom: .vertical
            }
        }

        public var isLeading: Bool { self == .left || self == .top }
    }
    public enum Axis: String, Equatable, Sendable, Codable {
        /// Children sit side by side.
        case horizontal
        /// Children are stacked.
        case vertical
    }

    /// Where an entry opens.
    public enum Location: Equatable, Sendable {
        /// Takes over an existing pane.
        case replace(PaneID)
        /// Opens in a new pane on the given side of an existing pane.
        case split(PaneID, Edge)
    }

    public indirect enum Node: Equatable, Sendable, Codable {
        case leaf(PaneID, entry: String?)
        /// `first` is the leading (left or top) child.
        case split(Axis, first: Node, second: Node)

        /// All panes in the split tree, including blank slots, depth first, leading child first.
        public var slots: [(pane: PaneID, entry: String?)] {
            switch self {
            case let .leaf(pane, entry): [(pane, entry)]
            case let .split(_, first, second): first.slots + second.slots
            }
        }

        /// Occupied leaves, depth first, leading child first.
        public var leaves: [(pane: PaneID, entry: String)] {
            slots.compactMap { slot in slot.entry.map { (slot.pane, $0) } }
        }
    }

    public private(set) var root: Node?
    public private(set) var focusedPane: PaneID?
    private var nextPaneID: PaneID = 1

    private struct History: Codable, Equatable, Sendable {
        var back: [String] = []
        var forward: [String] = []
    }
    private var histories: [PaneID: History] = [:]
    // Persisted split proportions keyed by `Divider.ID.key` ("first:second").
    private var fractions: [String: Double] = [:]
    /// Occupied panes ordered from least recently used to most recently used.
    private var recency: [PaneID] = []
    /// Blank slots ordered from oldest emptied to most recently emptied.
    private var blankOrder: [PaneID] = []
    /// Panes opened automatically (e.g. from the sidebar, Projects, or Next Unread) that haven't
    /// been interacted with yet and should be replaced first on the next open. Transient: not persisted.
    private var provisionalPanes: Set<PaneID> = []

    private enum CodingKeys: String, CodingKey {
        case root, focusedPane, nextPaneID, histories, fractions, recency, blankOrder
    }

    public func destinations(in pane: PaneID, forward: Bool) -> [String] {
        guard let history = histories[pane] else { return [] }
        return (forward ? history.forward : history.back).reversed()
    }

    mutating func navigate(in pane: PaneID, offset: Int) -> String? {
        guard offset != 0, var history = histories[pane], var current = entry(in: pane),
              let root else { return nil }
        let forward = offset > 0
        let stack = forward ? \History.forward : \History.back
        let opposite = forward ? \History.back : \History.forward
        guard offset.magnitude <= history[keyPath: stack].count else { return nil }
        let target = history[keyPath: stack][history[keyPath: stack].count - abs(offset)]
        guard self.pane(containing: target) == nil else { return nil }
        for _ in 0..<abs(offset) {
            history[keyPath: opposite].append(current)
            current = history[keyPath: stack].removeLast()
        }
        histories[pane] = history
        self.root = Self.replacing(root, pane: pane, entry: current)
        focusedPane = pane
        touch(pane)
        return current
    }

    public init() {}

    public var isEmpty: Bool { root == nil }
    public var slots: [(pane: PaneID, entry: String?)] { root?.slots ?? [] }
    public var leaves: [(pane: PaneID, entry: String)] { root?.leaves ?? [] }

    /// Saved custom split proportions for live dividers in `root`.
    public var splitFractions: [SplitGeometry.Divider.ID: Double] {
        guard let live = root?.dividerIDs else { return [:] }
        var result: [SplitGeometry.Divider.ID: Double] = [:]
        for (key, value) in fractions {
            guard let id = SplitGeometry.Divider.ID(key: key), live.contains(id), value.isFinite else { continue }
            result[id] = min(max(value, 0), 1)
        }
        return result
    }

    public var splitFractionsCGFloat: [SplitGeometry.Divider.ID: CGFloat] {
        splitFractions.mapValues { CGFloat($0) }
    }

    public func splitFraction(for divider: SplitGeometry.Divider.ID) -> Double? {
        splitFractions[divider]
    }

    /// Sets the leading proportion (0...1) for a live split divider.
    public mutating func setSplitFraction(_ fraction: Double, for divider: SplitGeometry.Divider.ID) {
        guard let root, root.dividerIDs.contains(divider), fraction.isFinite else { return }
        let clamped = min(max(fraction, 0), 1)
        var map = fractions
        map[divider.key] = clamped
        fractions = map
    }

    /// Resets a divider back to the default 50/50 split.
    public mutating func resetSplitFraction(for divider: SplitGeometry.Divider.ID) {
        fractions[divider.key] = nil
    }

    /// Resets every divider back to the default 50/50 split.
    public mutating func resetAllSplitFractions() {
        fractions.removeAll()
    }

    /// Drops any history references to entries that fail `isValid`.
    public mutating func pruneHistories(keeping isValid: (String) -> Bool) {
        var current = histories
        for (pane, var history) in current {
            history.back.removeAll { !isValid($0) }
            history.forward.removeAll { !isValid($0) }
            if history.back.isEmpty && history.forward.isEmpty {
                current.removeValue(forKey: pane)
            } else {
                current[pane] = history
            }
        }
        histories = current
    }

    /// The first pane, depth first: the one next to the sidebar.
    public var leadingPane: PaneID? { slots.first?.pane }

    public func contains(pane: PaneID) -> Bool {
        slots.contains { $0.pane == pane }
    }

    public func isBlank(_ pane: PaneID) -> Bool {
        slots.first { $0.pane == pane }.map { $0.entry == nil } ?? false
    }

    /// True when `pane` was opened automatically in a multi-pane layout and hasn't been interacted
    /// with yet, so the next automatic open replaces it before older panes.
    public func isProvisional(_ pane: PaneID) -> Bool {
        leaves.count > 1 && provisionalPanes.contains(pane)
    }

    /// Marks a provisional pane as kept (most recently used) after the user interacts with it.
    public mutating func commitProvisional(_ pane: PaneID) {
        guard provisionalPanes.remove(pane) != nil, entry(in: pane) != nil else { return }
        touch(pane)
    }

    public func pane(containing entry: String) -> PaneID? {
        leaves.first { $0.entry == entry }?.pane
    }

    public func entry(in pane: PaneID) -> String? {
        slots.first { $0.pane == pane }?.entry
    }

    public var focusedEntry: String? { focusedPane.flatMap(entry(in:)) }

    /// The same pane now shows the entry under a new ID (its file was renamed).
    public mutating func rename(entry old: String, to new: String) {
        func renamed(_ node: Node) -> Node {
            switch node {
            case let .leaf(pane, entry): .leaf(pane, entry: entry == old ? new : entry)
            case let .split(axis, first, second): .split(axis, first: renamed(first), second: renamed(second))
            }
        }
        root = root.map(renamed)
        histories = histories.mapValues { history in
            History(back: history.back.map { $0 == old ? new : $0 },
                    forward: history.forward.map { $0 == old ? new : $0 })
        }
    }

    public mutating func focus(_ pane: PaneID) {
        guard contains(pane: pane) else { return }
        focusedPane = pane
        if entry(in: pane) != nil, !provisionalPanes.contains(pane) { touch(pane) }
    }

    /// The blank slot or provisional pane (other than `sourcePane`) an automatic open can fill
    /// without displacing a permanent pane, or `nil` when every other slot is permanent.
    public func availableSlot(excluding sourcePane: PaneID? = nil) -> PaneID? {
        if let focusedPane, focusedPane != sourcePane, isBlank(focusedPane) {
            return focusedPane
        }
        if let blank = blankOrder.last(where: { $0 != sourcePane && isBlank($0) })
            ?? slots.first(where: { $0.pane != sourcePane && $0.entry == nil })?.pane {
            return blank
        }
        let occupied = leaves.map(\.pane)
        if let focusedPane, focusedPane != sourcePane, isProvisional(focusedPane), occupied.contains(focusedPane) {
            return focusedPane
        }
        return occupied.first { $0 != sourcePane && isProvisional($0) }
    }

    /// Opens `entry` and focuses its pane, which is returned. An entry that already has a pane
    /// is only focused (and committed if it was provisional). With no location, uses the
    /// fixed-layout rule: fills the focused blank slot, else the most recently emptied blank slot,
    /// else replaces a provisional pane, else replaces the least recently used occupied pane
    /// (keeping its Back/Forward history). Explicit locations replace or split the named slot.
    /// When `provisional` is true in a multi-pane layout, the pane stays replaceable until the
    /// user interacts with it.
    @discardableResult
    public mutating func open(_ entry: String, at location: Location? = nil, provisional: Bool = false) -> PaneID {
        if let existing = pane(containing: entry) {
            focusedPane = existing
            touch(existing)
            return existing
        }
        guard let root else {
            return createRoot(entry)
        }
        if case let .split(pane, edge)? = location, contains(pane: pane) {
            let id = allocate()
            self.root = Self.splitting(root, pane: pane, edge: edge, newLeaf: .leaf(id, entry: entry))
            focusedPane = id
            touch(id)
            return id
        }
        let target: PaneID
        switch location {
        case let .replace(pane)? where contains(pane: pane):
            target = pane
        default:
            target = fixedTarget()
        }
        if let previous = self.entry(in: target) {
            var history = histories[target] ?? History()
            history.back.append(previous)
            history.forward.removeAll()
            histories[target] = history
        }
        self.root = Self.replacing(root, pane: target, entry: entry)
        focusedPane = target
        if provisional && leaves.count > 1 {
            blankOrder.removeAll { $0 == target }
            recency.removeAll { $0 == target }
            provisionalPanes.insert(target)
        } else {
            touch(target)
        }
        return target
    }

    private func fixedTarget() -> PaneID {
        if let slot = availableSlot() {
            return slot
        }
        let occupied = leaves.map(\.pane)
        let candidates = occupied.count > 1 ? occupied.filter { $0 != focusedPane } : occupied
        return candidates.min { a, b in
            let ia = recency.firstIndex(of: a) ?? -1
            let ib = recency.firstIndex(of: b) ?? -1
            return ia < ib
        } ?? focusedPane ?? leadingPane!
    }

    /// Splits `pane` (or the focused pane) on `edge` with a new blank slot and focuses it.
    /// When `splitRoot` is true, wraps the entire layout root so the new blank slot spans the full window.
    @discardableResult
    public mutating func splitBlank(from pane: PaneID? = nil, edge: Edge, splitRoot: Bool = false) -> PaneID {
        guard let root else {
            let first = allocate()
            let second = allocate()
            let firstLeaf = Node.leaf(first, entry: nil)
            let secondLeaf = Node.leaf(second, entry: nil)
            self.root = edge.isLeading
                ? .split(edge.axis, first: secondLeaf, second: firstLeaf)
                : .split(edge.axis, first: firstLeaf, second: secondLeaf)
            blankOrder = [first, second]
            focusedPane = second
            return second
        }
        let id = allocate()
        if splitRoot {
            let newLeaf = Node.leaf(id, entry: nil)
            self.root = edge.isLeading
                ? .split(edge.axis, first: newLeaf, second: root)
                : .split(edge.axis, first: root, second: newLeaf)
        } else {
            let target = pane.flatMap { contains(pane: $0) ? $0 : nil } ?? focusedPane ?? leadingPane!
            self.root = Self.splitting(root, pane: target, edge: edge, newLeaf: .leaf(id, entry: nil))
        }
        blankOrder.append(id)
        focusedPane = id
        return id
    }

    /// The side and neighboring pane to use when reopening this pane after a close.
    public func reopeningLocation(for pane: PaneID) -> Location? {
        func location(in node: Node) -> Location? {
            guard case let .split(axis, first, second) = node else { return nil }
            if case let .leaf(id, _) = first, id == pane, let neighbor = second.slots.first {
                return .split(neighbor.pane, axis == .horizontal ? .left : .top)
            }
            if case let .leaf(id, _) = second, id == pane, let neighbor = first.slots.first {
                return .split(neighbor.pane, axis == .horizontal ? .right : .bottom)
            }
            return location(in: first) ?? location(in: second)
        }
        return root.flatMap(location(in:))
    }

    /// Swaps the entries (and pane histories) of two slots without changing the split tree,
    /// focusing `second` (the destination slot of a drag-swap).
    public mutating func swap(_ first: PaneID, _ second: PaneID) {
        guard first != second, contains(pane: first), contains(pane: second), let root else { return }
        let firstEntry = entry(in: first)
        let secondEntry = entry(in: second)
        var updated = Self.replacing(root, pane: first, entry: secondEntry)
        updated = Self.replacing(updated, pane: second, entry: firstEntry)
        self.root = updated

        let firstHistory = histories[first]
        let secondHistory = histories[second]
        histories[first] = secondHistory
        histories[second] = firstHistory

        blankOrder.removeAll { $0 == first || $0 == second }
        if secondEntry == nil { blankOrder.append(first) }
        if firstEntry == nil { blankOrder.append(second) }

        focusedPane = second
        if firstEntry != nil { touch(second) }
        if secondEntry != nil { touch(first) }
        if firstEntry != nil { touch(second) }
    }

    /// Empties an occupied pane into a blank slot without changing the split tree.
    public mutating func empty(_ pane: PaneID) {
        guard let root, entry(in: pane) != nil else { return }
        histories[pane] = nil
        recency.removeAll { $0 == pane }
        provisionalPanes.remove(pane)
        blankOrder.removeAll { $0 == pane }
        blankOrder.append(pane)
        self.root = Self.replacing(root, pane: pane, entry: nil)
        if leaves.count <= 1 { provisionalPanes.removeAll() }
    }

    /// Closes a pane: closing an occupied pane leaves a blank slot; closing an already-blank
    /// slot removes it when other slots remain.
    public mutating func close(_ pane: PaneID) {
        if entry(in: pane) != nil {
            empty(pane)
        } else if isBlank(pane), slots.count > 1 {
            removeSlot(pane)
        }
    }

    /// Removes a slot from the split tree; its sibling takes the parent split's place while
    /// surviving ancestor splits keep their saved proportions. Focus moves to the sibling's
    /// leading pane if the removed pane had it.
    public mutating func removeSlot(_ pane: PaneID) {
        guard let root, contains(pane: pane) else { return }
        histories[pane] = nil
        recency.removeAll { $0 == pane }
        provisionalPanes.remove(pane)
        blankOrder.removeAll { $0 == pane }
        let wasFocused = focusedPane == pane
        var neighbor: PaneID?
        var survivingFractions: [String: Double] = [:]
        self.root = Self.removing(root, pane: pane, neighbor: &neighbor,
                                  existingFractions: fractions,
                                  survivingFractions: &survivingFractions)
        fractions = survivingFractions
        if wasFocused || focusedPane == nil {
            focusedPane = neighbor
        }
        if leaves.count <= 1 { provisionalPanes.removeAll() }
    }

    /// Closes the pane holding `entry`, if any.
    public mutating func close(entry: String) {
        if let pane = pane(containing: entry) { close(pane) }
    }

    // MARK: - Tree edits

    private mutating func touch(_ pane: PaneID) {
        provisionalPanes.remove(pane)
        recency.removeAll { $0 == pane }
        recency.append(pane)
        blankOrder.removeAll { $0 == pane }
    }

    private mutating func createRoot(_ entry: String) -> PaneID {
        let id = allocate()
        root = .leaf(id, entry: entry)
        focusedPane = id
        touch(id)
        return id
    }

    private mutating func allocate() -> PaneID {
        defer { nextPaneID += 1 }
        return nextPaneID
    }

    private static func replacing(_ node: Node, pane: PaneID, entry: String?) -> Node {
        switch node {
        case let .leaf(id, _): id == pane ? .leaf(id, entry: entry) : node
        case let .split(axis, first, second):
            .split(axis, first: replacing(first, pane: pane, entry: entry),
                   second: replacing(second, pane: pane, entry: entry))
        }
    }

    private static func splitting(_ node: Node, pane: PaneID, edge: Edge, newLeaf: Node) -> Node {
        switch node {
        case let .leaf(id, _):
            guard id == pane else { return node }
            let axis: Axis = (edge == .left || edge == .right) ? .horizontal : .vertical
            let newFirst = edge == .left || edge == .top
            return .split(axis, first: newFirst ? newLeaf : node, second: newFirst ? node : newLeaf)
        case let .split(axis, first, second):
            return .split(axis, first: splitting(first, pane: pane, edge: edge, newLeaf: newLeaf),
                          second: splitting(second, pane: pane, edge: edge, newLeaf: newLeaf))
        }
    }

    private static func removing(_ node: Node, pane: PaneID, neighbor: inout PaneID?,
                                 existingFractions: [String: Double],
                                 survivingFractions: inout [String: Double]) -> Node? {
        switch node {
        case let .leaf(id, _): return id == pane ? nil : node
        case let .split(axis, first, second):
            let oldKey = SplitGeometry.Divider.ID(first: first.oldestPane, second: second.oldestPane).key
            let a = removing(first, pane: pane, neighbor: &neighbor,
                             existingFractions: existingFractions,
                             survivingFractions: &survivingFractions)
            let b = removing(second, pane: pane, neighbor: &neighbor,
                             existingFractions: existingFractions,
                             survivingFractions: &survivingFractions)
            switch (a, b) {
            case let (a?, b?):
                if let saved = existingFractions[oldKey] {
                    let newKey = SplitGeometry.Divider.ID(first: a.oldestPane, second: b.oldestPane).key
                    survivingFractions[newKey] = saved
                }
                return .split(axis, first: a, second: b)
            case let (a?, nil):
                neighbor = a.slots.first?.pane
                return a
            case let (nil, b?):
                neighbor = b.slots.first?.pane
                return b
            case (nil, nil): return nil
            }
        }
    }
}

extension MainAreaLayout.Location {
    var pane: MainAreaLayout.PaneID {
        switch self {
        case let .replace(pane), let .split(pane, _): pane
        }
    }
}

/// Files opened in this window, most recent first, for the sidebar's non-persistent rows.
public struct RecentFiles: Equatable, Sendable {
    public private(set) var entries: [SmartEntry] = []
    public let limit: Int

    public init(limit: Int = 20) { self.limit = limit }

    public mutating func record(_ entry: SmartEntry, preserving protected: Set<SmartEntry.ID> = []) {
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
        trim(preserving: protected)
    }

    public mutating func remove(_ id: SmartEntry.ID) {
        entries.removeAll { $0.id == id }
    }

    public func index(of id: SmartEntry.ID) -> Int? { entries.firstIndex { $0.id == id } }

    /// Swaps an entry for its renamed self in place, keeping its position.
    public mutating func replace(_ id: SmartEntry.ID, with entry: SmartEntry) {
        guard index(of: id) != nil else { return }
        entries.removeAll { $0.id == entry.id && $0.id != id }
        if let index = index(of: id) { entries[index] = entry }
    }

    /// Puts an entry back at `index` (an undone close), without making it the most recent.
    public mutating func insert(_ entry: SmartEntry, at index: Int, preserving protected: Set<SmartEntry.ID> = []) {
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: min(max(index, 0), entries.count))
        trim(preserving: protected)
    }

    private mutating func trim(preserving protected: Set<SmartEntry.ID>) {
        var keptNonProtected = 0
        entries = entries.filter { entry in
            if protected.contains(entry.id) { return true }
            guard keptNonProtected < limit else { return false }
            keptNonProtected += 1
            return true
        }
    }
}
