/// The representations available in a file card. Keep a selected, newly empty
/// side visible until the user switches away, so index actions have a stable result.
public enum FileViewMode: String, CaseIterable, Sendable {
    case file = "File"
    case unstaged = "Unstaged"
    case staged = "Staged"
    case comparison = "Comparison"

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
