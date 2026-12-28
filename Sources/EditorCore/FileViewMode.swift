/// The representations available in a file card. Keep a selected, newly empty
/// side visible until the user switches away, so index actions have a stable result.
public enum FileViewMode: String, CaseIterable, Sendable {
    case file = "File"
    case preview = "Preview"
    case conflicts = "Conflicts"
    case unstaged = "Unstaged"
    case staged = "Staged"
    case comparison = "Comparison"
    /// The version in a host's synced copy, read only.
    case hostFile = "Remote File"
    case hostChanges = "Remote Changes"
    case hostPreview = "Remote Preview"

    /// Shows a host's version of the file rather than the one here.
    public var isHostView: Bool {
        switch self {
        case .hostFile, .hostChanges, .hostPreview: true
        default: false
        }
    }

    /// The same kind of view of the host's version.
    public var onHost: Self {
        switch self {
        case .file, .hostFile: .hostFile
        case .preview, .hostPreview: .hostPreview
        case .conflicts, .unstaged, .staged, .comparison, .hostChanges: .hostChanges
        }
    }

    /// The same kind of view of the version here.
    public func onThisDevice(change: GitChange?) -> Self {
        switch self {
        case .hostFile: .file
        case .hostPreview: .preview
        case .hostChanges: Self.defaultChanges(for: change) ?? .file
        default: self
        }
    }

    /// True for Git-backed representations (diffs and comparisons), false for `.file` and `.preview`.
    public var isGitView: Bool {
        switch self {
        case .file, .preview, .hostFile, .hostChanges, .hostPreview: false
        case .conflicts, .unstaged, .staged, .comparison: true
        }
    }

    /// Short label shown on a file's sidebar row when it is in a non-default mode; nil for `.file`.
    public var sidebarLabel: String? {
        switch self {
        case .file: nil
        case .preview: "Preview"
        case .conflicts: "Conflicts"
        case .unstaged: "Unstaged"
        case .staged: "Staged"
        case .comparison: "Compare"
        case .hostFile: "Remote"
        case .hostChanges: "Remote Changes"
        case .hostPreview: "Remote Preview"
        }
    }

    /// The single predictable diff mode for jumping straight to a file's changes:
    /// Conflicts for a conflicted file, else Unstaged whenever unstaged or untracked changes
    /// exist (including `MM`), otherwise Staged. Nil when the file has no Git changes.
    public static func defaultChanges(for change: GitChange?) -> Self? {
        guard let change else { return nil }
        if change.conflicted { return .conflicts }
        if change.worktree != "." { return .unstaged }
        if change.index != "." { return .staged }
        return nil
    }

    /// Clickable Git status badge shortcut target for a file row, or `nil` when the file has no
    /// Git changes or is already showing (or minimized in) a Git view.
    public static func badgeShortcutTarget(for change: GitChange?, currentMode: Self?) -> Self? {
        if let currentMode, currentMode.isGitView { return nil }
        return defaultChanges(for: change)
    }

    /// View mode after clicking a file's sidebar row body (or invoking Open / Open to a side):
    /// clicking an already-focused pane without splitting resets it to `.file`; otherwise the
    /// current mode is preserved (closed entries have `current == nil` -> `.file`, while
    /// minimized, replaced, or unfocused split panes keep their mode).
    public static func modeAfterRowClick(
        current: Self?,
        isFocusedPane: Bool,
        isSplitting: Bool
    ) -> Self {
        if isFocusedPane, !isSplitting { return .file }
        return current ?? .file
    }

    public func available(for change: GitChange?, canPreview: Bool = false) -> [Self] {
        Self.allCases.filter { mode in
            if mode == self || mode == .file { return true }
            if mode == .preview { return canPreview }
            guard let change else { return false }
            switch mode {
            case .conflicts: return change.conflicted
            case .unstaged: return change.worktree != "." || change.conflicted
            case .staged: return change.index != "." && !change.conflicted
            default: return false
            }
        }
    }
}
