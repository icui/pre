import Foundation

/// Frames in the main area's coordinate space. Views keep their identity when the tree
/// gains or loses an ancestor, so the renderer can move the same editor into its new frame.
public struct SplitGeometry {
    public struct Pane: Identifiable {
        public let id: MainAreaLayout.PaneID
        public let entry: String?
        public let frame: CGRect
    }

    public struct Divider: Identifiable {
        public struct ID: Hashable, Sendable, Codable {
            public let first: Int
            public let second: Int

            public init(first: Int, second: Int) {
                self.first = first
                self.second = second
            }

            /// Stable JSON-object key for `.pre/main-area.json` (e.g. `"1:2"`).
            public var key: String { "\(first):\(second)" }

            public init?(key: String) {
                let parts = key.split(separator: ":", omittingEmptySubsequences: false)
                guard parts.count == 2, let first = Int(parts[0]), let second = Int(parts[1]) else { return nil }
                self.first = first
                self.second = second
            }
        }
        public let id: ID
        public let horizontal: Bool
        public let frame: CGRect
        let parent: CGRect

        public func fraction(at point: CGPoint) -> CGFloat {
            let span = horizontal ? parent.width - frame.width : parent.height - frame.height
            let distance = horizontal ? point.x - parent.minX - frame.width / 2 : point.y - parent.minY - frame.height / 2
            return span > 0 ? min(1, max(0, distance / span)) : 0.5
        }
    }

    public private(set) var panes: [Pane] = []
    public private(set) var dividers: [Divider] = []

    public init(root: MainAreaLayout.Node?, size: CGSize, fractions: [Divider.ID: CGFloat] = [:]) {
        if let root { place(root, in: CGRect(origin: .zero, size: size), fractions: fractions) }
    }

    private mutating func place(_ node: MainAreaLayout.Node, in rect: CGRect, fractions: [Divider.ID: CGFloat]) {
        switch node {
        case let .leaf(id, entry):
            panes.append(Pane(id: id, entry: entry, frame: rect))
        case let .split(axis, first, second):
            let horizontal = axis == .horizontal
            let length = horizontal ? rect.width : rect.height
            let gap = min(10, length / 3)
            let space = length - gap
            let id = Divider.ID(first: first.oldestPane, second: second.oldestPane)
            let minimum = min(horizontal ? 140 : 88, space / 2)
            let leading = max(minimum, min(space - minimum, space * (fractions[id] ?? 0.5)))
            let edge: CGRectEdge = horizontal ? .minXEdge : .minYEdge
            let (a, remainder) = rect.divided(atDistance: leading, from: edge)
            let (handle, b) = remainder.divided(atDistance: gap, from: edge)
            dividers.append(Divider(id: id, horizontal: horizontal, frame: handle, parent: rect))
            place(first, in: a, fractions: fractions)
            place(second, in: b, fractions: fractions)
        }
    }
}

extension MainAreaLayout.Node {
    var oldestPane: Int {
        switch self {
        case let .leaf(id, _): id
        case let .split(_, first, second): min(first.oldestPane, second.oldestPane)
        }
    }

    var dividerIDs: Set<SplitGeometry.Divider.ID> {
        switch self {
        case .leaf:
            return []
        case let .split(_, first, second):
            var ids = first.dividerIDs.union(second.dividerIDs)
            ids.insert(SplitGeometry.Divider.ID(first: first.oldestPane, second: second.oldestPane))
            return ids
        }
    }
}
