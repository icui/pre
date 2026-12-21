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

    public init(id: String, parents: [String], subject: String) {
        self.id = id
        self.parents = parents
        self.subject = subject
    }
}

/// One commit's parents and full message.
public struct GitCommitDetail: Equatable, Sendable {
    public var id: String
    public var parents: [String]
    /// The whole message, trimmed of surrounding whitespace.
    public var message: String

    public init(id: String, parents: [String], message: String) {
        self.id = id
        self.parents = parents
        self.message = message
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
    func history(limit: Int) async throws -> [GitHistoryEntry]
    /// Staged (HEAD to index) or unstaged (index to worktree) changes, without rename detection.
    func diff(staged: Bool) async throws -> [GitFileDiff]
    /// One file's patch as `git diff` prints it, for staging or discarding single hunks
    /// (`GitHunkPatch`). Empty when the file has no change on that side.
    func patch(_ path: String, staged: Bool) async throws -> Data
    func branches() async throws -> [GitBranchInfo]
    func remotes() async throws -> [String]
    /// A commit's parents and message; `id` may be any revision, such as `HEAD`.
    func commitDetail(_ id: String) async throws -> GitCommitDetail
    func conflicts() async throws -> [GitConflict]
    /// Added and removed lines per path for staged or unstaged changes; binary files are left out.
    func lineStats(staged: Bool) async throws -> [String: GitLineStat]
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
    public func history() async throws -> [GitHistoryEntry] { try await history(limit: 100) }
    public func createBranch(_ name: String) async throws { try await createBranch(name, at: nil) }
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
