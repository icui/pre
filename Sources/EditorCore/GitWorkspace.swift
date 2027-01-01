import Foundation

extension SmartEntry {
    public static func gitDiff(group: String, path: String) -> SmartEntry {
        SmartEntry(id: "git-diff/" + group + "/" + path, kind: .diff, title: path, detail: group)
    }
}

/// A commit made from the commit box, remembered so it can be undone.
public struct MadeCommit: Equatable {
    public let hash: String
    public let previous: String?
    public let message: String
    public let amended: Bool

    public init(hash: String, previous: String?, message: String, amended: Bool) {
        self.hash = hash
        self.previous = previous
        self.message = message
        self.amended = amended
    }
}

/// Kept by the window across status refreshes, including a stop for conflict resolution.
public struct BranchMerge: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case running, needsCommit
        case finished(head: String, alreadyUpToDate: Bool)
    }

    public let source: String
    public let target: String
    public var phase: Phase = .running
    /// The source stays checked out here, and the target moved forward without a switch, as with Sync and Merge.
    public let staysOnSource: Bool
    /// What else the person should know about the result.
    public var note: String?

    public init(source: String, target: String, staysOnSource: Bool = false) {
        self.source = source
        self.target = target
        self.staysOnSource = staysOnSource
    }

    /// A resolved merge moves HEAD. Aborting leaves it in place. Stop offering deletion
    /// if the user later undoes the merge or changes branches.
    public func refreshed(from previous: GitWorkspace?, to git: GitWorkspace?) -> Self? {
        guard let git, previous?.root == git.root else { return nil }
        // Merge into starts on the source.
        if phase == .running, [source, target].contains(git.status.branch) { return self }
        guard git.status.branch == (staysOnSource ? source : target), git.branches.contains(source) else { return nil }
        switch phase {
        case .needsCommit where previous?.operation == .merge && git.operation == nil:
            guard previous?.status.oid != git.status.oid else { return nil }
            var result = self
            result.phase = .finished(head: git.status.oid, alreadyUpToDate: false)
            return result
        case .finished(let head, _):
            return git.status.oid == head && git.operation == nil ? self : nil
        default: return self
        }
    }
}

/// What the selected host can contribute to a merge, and whether the current branch needs a commit there.
public struct GitMergeHostStatus: Equatable, Sendable {
    public let mayHaveNewCommits: Bool
    public let hasUncommittedChanges: Bool

    public init(mayHaveNewCommits: Bool, hasUncommittedChanges: Bool = false) {
        self.mayHaveNewCommits = mayHaveNewCommits
        self.hasUncommittedChanges = hasUncommittedChanges
    }
}

/// What the current branch and its base have of each other, among the commits on this device.
public struct GitBaseRelation: Equatable, Sendable {
    public let base: String
    /// The current branch already has the base's latest commit.
    public let hasBase: Bool
    /// The base already has the current branch's latest commit.
    public let isInBase: Bool

    public init(base: String, ahead: Int, behind: Int) {
        self.base = base
        hasBase = behind == 0
        isInBase = ahead == 0
    }
}

public struct GitWorkspace: Equatable, Sendable {
    public let root: URL
    public let canTrashUntracked: Bool
    public let status: GitStatus
    public let commits: [SmartEntry]
    /// Local branch names.
    public let branches: [String]
    /// The branch the current one was created from in Pre, if that's known.
    public let recordedBase: String?
    /// Nil without a base branch, or when Git couldn't compare them.
    public var baseRelation: GitBaseRelation?
    /// Remote names, for publishing a branch that has no upstream yet.
    public let remotes: [String]
    /// A merge, rebase or cherry-pick Git stopped in the middle of.
    public let operation: GitOperation?
    /// Worktrees reported by `git worktree list --porcelain -z`.
    public let worktrees: [GitWorktree]
    /// Uncommitted change counts keyed by `GitWorktree.path`.
    public let worktreeChangeCounts: [String: Int]
    /// Per-file added/removed line counts for Staged, Unstaged and Untracked changes.
    public let stagedLineStats: [String: GitLineStat]
    public let unstagedLineStats: [String: GitLineStat]
    public let untrackedLineStats: [String: GitLineStat]

    public let badges: [String: String]
    /// Changed files by absolute path.
    public let changesByPath: [String: GitChange]

    public init(root: URL, status: GitStatus, canTrashUntracked: Bool, commits: [SmartEntry], branches: [String] = [], recordedBase: String? = nil,
         remotes: [String] = [], operation: GitOperation? = nil,
         worktrees: [GitWorktree] = [], worktreeChangeCounts: [String: Int] = [:],
         stagedLineStats: [String: GitLineStat] = [:],
         unstagedLineStats: [String: GitLineStat] = [:],
         untrackedLineStats: [String: GitLineStat] = [:]) {
        self.root = root
        self.status = status
        self.canTrashUntracked = canTrashUntracked
        self.commits = commits
        self.branches = branches
        self.recordedBase = recordedBase
        self.remotes = remotes
        self.operation = operation
        self.worktrees = worktrees
        self.worktreeChangeCounts = worktreeChangeCounts
        self.stagedLineStats = stagedLineStats
        self.unstagedLineStats = unstagedLineStats
        self.untrackedLineStats = untrackedLineStats
        self.changesByPath = Dictionary(status.changes.map {
            (root.appending(path: $0.path).standardizedFileURL.path, $0)
        }, uniquingKeysWith: { first, _ in first })
        self.badges = changesByPath.mapValues { String([$0.index, $0.worktree]) }
    }

    /// The change for a file in the main folder, if Git reports one.
    public func change(for url: URL) -> GitChange? {
        lookup(url, in: changesByPath)
    }

    /// The porcelain `XY` status code for a file in the main folder, if Git reports one.
    public func badge(for url: URL) -> String? {
        lookup(url, in: badges)
    }

    private func lookup<Value>(_ url: URL, in table: [String: Value]) -> Value? {
        guard !table.isEmpty else { return nil }
        let standardized = url.standardizedFileURL
        if let value = table[standardized.path] { return value }
        // Resolve symlinks on the parent directory (e.g. /tmp -> /private/tmp) without
        // following a symlink file itself to its target.
        let parent = standardized.deletingLastPathComponent().resolvingSymlinksInPath()
        let resolved = parent.appending(path: standardized.lastPathComponent, directoryHint: .notDirectory).standardizedFileURL.path
        return table[resolved]
    }

    public var changes: SmartEntry { changes(remoteCount: 0) }

    public func changes(remoteCount: Int) -> SmartEntry {
        .changes(count: status.changes.count + remoteCount)
    }
    public var worktreesEntry: SmartEntry { .worktrees(count: worktrees.count) }
    public var mainWorktree: GitWorktree? { GitWorktree.mainWorktree(in: worktrees) }
    public var currentWorktree: GitWorktree? { GitWorktree.current(for: root, in: worktrees) }
    /// Non-nil when this window's folder is a linked worktree rather than the main checkout.
    public var mainCheckout: GitWorktree? { GitWorktree.mainCheckout(for: root, in: worktrees) }

    /// The local default branch: the configured one if it's here, else `main` or `master`.
    public func defaultBranch(configured: String?) -> String? {
        let name = configured.flatMap { configured in
            branches.contains(configured) ? configured : remotes.first { configured.hasPrefix($0 + "/") }.map { String(configured.dropFirst($0.count + 1)) }
        }
        return [name, "main", "master"].compactMap { $0 }.first(where: branches.contains)
    }

    /// Where the current branch goes back to: the branch it was created from, else the default branch. Nil on the default branch itself.
    public func baseBranch(configuredDefault: String?) -> String? {
        let main = defaultBranch(configured: configuredDefault)
        guard let current = checkedOutBranch, current != main else { return nil }
        return [recordedBase, main].compactMap { $0 }.first { $0 != current && branches.contains($0) }
    }

    /// Whether `branch` is checked out in another worktree on this device, so it can't be here too.
    public func isCheckedOutElsewhere(_ branch: String) -> Bool {
        worktrees.contains { $0.branch == branch && $0.id != currentWorktree?.id }
    }

    /// The branch checked out in this folder, or nil with a detached HEAD.
    public var checkedOutBranch: String? { status.branch.isEmpty || status.branch == "(detached)" ? nil : status.branch }

    public var pushArguments: [String]? { GitRemote.pushArguments(status: status, remotes: remotes) }

    /// Where Push sends the branch, for its help text.
    public var pushTarget: String? {
        guard pushArguments != nil else { return nil }
        return status.upstream.isEmpty ? GitRemote.publishRemote(remotes).map { "\($0)/\(status.branch)" } : status.upstream
    }

    /// The last commit, for Amend; nil before the first commit.
    public var head: CommitHead? {
        guard status.oid != "(initial)", !status.oid.isEmpty else { return nil }
        return CommitHead(shortHash: String(status.oid.prefix(7)), pushed: status.headIsPushed)
    }

    /// The changes listed under a Changes group, in status order.
    public func changes(in group: String) -> [GitChange] {
        let titles = Set(diffs(group).map(\.title))
        return status.changes.filter { titles.contains($0.path) }
    }

    public func diffs(_ group: String) -> [SmartEntry] {
        status.changes.compactMap { change in
            let matches = switch group {
            case "Conflicts": change.conflicted
            case "Untracked": change.worktree == "?"
            case "Staged": !change.conflicted && change.index != "."
            default: !change.conflicted && change.worktree != "." && change.worktree != "?"
            }
            guard matches else { return nil }
            return SmartEntry.gitDiff(group: group, path: change.path)
        }
    }

    public static let groups = ["Conflicts", "Staged", "Unstaged", "Untracked"]

    /// The status letters a diff row shows: just the column its group is about.
    public func code(for diff: SmartEntry) -> String {
        guard let change = status.changes.first(where: { $0.path == diff.title }) else { return "" }
        return switch diff.detail {
        case "Conflicts": String([change.index, change.worktree])
        case "Untracked": ".?"
        case "Staged": String([change.index, "."])
        default: String([".", change.worktree])
        }
    }

    /// Added and removed line counts for one row in the Changes pane.
    public func lineStat(for diff: SmartEntry) -> GitLineStat? {
        switch diff.detail {
        case "Staged": stagedLineStats[diff.title]
        case "Unstaged": unstagedLineStats[diff.title]
        case "Untracked": untrackedLineStats[diff.title]
        default: nil
        }
    }

    /// Whether the files here have a commit box: something to commit, a merge to finish, or a commit to amend.
    public func offersCommit(_ options: CommitOptions) -> Bool {
        !status.changes.isEmpty || operation == .merge || options.amend
    }

    /// Total added and removed line counts across all files in a Changes section.
    public func totalLineStat(for group: String) -> GitLineStat? {
        let total = GitLineStat.total(of: diffs(group).compactMap { lineStat(for: $0) })
        return total.isNonZero ? total : nil
    }
}

public struct CommitSuggestionContextKey: Equatable, Sendable {
    public let root: URL
    public let oid: String
    public let branch: String
    public let changes: [GitChange]
    public let stagedLineStats: [String: GitLineStat]
    public let unstagedLineStats: [String: GitLineStat]
    public let untrackedLineStats: [String: GitLineStat]
    public let scope: CommitScope
    public let operation: GitOperation?
    /// The chats' change cards. One arrives after the files it's about changed.
    public let chatReviews: [UUID]

    public init(root: URL, oid: String, branch: String, changes: [GitChange],
                stagedLineStats: [String: GitLineStat], unstagedLineStats: [String: GitLineStat],
                untrackedLineStats: [String: GitLineStat], scope: CommitScope, operation: GitOperation?,
                chatReviews: [UUID] = []) {
        self.root = root
        self.oid = oid
        self.branch = branch
        self.changes = changes
        self.stagedLineStats = stagedLineStats
        self.unstagedLineStats = unstagedLineStats
        self.untrackedLineStats = untrackedLineStats
        self.scope = scope
        self.operation = operation
        self.chatReviews = chatReviews
    }
}
