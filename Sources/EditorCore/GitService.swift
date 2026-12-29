import Foundation

// The Git service both clients use (plan step 7): structured results for the operations the
// Git contract (step 26) defines, independent of how a backend produces them. Host Git
// (`HostGitService`, Mac and Pre Server) and embedded Git (`EmbeddedGitService` in PreGit,
// local iPad) implement it; `pre-git-contract` runs its cases through these adapters.

/// One commit in history, newest first.
public struct GitHistoryEntry: Equatable, Sendable {
    public var id: String
    public var parents: [String]
    public var subject: String
    /// The author's name and date.
    public var author: String
    public var date: Date

    public init(id: String, parents: [String], subject: String, author: String, date: Date) {
        self.id = id
        self.parents = parents
        self.subject = subject
        self.author = author
        self.date = date
    }
}

/// What a diff pane shows, as `git diff` or `git show` prints it (`GitService.displayPatch`).
/// Renames are detected; `original` is a rename's source path as status reports it.
public enum GitPatchSource: Equatable, Sendable {
    /// HEAD to the index.
    case staged(String, original: String?)
    /// The index to the worktree.
    case unstaged(String, original: String?)
    /// An untracked file as a new file.
    case untracked(String)
    /// Everything since HEAD, staged or not; an untracked file, or any file before the first
    /// commit, as a new file.
    case sinceHead(String, original: String?, untracked: Bool)
    /// A commit's header, message and changes against its first parent.
    case commit(String)
    /// One file's committed changes on the branch since its merge base with `base`, a full
    /// refname (`git diff base...HEAD`), or on `branch`, any commit or ref, instead of HEAD.
    case branch(String, original: String?, base: String, branch: String = "HEAD")
}

/// A local or remote-tracking branch as a full refname, with the commit it points to.
public struct GitBranchRef: Equatable, Sendable {
    public var name: String
    public var commit: String

    public init(name: String, commit: String) {
        self.name = name
        self.commit = commit
    }
}

/// Branch Changes: what HEAD's commits change since their merge base with a base ref.
public struct GitBranchComparison: Equatable, Sendable {
    /// The base's commit, so a caller can tell when the base moved.
    public var baseCommit: String
    /// Files from the merge base to HEAD, renames detected, in path order.
    public var files: [GitBranchDiff.File]
    /// Line counts by new path, binary files left out.
    public var stats: [String: GitLineStat]
    /// Commits in `base..HEAD`.
    public var commitCount: Int

    public init(baseCommit: String, files: [GitBranchDiff.File], stats: [String: GitLineStat], commitCount: Int) {
        self.baseCommit = baseCommit
        self.files = files
        self.stats = stats
        self.commitCount = commitCount
    }
}

/// One commit's parents, author and full message.
public struct GitCommitDetail: Equatable, Sendable {
    public var id: String
    public var parents: [String]
    /// The whole message, trimmed of surrounding whitespace.
    public var message: String
    /// `Name <email>`.
    public var author: String
    /// The author date.
    public var date: Date

    public init(id: String, parents: [String], message: String, author: String, date: Date) {
        self.id = id
        self.parents = parents
        self.message = message
        self.author = author
        self.date = date
    }
}

/// A whole change set, for chat context and commit-message drafting (`GitService.summary`).
public enum GitSummarySource: Equatable, Sendable {
    /// HEAD to the index; before the first commit, the whole index.
    case staged
    /// HEAD to the worktree for tracked files; before the first commit, the same as `staged`.
    case sinceHead
    /// HEAD's first parent (nothing for a root commit) to the index, or to the worktree for
    /// tracked files: what amending HEAD would commit.
    case sinceParent(staged: Bool)
    /// A commit against its first parent (nothing for a root commit).
    case commit(String)
    /// One commit's tree to another's.
    case commits(from: String, to: String)
}

/// The files a change set touches, renames detected, and its patch with one line of context.
public struct GitChangeSummary: Equatable, Sendable {
    /// In path order; untracked files are never included.
    public var files: [GitBranchDiff.File]
    public var patch: Data

    public init(files: [GitBranchDiff.File], patch: Data) {
        self.files = files
        self.patch = patch
    }
}

public struct GitDiffHunk: Equatable, Sendable {
    public var oldStart: Int, oldLines: Int, newStart: Int, newLines: Int
    /// Each line with its origin (` `, `+` or `-`) and without its newline.
    public var lines: [String]

    public init(oldStart: Int, oldLines: Int, newStart: Int, newLines: Int, lines: [String]) {
        self.oldStart = oldStart
        self.oldLines = oldLines
        self.newStart = newStart
        self.newLines = newLines
        self.lines = lines
    }
}

/// One file's staged or unstaged change. Binary files have no hunks, and neither do mode-only changes.
public struct GitFileDiff: Equatable, Sendable {
    public var path: String
    public var binary: Bool
    public var hunks: [GitDiffHunk]

    public init(path: String, binary: Bool, hunks: [GitDiffHunk]) {
        self.path = path
        self.binary = binary
        self.hunks = hunks
    }

    /// One file's `git diff` patch as hunks. Lines are classified by hunk state, so `--- x`
    /// inside a hunk is a removed line; Git's "\ No newline" markers are left out.
    public init(path: String, patch: Data) {
        self.init(path: path, binary: false, hunks: [])
        let text = String(decoding: patch, as: UTF8.self)
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if hunks.isEmpty, line.hasPrefix("Binary files ") || line == "GIT binary patch" { binary = true }
            if line.hasPrefix("@@ ") {
                let ranges = line.split(separator: " ").dropFirst().prefix(2).map { range in
                    let numbers = range.dropFirst().split(separator: ",").compactMap { Int($0) }
                    return (numbers.first ?? 0, numbers.count > 1 ? numbers[1] : 1)
                }
                guard ranges.count == 2 else { continue }
                hunks.append(GitDiffHunk(oldStart: ranges[0].0, oldLines: ranges[0].1,
                                         newStart: ranges[1].0, newLines: ranges[1].1, lines: []))
            } else if !hunks.isEmpty, let first = line.first, " +-".contains(first) {
                hunks[hunks.count - 1].lines.append(String(line))
            }
        }
    }
}

public struct GitBranchInfo: Equatable, Sendable {
    public var name: String
    /// The upstream's short name, such as `origin/main`.
    public var upstream: String?
    public var isHead: Bool

    public init(name: String, upstream: String?, isHead: Bool) {
        self.name = name
        self.upstream = upstream
        self.isHead = isHead
    }
}

/// One side of an unmerged path: index stage 1 (base), 2 (ours) or 3 (theirs).
public struct GitConflictSide: Equatable, Sendable {
    public var stage: Int
    /// Octal, such as `100644`.
    public var mode: String
    public var id: String

    public init(stage: Int, mode: String, id: String) {
        self.stage = stage
        self.mode = mode
        self.id = id
    }
}

public struct GitConflict: Equatable, Sendable {
    public var path: String
    public var sides: [GitConflictSide]

    public init(path: String, sides: [GitConflictSide]) {
        self.path = path
        self.sides = sides
    }
}

/// Which side of a conflict to take for a whole file.
public enum GitConflictChoice: Sendable {
    /// Index stage 2: the current branch (in a rebase, the history being rebased onto).
    case ours
    /// Index stage 3: the branch being merged (in a rebase, the commit being replayed).
    case theirs
}

/// What a commit takes in, resolved from the commit box (`CommitPlan.request`).
public struct GitCommitRequest: Equatable, Sendable {
    /// `staged`, `tracked` (edits and deletions to tracked files) or `all` (new files too); never `automatic`.
    public var scope: CommitScope
    public var amend: Bool
    public var signOff: Bool
    public var skipHooks: Bool

    public init(scope: CommitScope = .staged, amend: Bool = false, signOff: Bool = false, skipHooks: Bool = false) {
        self.scope = scope
        self.amend = amend
        self.signOff = signOff
        self.skipHooks = skipHooks
    }
}

public enum GitServiceError: Error, Equatable, LocalizedError, CustomStringConvertible {
    /// Refused before writing because of a limitation the backend reports; nothing changed.
    case refused(String)
    /// Git ran and failed; the message is Git's own.
    case failed(String)
    /// This backend doesn't offer the operation.
    case unsupported(String)
    /// `deleteBranch` without `force`: the branch has commits that aren't merged.
    case unmerged(String)
    /// `push` without `force`: the remote has commits this branch lacks, so Pull or Force Push.
    case pushRejected(String)
    /// `removeWorktree` without `force`: the worktree has modified or untracked files.
    case dirty(String)

    public var message: String {
        switch self {
        case .refused(let m), .failed(let m), .unsupported(let m), .unmerged(let m), .pushRejected(let m), .dirty(let m): m
        }
    }

    public var description: String { message }
    public var errorDescription: String? { message }
}

/// Git for one repository. Paths are repository-relative and literal (no pathspec patterns).
/// Writes throw `GitServiceError`; a refused or failed write leaves the repository as it was.
public protocol GitService: Sendable {
    /// The repository's working tree root.
    var root: URL { get }

    /// Repository features this backend can't honor, found without writing. Writes they would
    /// bypass are refused with the same text.
    func limitations() async -> [String]

    /// Branch, HEAD, upstream and per-path index and worktree state, as porcelain v2 reports it.
    func status() async throws -> GitStatus
    /// The merge, rebase or cherry-pick Git stopped in, if any.
    func operation() async throws -> GitOperation?
    /// Commits from HEAD, newest first, skipping the first `skip`; with `path`, only commits
    /// that change it (a file or directory). Empty on an unborn branch.
    func history(limit: Int, skip: Int, path: String?) async throws -> [GitHistoryEntry]
    /// Staged (HEAD to index) or unstaged (index to worktree) changes, without rename detection.
    func diff(staged: Bool) async throws -> [GitFileDiff]
    /// One file's patch as `git diff` prints it, for staging or discarding single hunks
    /// (`GitHunkPatch`). Empty when the file has no change on that side.
    func patch(_ path: String, staged: Bool) async throws -> Data
    /// The patch a diff or commit pane shows. Empty when there is no difference.
    func displayPatch(_ source: GitPatchSource) async throws -> Data
    func branches() async throws -> [GitBranchInfo]
    func remotes() async throws -> [String]
    /// Local and remote-tracking branches with their commits, without `<remote>/HEAD`, in refname order.
    func branchRefs() async throws -> [GitBranchRef]
    /// The full refname `refs/remotes/<remote>/HEAD` points to, if it exists.
    func remoteHead(_ remote: String) async throws -> String?
    /// Branch Changes of `branch`, `HEAD` or any commit or ref, against `base`, a full refname or a commit.
    func compareBranch(base: String, branch: String) async throws -> GitBranchComparison
    /// A commit's parents, author and message; `id` may be any revision, such as `HEAD`.
    func commitDetail(_ id: String) async throws -> GitCommitDetail
    /// A whole change set's files and compact patch, for chat context and drafting.
    func summary(_ source: GitSummarySource) async throws -> GitChangeSummary
    func conflicts() async throws -> [GitConflict]
    /// Added and removed lines per path for staged or unstaged changes; binary files are left out.
    func lineStats(staged: Bool) async throws -> [String: GitLineStat]
    /// The files among `paths` that aren't tracked because an ignore rule covers them.
    func ignored(_ paths: Set<String>) async throws -> Set<String>
    /// The message Git prepared for a merge in progress (`MERGE_MSG` without `#` lines), if any.
    func mergeMessage() async throws -> String?

    /// Stages whole files as they are on disk, deletions and untracked files included.
    /// Staging a conflicted file marks it resolved.
    func stage(_ changes: [GitChange]) async throws
    /// Puts files' index entries back to HEAD (or removes them before the first commit); the worktree stays.
    func unstage(_ changes: [GitChange]) async throws
    /// Applies a one-file patch to the index only, like `git apply --cached [-R]`.
    func applyToIndex(_ patch: Data, reverse: Bool) async throws
    /// Reverses a one-file patch in the worktree only, like `git apply -R`; staged work stays.
    func discardHunk(_ patch: Data) async throws
    /// Commits and returns the new HEAD. The message gets Git's `--cleanup=whitespace`, and a
    /// merge in progress concludes. When Git reports a failure but HEAD moved to a new commit
    /// anyway (an interrupted run), that commit is returned rather than inviting a second one.
    func commit(_ message: String, _ request: GitCommitRequest) async throws -> String
    /// Moves the branch back to `previous` keeping the commit's changes staged, or back to
    /// unborn when `previous` is nil (undoing the first commit).
    func undoCommit(previous: String?) async throws
    /// Stages and writes `commit`'s files over the index and worktree, so committing undoes
    /// everything since without rewriting history.
    func revertTo(_ commit: String) async throws
    /// Creates a branch at `startPoint` (HEAD when nil) and switches to it, keeping local changes.
    func createBranch(_ name: String, at startPoint: String?) async throws
    /// Throws `unmerged` when the branch has unmerged commits and `force` is off.
    func deleteBranch(_ name: String, force: Bool) async throws
    /// Merges a branch into the current one; conflicts leave a merge in progress.
    func merge(_ branch: String) async throws
    /// Applies a commit (or branch tip) onto the current branch; conflicts leave a cherry-pick in progress.
    func cherryPick(_ ref: String) async throws
    /// Switches to a local branch; refused when local changes would be overwritten.
    func switchBranch(_ name: String) async throws
    /// Puts tracked files back to their index content; staged work survives. Untracked files
    /// are skipped: callers move them to the Trash themselves.
    func discard(_ changes: [GitChange]) async throws
    func abortOperation() async throws
    /// Replaces a conflicted file with one side's version. Taking the side that deleted the
    /// file removes it. The file stays unmerged until it's staged (Mark Resolved).
    func takeConflictSide(_ change: GitChange, _ choice: GitConflictChoice) async throws
    /// Continues a rebase or cherry-pick. A merge concludes with `commit`.
    func continueOperation() async throws

    /// Fetches every remote, pruning deleted branches.
    func fetch() async throws
    /// Pulls into the current branch, merging unless the user chose how pull reconciles.
    func pull() async throws
    /// Pushes the current branch, publishing it to `origin` (or the only remote) when it has no
    /// upstream. Throws `pushRejected` when the remote is ahead and `force` is off; `force`
    /// uses `--force-with-lease`. When Git reports a failure but the remote already has HEAD
    /// (an interrupted run), the push counts as done.
    func push(force: Bool) async throws
}

/// Linked worktrees: a host Git feature outside the contract, so only `HostGitService` has it.
/// Paths are absolute.
public protocol GitWorktrees: Sendable {
    /// The main checkout first, then linked worktrees.
    func worktrees() async throws -> [GitWorktree]
    func addWorktree(destination: String, mode: GitWorktree.CreateMode, lockReason: String?) async throws
    /// Throws `dirty` when the worktree has modified or untracked files and `force` is off.
    func removeWorktree(path: String, force: Bool) async throws
    func lockWorktree(path: String, reason: String?) async throws
    func unlockWorktree(path: String) async throws
    /// Removes administrative files left by worktrees deleted outside Git.
    func pruneWorktrees() async throws
}

extension GitService {
    public func history(limit: Int = 100) async throws -> [GitHistoryEntry] { try await history(limit: limit, skip: 0, path: nil) }
    public func createBranch(_ name: String) async throws { try await createBranch(name, at: nil) }

    /// Stages and commits only retrieved files. Refuses, staging nothing,
    /// when one of them is ignored, since status leaves it out.
    public func commit(paths: Set<String>, message: String, signOff: Bool, skipHooks: Bool) async throws -> String {
        let ignored = try await ignored(paths).sorted()
        guard ignored.isEmpty else {
            throw GitServiceError.refused("Git ignores \(ignored.prefix(5).joined(separator: ", "))\(ignored.count > 5 ? " and \(ignored.count - 5) more" : "") on this device.")
        }
        let changedIndex = GitServiceError.refused("Staged changes appeared. Review them before committing.")
        let changes = try await status().changes
        guard !changes.contains(where: { $0.index != "." && $0.index != "?" }) else { throw changedIndex }
        try await stage(changes.filter { paths.contains($0.path) && $0.worktree != "." })
        let staged = try await status().changes.filter { $0.index != "." && $0.index != "?" }
        guard staged.allSatisfy({ paths.isSuperset(of: $0.paths(side: $0.index)) }) else { throw changedIndex }
        guard !staged.isEmpty else {
            throw GitServiceError.failed("There’s nothing to commit. The files match the last commit.")
        }
        return try await commit(message, GitCommitRequest(scope: .staged, signOff: signOff, skipHooks: skipHooks))
    }
}

extension GitServiceError {
    /// Switching, pulling or undoing now could put a remote commit on the wrong branch.
    public static let committingRemoteChanges = refused("Remote changes are being committed. Try again when that finishes.")
}

/// Names and revisions Git would read as options are refused before any backend sees them.
public enum GitName {
    public static func checked(_ value: String, _ what: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, !value.hasPrefix("-") else { throw GitServiceError.failed("“\(value)” is not a valid \(what).") }
        return value
    }
}

extension GitChange {
    /// Paths a whole-file action on this side needs: both halves of a rename.
    public func paths(side: Character) -> [String] {
        guard side == "R", let original else { return [path] }
        return [original, path]
    }
}
