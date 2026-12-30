import Foundation

/// One run that worked in a managed worktree.
public struct WorktreeUse: Codable, Equatable, Hashable, Sendable {
    public var approvedBaseline: CommitID?
    public let run: ProcessRunID
    public let label: String
    public let started: Date
    /// Nil while it runs, and for good when Pre or the host stopped before the run ended.
    public var ended: Date?

    public init(run: ProcessRunID, label: String, started: Date, ended: Date? = nil) {
        self.run = run
        self.label = label
        self.started = started
        self.ended = ended
    }
}

/// The branch a worktree was made with, and where it began.
public struct WorktreeBranch: Codable, Equatable, Hashable, Sendable {
    public let name: String
    /// The client's commit it started from, and the branch that was checked out there.
    public let base: CommitID
    public let baseBranch: String
    /// That branch's latest commit on the client, as last sent for a merge.
    public var target: CommitID?
    /// Set while its last commit has files a hook added and nobody has kept or undone it yet.
    public var hookAdditions: HookAdditions?

    public init(name: String, base: CommitID, baseBranch: String) {
        self.name = name
        self.base = base
        self.baseBranch = baseBranch
    }
}

/// Files hooks put in a commit beyond the ones the person chose.
public struct HookAdditions: Codable, Equatable, Hashable, Sendable {
    public let commit: CommitID
    /// What undoing goes back to.
    public let parent: CommitID
    /// All of them in the host's record, the first `listed` in a status.
    public var files: [String]
    public let count: Int

    public static let listed = 50

    public init(commit: CommitID, parent: CommitID, files: [String]) {
        self.commit = commit
        self.parent = parent
        self.files = files
        count = files.count
    }
}

/// A commit Pre made in the synced folder that the client doesn't have yet. Until it does, nothing is synced.
public struct SyncedCommit: Codable, Equatable, Hashable, Sendable {
    public let commit: CommitID
    /// Where HEAD was, which is the client's commit.
    public let parent: CommitID
    /// Files hooks added that nobody chose. The client then never takes the commit.
    public var additions: HookAdditions?
    /// The version both sides last had of each file that isn't `parent`'s, as `HostFile.version` names it. Of the files in the
    /// commit, and of those the host put back as `parent` has them, which the client's then become too.
    public let bases: [String: String]

    public init(commit: CommitID, parent: CommitID, additions: HookAdditions? = nil, bases: [String: String] = [:]) {
        self.commit = commit
        self.parent = parent
        self.additions = additions
        self.bases = bases
    }
}

/// What to know before committing in the synced folder.
public struct SyncedCommitCheck: Codable, Equatable, Sendable {
    /// Changed files that may hold secrets, by name or because they contain a private key.
    public let secrets: [String]
    /// The host's checkout has hooks that `git commit` runs.
    public let hasHooks: Bool
    /// The changed files that the client may have edited too, without line counts. Empty when it didn't name its own.
    public let overlaps: [HostChangeList.Entry]

    public init(secrets: [String], hasHooks: Bool, overlaps: [HostChangeList.Entry] = []) {
        self.secrets = secrets
        self.hasHooks = hasHooks
        self.overlaps = overlaps
    }
}

/// How a commit on a host went, once its checks passed and Git and the hooks ran.
public struct HostCommitResult: Codable, Equatable, Sendable {
    /// nil when a hook or Git stopped it, or it was canceled in time. What the hooks changed and staged is still there.
    public let commit: CommitID?
    /// What was printed when no commit was made.
    public let output: String
    public let isCanceled: Bool
    public let additions: HookAdditions?

    public init(commit: CommitID?, output: String = "", isCanceled: Bool = false, additions: HookAdditions? = nil) {
        self.commit = commit
        self.output = output
        self.isCanceled = isCanceled
        self.additions = additions
    }
}

/// A worktree on a host that runs go to, by the branch it was made with.
public struct ChosenWorktree: Codable, Hashable, Sendable {
    /// The host's record, new for every worktree.
    public let id: String
    public let branch: String

    public init(id: String, branch: String) {
        self.id = id
        self.branch = branch
    }
}

/// A worktree made for a branch, ready for runs.
public struct HostWorktree: Codable, Equatable, Sendable {
    public let worktree: Worktree
    public let path: String
    public let branch: WorktreeBranch

    public init(worktree: Worktree, path: String, branch: WorktreeBranch) {
        self.worktree = worktree
        self.path = path
        self.branch = branch
    }
}

/// What merging a worktree with the client's branch it started from does.
public struct HostMergeCheck: Codable, Equatable, Sendable {
    /// The worktree's latest commit, which was checked.
    public let commit: CommitID
    /// Files that conflict. Empty when it merges cleanly.
    public let conflicts: [String]
    /// Something, such as an open terminal, keeps the worktree from being deleted.
    public let isInUse: Bool

    public init(commit: CommitID, conflicts: [String], isInUse: Bool) {
        self.commit = commit
        self.conflicts = conflicts
        self.isInUse = isInUse
    }
}

/// Who a commit made on a host is by.
public struct GitIdentity: Codable, Equatable, Sendable {
    public let name: String
    public let email: String

    public init(name: String, email: String) {
        self.name = name
        self.email = email
    }
}

/// A host's managed worktree as the host sees it now.
public struct ManagedWorktreeStatus: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let path: String
    public let label: String
    public let created: Date
    public var savedResults: [ProcessRunID] = []
    public var uses: [WorktreeUse]
    /// A run or a shell holds a lease on it.
    public var inUse: Bool
    /// Files that differ from the approved baseline (from the last commit there, for a worktree on
    /// its own branch), or nil when they couldn't be read.
    public var changedFiles: Int?
    /// Chats, tasks or settings someone saved in its `.pre/`.
    public var hasSavedState = false
    /// Commits were made in it, or its HEAD moved.
    public var headMoved: Bool
    /// The workspace's synced folder, which follows the client's files.
    public var isSyncedFolder = false
    /// The branch it was made with, or nil for the synced folder and idle folders.
    public var branch: WorktreeBranch?
    /// The branch checked out in it now, or nil when HEAD is detached. Only read with `branch`.
    public var currentBranch: String?
    public var head: CommitID?
    /// Its own branch's last commit, whatever is checked out. Only read with `branch`.
    public var tip: CommitID?
    /// Commits there that neither its starting commit nor the client's branch, as last sent, has.
    public var newCommits = 0
    /// Files still to resolve in a merge in progress there, or nil without one.
    public var conflicts: [String]?
    /// Git and its hooks are making a commit there now.
    public var isCommitting = false
    /// An emptied folder kept for the next worktree.
    public var isIdle = false
    /// Why Pre can't vouch that it owns this copy. It is then never changed or removed.
    public var problem: String?

    public init(id: String, path: String, label: String, created: Date,
                uses: [WorktreeUse] = [], inUse: Bool = false,
                changedFiles: Int? = nil, headMoved: Bool = false, problem: String? = nil) {
        self.id = id
        self.path = path
        self.label = label
        self.created = created
        self.uses = uses
        self.inUse = inUse
        self.changedFiles = changedFiles
        self.headMoved = headMoved
        self.problem = problem
    }

    /// Someone checked out something else in it. Commits and deleting wait until that's settled.
    public var isOnOtherBranch: Bool { branch != nil && problem == nil && currentBranch != branch?.name }

    /// Nothing in it would be missed: no changes, nobody using it.
    public var isDisposable: Bool {
        problem == nil && !inUse && changedFiles == 0 && !hasSavedState && !headMoved
    }

    /// "In use · 2 changed files", for a row or a terminal listing.
    public var summary: String {
        if let problem { return problem }
        var parts: [String] = []
        if inUse { parts.append("In use") }
        switch changedFiles {
        case nil: parts.append("Changes unknown")
        case 0?: if !headMoved && !hasSavedState { parts.append("No changes") }
        case 1?: parts.append("1 changed file")
        case let count?: parts.append("\(count) changed files")
        }
        if hasSavedState { parts.append("Saved chats or settings") }
        if branch != nil {
            if newCommits > 0 { parts.append(newCommits == 1 ? "1 new commit" : "\(newCommits) new commits") }
            if conflicts != nil { parts.append("Merge in progress") }
            if isOnOtherBranch { parts.append(currentBranch.map { "Now on \($0)" } ?? "On no branch") }
        } else if headMoved { parts.append("HEAD moved") }
        return parts.joined(separator: " · ")
    }
}
