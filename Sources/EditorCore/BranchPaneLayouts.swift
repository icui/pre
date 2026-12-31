import Foundation

/// Remembers a separate `MainAreaLayout` per Git branch when `mainArea.separatePanesPerBranch`
/// is enabled. A branch without a saved layout starts with empty panes.
///
/// With a detached HEAD, the visible panes belong to no branch, and returning to a named branch
/// restores its saved layout. A merge, rebase, cherry-pick or revert only pauses recording: panes
/// opened during it stay when it ends on the same branch.
public struct BranchPaneLayouts: Equatable, Sendable, Codable {
    /// Saved layouts keyed by local branch name.
    public var layouts: [String: MainAreaLayout]
    /// The named branch owning the current panes, or nil with a detached HEAD.
    public var activeBranch: String?

    public init(layouts: [String: MainAreaLayout] = [:], activeBranch: String? = nil) {
        self.layouts = layouts
        self.activeBranch = activeBranch
    }

    public var isEmpty: Bool { layouts.isEmpty && activeBranch == nil }

    /// A missing path may still be open on another branch.
    public func containsPane(_ id: SmartEntry.ID) -> Bool {
        layouts.values.contains { $0.pane(containing: id) != nil }
    }

    /// Keeps `layouts` synced with the active branch while `enabled` is true and Git is in a
    /// stable named-branch state.
    public mutating func recordCurrent(_ layout: MainAreaLayout, branch: String?, operation: GitOperation?, enabled: Bool) {
        guard enabled, operation == nil, let branch, !branch.isEmpty else { return }
        if activeBranch == nil || activeBranch == branch {
            activeBranch = branch
            layouts[branch] = layout
        }
    }

    /// Reconciles the window's layout with the currently reported Git state.
    ///
    /// - Parameters:
    ///   - branch: Checked-out local branch (`GitWorkspace.checkedOutBranch`), or `nil` when detached.
    ///   - branches: Local branches in the repository, used to prune deleted branches once the
    ///     repository has at least one branch.
    ///   - operation: Any in-progress Git operation. Pauses recording until the operation ends.
    ///   - enabled: Whether `mainArea.separatePanesPerBranch` is enabled.
    ///   - currentLayout: The window's current tiled layout.
    /// - Returns: The layout to apply when switching to a different branch with `enabled == true`,
    ///   or `nil` when the current layout should remain unchanged.
    public mutating func reconcile(
        branch: String?,
        branches: [String],
        operation: GitOperation?,
        enabled: Bool,
        currentLayout: MainAreaLayout
    ) -> MainAreaLayout? {
        guard enabled || !layouts.isEmpty else { return nil }
        // Still working on the same branch, even while a rebase detaches HEAD.
        guard operation == nil else { return nil }
        guard let branch, !branch.isEmpty else {
            activeBranch = nil
            return nil
        }
        defer { pruneDeletedBranches(keeping: branches) }

        guard let previous = activeBranch else {
            activeBranch = branch
            guard enabled else { return nil }
            if let saved = layouts[branch] { return saved }
            // The first branch ever seen keeps the panes already open.
            if layouts.isEmpty {
                layouts[branch] = currentLayout
                return nil
            }
            return startEmpty(branch)
        }

        if previous == branch {
            if enabled { layouts[branch] = currentLayout }
            return nil
        }

        activeBranch = branch
        guard enabled else { return nil }

        // `recordCurrent` keeps a saved layout up to date. After a checkout while Pre was closed,
        // the current panes are already missing the previous branch's files.
        if layouts[previous] == nil { layouts[previous] = currentLayout }

        if let saved = layouts[branch] {
            return saved
        }
        return startEmpty(branch)
    }

    private mutating func startEmpty(_ branch: String) -> MainAreaLayout {
        let empty = MainAreaLayout()
        layouts[branch] = empty
        return empty
    }

    /// Removes saved layouts for branches that no longer exist locally, always keeping `activeBranch`.
    public mutating func pruneDeletedBranches(keeping branches: [String]) {
        guard !branches.isEmpty else { return }
        let existing = Set(branches)
        layouts = layouts.filter { key, _ in key == activeBranch || existing.contains(key) }
    }
}
