/// The representations available in a file card. Keep a selected, newly empty
/// side visible until the user switches away, so index actions have a stable result.
public enum FileViewMode: String, CaseIterable, Sendable {
    case file = "File"
    case unstaged = "Unstaged"
    case staged = "Staged"
    case comparison = "Comparison"

    /// Short label shown on a file's sidebar row when it is in a non-default mode; nil for `.file`.
    public var sidebarLabel: String? {
        switch self {
        case .file: nil
        case .unstaged: "Unstaged"
        case .staged: "Staged"
        case .comparison: "Compare"
        }
    }

    /// The single predictable diff mode for jumping straight to a file's changes:
    /// Unstaged whenever unstaged, untracked or conflicted changes exist (including `MM`),
    /// otherwise Staged. Nil when the file has no Git changes.
    public static func defaultChanges(for change: GitChange?) -> Self? {
        guard let change else { return nil }
        if change.worktree != "." || change.conflicted { return .unstaged }
        if change.index != "." { return .staged }
        return nil
    }

    public func available(for change: GitChange?) -> [Self] {
        Self.allCases.filter { mode in
            if mode == self || mode == .file { return true }
            guard let change else { return false }
            switch mode {
            case .unstaged: return change.worktree != "." || change.conflicted
            case .staged: return change.index != "." && !change.conflicted
            default: return false
            }
        }
    }
}
