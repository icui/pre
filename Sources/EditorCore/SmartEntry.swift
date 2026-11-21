import Foundation

/// Anything that can open in the main area. The sidebar lists only smart entries.
public struct SmartEntry: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case projects, changes, workspaces
        case chat, terminal, build
        case file, folder, diff, commit, recentlyClosed
    }

    /// The state shown at the trailing edge of the row.
    public enum Badge: Hashable, Sendable {
        case count(Int)
        case modified
        case unsaved
        case running
        case needsYou
        case exited(code: Int32)
    }

    public let id: String
    public var kind: Kind
    public var title: String
    /// Secondary text, such as a folder path or "2 min ago".
    public var detail: String?
    public var badge: Badge?
    /// Persistent entries keep a stable order at the top of the sidebar.
    public var isPersistent: Bool

    public init(
        id: String,
        kind: Kind,
        title: String,
        detail: String? = nil,
        badge: Badge? = nil,
        isPersistent: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.badge = badge
        self.isPersistent = isPersistent
    }
}

public extension SmartEntry {
    static let projects = SmartEntry(id: "persistent.projects", kind: .projects, title: "Projects", isPersistent: true)
    static let workspaces = SmartEntry(id: "persistent.workspaces", kind: .workspaces, title: "Workspaces", isPersistent: true)
    static func changes(count: Int) -> SmartEntry {
        SmartEntry(id: "persistent.changes", kind: .changes, title: "Changes",
                   badge: count > 0 ? .count(count) : nil, isPersistent: true)
    }
}
