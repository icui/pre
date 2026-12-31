import Foundation

/// How the client's tip of a branch and the host's stand to each other. Worked out from Git each time, never saved.
public enum BranchRelation: String, Codable, Equatable, Sendable {
    case equal
    /// The client has commits the host lacks, and only those.
    case localAhead
    case remoteAhead
    /// Both have commits of their own.
    case diverged

    public init(isAhead: Bool, isBehind: Bool) {
        self = switch (isAhead, isBehind) {
        case (false, false): .equal
        case (true, false): .localAhead
        case (false, true): .remoteAhead
        case (true, true): .diverged
        }
    }
}

/// The one worktree a host has for a branch, as the host sees it now. Clients never depend on a saved copy of this.
public struct BranchWorktreeStatus: Codable, Equatable, Sendable, Identifiable {
    public let branch: String
    public let path: String
    /// Names it for tasks, terminals and chats. nil when Pre has no usable record of the folder.
    public var worktree: Identity<Worktree>?
    /// The branch's last commit there.
    public var head: CommitID?
    /// Uncommitted files, or nil when they couldn't be read.
    public var changedFiles: Int?
    /// Files changed only as staged, with the last commit's version on disk.
    public var stagedOnly = 0
    /// Chats, tasks or settings someone saved in its `.pre/`.
    public var hasSavedState = false
    /// The merge, cherry-pick or revert in progress there.
    public var operation: String?
    /// Files still to resolve in a merge or cherry-pick in progress, or nil without one.
    public var conflicts: [String]?
    /// The message of the commit being cherry-picked.
    public var pickedMessage: String?
    /// Set while its last commit has files a hook added and nobody has kept or undone it yet.
    public var hookAdditions: HookAdditions?
    /// A run or a shell holds it.
    public var inUse = false
    /// Git and its hooks are making a commit there now.
    public var isCommitting = false
    /// When a run or shell last started or ended there, or when it was made. nil without a usable record.
    public var lastUsed: Date?
    /// Bytes the folder takes on disk, only when asked for.
    public var size: Int64?
    /// Those of them in ignored files, which cleaning deletes. nil when they couldn't be read.
    public var ignoredSize: Int64?
    /// Names its exact commit, files and staged versions, for confirming a reset. nil when they couldn't be read.
    public var state: String?
    /// Why Pre leaves the folder alone, naming it.
    public var problem: String?

    public var id: String { branch }
    public var isClean: Bool { problem == nil && operation == nil && changedFiles == 0 && stagedOnly == 0 }

    public init(branch: String, path: String) {
        self.branch = branch
        self.path = path
    }
}

/// A branch's worktree, ready for runs, and how it stands to the commit the client asked for.
public struct EnsuredBranchWorktree: Codable, Equatable, Sendable {
    /// Why a worktree that's only behind wasn't brought forward.
    public enum Hold: Codable, Equatable, Sendable {
        case uncommittedEdits
        /// A merge, cherry-pick or revert is in progress.
        case operation(String)
        /// A task or an editing chat is working there.
        case running
        /// Ignored files the new commits would write over.
        case ignoredFiles([String])
    }

    public var status: BranchWorktreeStatus
    /// As it stands now, after any fast-forward.
    public let relation: BranchRelation
    /// Set only when `localAhead`.
    public let hold: Hold?

    public init(status: BranchWorktreeStatus, relation: BranchRelation, hold: Hold? = nil) {
        self.status = status
        self.relation = relation
        self.hold = hold
    }
}

/// What merging or cherry-picking into a branch's worktree did.
public struct BranchMergeResult: Codable, Equatable, Sendable {
    /// The worktree's last commit now: the merge, or what was there before with `conflicts`.
    public let commit: CommitID
    /// Files that conflict, in a merge in progress there. Empty when it's done.
    public let conflicts: [String]

    public init(commit: CommitID, conflicts: [String]) {
        self.commit = commit
        self.conflicts = conflicts
    }
}

/// The last checkout confirmed by this device. A branch alone cannot identify a workspace.
public struct WorkspaceCheckout: Codable, Equatable, Sendable {
    public let id: Identity<Worktree>
    public let branch: String
    public init(id: Identity<Worktree>, branch: String) {
        self.id = id
        self.branch = branch
    }
}
