import Foundation

/// The main area as a split tree. Each leaf is a view holding one smart entry, and one leaf
/// has focus. An entry has at most one view ("one place at a time", DESIGN.md §2).
public struct MainAreaLayout: Equatable, Sendable, Codable {
    public typealias ViewID = Int

    public enum Edge: String, Equatable, Sendable, Codable { case top, left, right, bottom }
    public enum Axis: String, Equatable, Sendable, Codable {
        /// Children sit side by side.
        case horizontal
        /// Children are stacked.
        case vertical
    }

    /// Where an entry opens.
    public enum Location: Equatable, Sendable {
        /// Takes over an existing view.
        case replace(ViewID)
        /// Opens in a new view on the given side of an existing view.
        case split(ViewID, Edge)
    }

    public indirect enum Node: Equatable, Sendable, Codable {
        case leaf(ViewID, entry: String)
        /// `first` is the leading (left or top) child.
        case split(Axis, first: Node, second: Node)

        /// Leaves, depth first, leading child first.
        public var leaves: [(view: ViewID, entry: String)] {
            switch self {
            case let .leaf(view, entry): [(view, entry)]
            case let .split(_, first, second): first.leaves + second.leaves
            }
        }
    }

    public private(set) var root: Node?
    public private(set) var focusedView: ViewID?
    private var nextViewID: ViewID = 1

    public init() {}

    public var isEmpty: Bool { root == nil }
    public var leaves: [(view: ViewID, entry: String)] { root?.leaves ?? [] }

    /// The first view, depth first: the one next to the sidebar.
    public var leadingView: ViewID? { leaves.first?.view }

    public func view(containing entry: String) -> ViewID? {
        leaves.first { $0.entry == entry }?.view
    }

    public func entry(in view: ViewID) -> String? {
        leaves.first { $0.view == view }?.entry
    }

    public var focusedEntry: String? { focusedView.flatMap(entry(in:)) }

    /// The same view now shows the entry under a new ID (its file was renamed).
    public mutating func rename(entry old: String, to new: String) {
        func renamed(_ node: Node) -> Node {
            switch node {
            case let .leaf(view, entry): .leaf(view, entry: entry == old ? new : entry)
            case let .split(axis, first, second): .split(axis, first: renamed(first), second: renamed(second))
            }
        }
        root = root.map(renamed)
    }

    public mutating func focus(_ view: ViewID) {
        if entry(in: view) != nil { focusedView = view }
    }

    /// Opens `entry` and focuses its view, which is returned. An entry that already has a view
    /// is only focused. With no location (or one naming a missing view), an empty layout gets a
    /// single view and otherwise the focused view is replaced.
    @discardableResult
    public mutating func open(_ entry: String, at location: Location? = nil) -> ViewID {
        if let existing = view(containing: entry) {
            focusedView = existing
            return existing
        }
        guard let root else {
            return createRoot(entry)
        }
        let target: ViewID
        switch location {
        case let .replace(view)?, let .split(view, _)?:
            target = self.entry(in: view) != nil ? view : (focusedView ?? leadingView!)
        case nil:
            target = focusedView ?? leadingView!
        }
        if case let .split(_, edge)? = location, self.entry(in: location!.view) != nil {
            let id = allocate()
            self.root = Self.splitting(root, view: target, edge: edge, newLeaf: .leaf(id, entry: entry))
            focusedView = id
            return id
        }
        self.root = Self.replacing(root, view: target, entry: entry)
        focusedView = target
        return target
    }

    /// Closes a view; its sibling takes the parent split's place. Focus moves to the sibling's
    /// leading view if the closed view had it.
    public mutating func close(_ view: ViewID) {
        guard let root, entry(in: view) != nil else { return }
        let wasFocused = focusedView == view
        var neighbor: ViewID?
        self.root = Self.removing(root, view: view, neighbor: &neighbor)
        if wasFocused || focusedView == nil {
            focusedView = neighbor
        }
    }

    /// Closes the view holding `entry`, if any.
    public mutating func close(entry: String) {
        if let view = view(containing: entry) { close(view) }
    }

    // MARK: - Tree edits

    private mutating func createRoot(_ entry: String) -> ViewID {
        let id = allocate()
        root = .leaf(id, entry: entry)
        focusedView = id
        return id
    }

    private mutating func allocate() -> ViewID {
        defer { nextViewID += 1 }
        return nextViewID
    }

    private static func replacing(_ node: Node, view: ViewID, entry: String) -> Node {
        switch node {
        case let .leaf(id, _): id == view ? .leaf(id, entry: entry) : node
        case let .split(axis, first, second):
            .split(axis, first: replacing(first, view: view, entry: entry),
                   second: replacing(second, view: view, entry: entry))
        }
    }

    private static func splitting(_ node: Node, view: ViewID, edge: Edge, newLeaf: Node) -> Node {
        switch node {
        case let .leaf(id, _):
            guard id == view else { return node }
            let axis: Axis = (edge == .left || edge == .right) ? .horizontal : .vertical
            let newFirst = edge == .left || edge == .top
            return .split(axis, first: newFirst ? newLeaf : node, second: newFirst ? node : newLeaf)
        case let .split(axis, first, second):
            return .split(axis, first: splitting(first, view: view, edge: edge, newLeaf: newLeaf),
                          second: splitting(second, view: view, edge: edge, newLeaf: newLeaf))
        }
    }

    private static func removing(_ node: Node, view: ViewID, neighbor: inout ViewID?) -> Node? {
        switch node {
        case let .leaf(id, _): return id == view ? nil : node
        case let .split(axis, first, second):
            let a = removing(first, view: view, neighbor: &neighbor)
            let b = removing(second, view: view, neighbor: &neighbor)
            switch (a, b) {
            case let (a?, b?): return .split(axis, first: a, second: b)
            case let (a?, nil):
                neighbor = a.leaves.first?.view
                return a
            case let (nil, b?):
                neighbor = b.leaves.first?.view
                return b
            case (nil, nil): return nil
            }
        }
    }
}

extension MainAreaLayout.Location {
    var view: MainAreaLayout.ViewID {
        switch self {
        case let .replace(view), let .split(view, _): view
        }
    }
}

/// Where an entry opens the first time, by kind (DESIGN.md §2, First open).
public enum DefaultLocation {
    /// Files open next to the sidebar; every other kind replaces the focused view.
    /// `nil` for an empty layout, which gets a single view.
    public static func location(for kind: SmartEntry.Kind, in layout: MainAreaLayout) -> MainAreaLayout.Location? {
        switch kind {
        case .file:
            layout.leadingView.map { .replace($0) }
        default:
            layout.focusedView.map { .replace($0) } ?? layout.leadingView.map { .replace($0) }
        }
    }
}

public extension MainAreaLayout {
    /// Opens an entry at its kind's default location.
    @discardableResult
    mutating func openAtDefault(_ entry: SmartEntry) -> ViewID {
        open(entry.id, at: DefaultLocation.location(for: entry.kind, in: self))
    }
}

/// Files opened in this window, most recent first, for the sidebar's non-persistent rows.
public struct RecentFiles: Equatable, Sendable {
    public private(set) var entries: [SmartEntry] = []
    public let limit: Int

    public init(limit: Int = 20) { self.limit = limit }

    public mutating func record(_ entry: SmartEntry) {
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
        if entries.count > limit { entries.removeLast(entries.count - limit) }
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
    public mutating func insert(_ entry: SmartEntry, at index: Int) {
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: min(max(index, 0), entries.count))
        if entries.count > limit { entries.removeLast(entries.count - limit) }
    }
}
