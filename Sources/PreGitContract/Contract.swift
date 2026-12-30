import EditorCore
import Foundation

// The Git contract's cases (plan step 26). Each case names a fixture scenario from
// scripts/git-fixtures.sh, one read or write, and what must hold afterwards. Required cases
// are what both backends must do; a case with a `feature` is optional and passes for a backend
// that reports the limitation before writing and leaves the repository unchanged.
// Cases and their reasoning: .agents/skills/source-control/references/git-contract.md.

enum ReadKind: Equatable, Sendable {
    case status, history, stagedDiff, unstagedDiff, branches, conflicts, lineStats, mergeMessage
    /// Which of these paths are untracked because of an ignore rule.
    case ignored([String])
    /// Commits from HEAD after skipping some, optionally only those changing one path.
    case historyPage(skip: Int, limit: Int, path: String?)
    /// What diff and commit panes show, one patch after another.
    case displayPatches([GitPatchSource])
    /// Branch refs, the remote's default branch and Branch Changes against `base`.
    case branchComparison(remote: String?, base: String, branch: String = "HEAD")
    /// Whole change sets for chat context and commit-message drafting.
    case summaries([GitSummarySource])
}

indirect enum WriteOp: Sendable {
    case stage([String])
    case unstage([String])
    case stageHunk(String, Int)
    case unstageHunk(String, Int)
    /// Reverses one unstaged hunk in the worktree; the index stays.
    case discardHunk(String, Int)
    /// Takes one side of a conflicted file (true for ours).
    case takeSide(String, Bool)
    case commit(String, CommitScope)
    /// A commit with the commit box's Amend, Sign Off and Skip Hooks.
    case commitRequest(String, GitCommitRequest)
    case createBranch(String)
    /// Creates a branch at a revision and switches to it.
    case createBranchAt(String, String)
    case merge(String)
    case cherryPick(String)
    /// A merge or cherry-pick that must stop on a conflict, in progress; a merge gives its message.
    case mergeConflict(String)
    case cherryPickConflict(String)
    /// The index and tracked files as they were at a revision.
    case revertTo(String)
    case switchBranch(String)
    case discard([String])
    /// The tracked worktree as a private-ref commit, plus the staged tree; the live index stays as it was.
    case snapshot
    /// Abort or continue the merge, rebase or cherry-pick in progress.
    case abort
    case continueOperation
    /// `fetch --all --prune`, `pull` (merging) and `push` through the service.
    case fetch
    case cloneBundle
    case pull
    case push(force: Bool)
    /// A pull that must stop on a conflict with a merge in progress; the value is the merge
    /// message Changes prefills.
    case pullConflict
    /// A pull that must fail without merging anything (an upstream deleted on the server).
    case pullRefused
    /// A write that must be refused; the state comparison shows it changed nothing.
    case mustFail(WriteOp)
    /// Done by the harness itself, identically for every backend.
    case writeFile(String, String)
    case removeFile(String)
    /// Host Git in the repository itself, to set up a case.
    case repoGit([String])
    /// Host Git in the bare `<scenario>-origin.git` beside the repository (another collaborator).
    case originGit([String])
    /// Commits `text` as `path` on the origin's main branch from a scratch clone, as someone else pushing.
    case originCommit(path: String, text: String, message: String)
    /// The origin's refs, as a value.
    case originRefs
    /// A host's worktree on branch `quiet-harbor` that starts at this repository's HEAD, and its commits coming back here.
    case returnCommits([ReturnStep])
    /// Commits made on a host's `main` or `side`, taken onto the branch of that name here by `BranchTransferGit`.
    case takeCommits([ReturnStep])
    case sequence([WriteOp])

    var isSnapshot: Bool {
        if case .snapshot = self { return true }
        if case .sequence(let ops) = self { return ops.contains { $0.isSnapshot } }
        return false
    }
}

enum ReturnStep: Sendable {
    /// Commits `text` as `path` in the worktree.
    case commit(String, String)
    /// Commits a file of this many bytes that can't be compressed.
    case commitBinary(String, Int)
    /// Host Git in the worktree.
    case host([String])
    /// Host Git here.
    case here([String])
    /// Writes a file here without committing it.
    case hereFile(String, String)
    /// Brings the worktree's commit here, as `HostSync` does after a list.
    case bring
    /// The same with only part of the transfer, which must fail and leave every ref as it was.
    case bringCut
    /// Merges the host's commit into the branch here.
    case mergeHost
    /// Merges a branch that's here.
    case mergeBranch(String)
    /// How the worktree's commit and local branch stand against HEAD here, before a merge.
    case compare
    /// Points the local branch to the worktree's rewritten commit.
    case takeRewritten
    /// Deletes the local branch, as after a merge.
    case deleteBranch
}

enum Action: Sendable {
    case read(ReadKind)
    case write(WriteOp)
}

enum Expectation: Sendable {
    case succeeds
    /// Must fail and leave the repository exactly as it was.
    case fails
}

struct ContractCase: Sendable {
    let id: String
    let scenario: String
    /// nil for required behavior; otherwise the optional feature, such as `hooks`.
    let feature: String?
    let expect: Expectation
    let action: Action
    /// The step that exercises this case instead (network transport).
    let deferredTo: String?

    init(_ id: String, _ scenario: String, feature: String? = nil, expect: Expectation = .succeeds,
         _ action: Action, deferredTo: String? = nil) {
        self.id = id
        self.scenario = scenario
        self.feature = feature
        self.expect = expect
        self.action = action
        self.deferredTo = deferredTo
    }
}

/// How a backend answers an operation it can't perform.
enum ContractError: Error, CustomStringConvertible {
    /// The backend doesn't implement this yet.
    case notImplemented(String)
    /// Refused before writing because of a reported limitation.
    case refused(String)
    case failed(String)

    var description: String {
        switch self {
        case .notImplemented(let m): "not implemented: \(m)"
        case .refused(let m): "refused: \(m)"
        case .failed(let m): m
        }
    }
}

protocol GitContractBackend: Sendable {
    var name: String { get }
    /// Limitations found before any write, as text; empty when the backend can honor everything.
    func limitations(_ repo: URL) async -> [String]
    func read(_ kind: ReadKind, _ repo: URL) async throws -> [String]
    /// Performs one backend operation (never `.sequence`, `.writeFile` or `.removeFile`) and
    /// returns any values it produced, such as the snapshot commit.
    func perform(_ op: WriteOp, _ repo: URL) async throws -> [String]
}

enum Fixed {
    /// Every operation's author and committer date: 2026-01-02T00:00:00Z.
    static let date = Date(timeIntervalSince1970: 1_767_312_000)
    static let name = "Pre Fixture"
    static let email = "fixture@pre.invalid"
    /// Messages go through Git's `--cleanup=whitespace`: surrounding blank lines, trailing
    /// spaces and repeated blank lines go; a leading `#` line stays.
    static let message = "\n  Contract commit  \n\n\n#123 keeps its hash line   \n\n"
}

private func lines(_ count: Int, replacing: [Int: String] = [:]) -> String {
    (1...count).map { replacing[$0] ?? "line \($0)" }.joined(separator: "\n") + "\n"
}

let contractCases: [ContractCase] = [
    // Status: every scenario, including those with optional features.
    .init("unborn.status", "unborn", .read(.status)),
    .init("partial.status", "partial", .read(.status)),
    .init("renames.status", "renames", .read(.status)),
    .init("paths.status", "paths", .read(.status)),
    .init("merge-conflict.status", "merge-conflict", .read(.status)),
    .init("rebase-conflict.status", "rebase-conflict", .read(.status)),
    .init("detached.status", "detached", .read(.status)),
    .init("remote.status", "remote", .read(.status)),
    .init("branches.status", "branches", .read(.status)),
    .init("locked.status", "locked", .read(.status)),
    .init("hooks.status", "hooks", .read(.status)),
    .init("lfs.status", "lfs", feature: "lfs", .read(.status)),
    .init("submodule.status", "submodule", feature: "submodules", .read(.status)),
    .init("reftable.status", "reftable", feature: "reftable", .read(.status)),
    .init("sha256.status", "sha256", feature: "sha256", .read(.status)),

    // History.
    .init("unborn.history", "unborn", .read(.history)),
    .init("merge-conflict.history", "merge-conflict", .read(.history)),
    .init("remote.history", "remote", .read(.history)),
    .init("detached.history", "detached", .read(.history)),
    .init("remote.history-page", "remote", .read(.historyPage(skip: 1, limit: 2, path: nil))),
    .init("detached.file-history", "detached", .read(.historyPage(skip: 0, limit: 10, path: "file1.txt"))),
    .init("paths.directory-history", "paths", .read(.historyPage(skip: 0, limit: 10, path: "日本語"))),

    // What diff and commit panes show.
    .init("partial.display", "partial", .read(.displayPatches([.staged("file.txt", original: nil),
                                                                 .unstaged("file.txt", original: nil),
                                                                 .sinceHead("file.txt", original: nil, untracked: false)]))),
    .init("renames.display", "renames", .read(.displayPatches([.staged("new-name.txt", original: "old-name.txt"),
                                                                 .staged("moved/renamed.txt", original: "moved.txt"),
                                                                 .sinceHead("moved/renamed.txt", original: "moved.txt", untracked: false),
                                                                 .unstaged("kept-deleted.txt", original: nil),
                                                                 .staged("mode.sh", original: nil),
                                                                 .unstaged("mode.sh", original: nil),
                                                                 .untracked("untracked.txt"),
                                                                 .sinceHead("untracked.txt", original: nil, untracked: true)]))),
    .init("unborn.display", "unborn", .read(.displayPatches([.staged("a.txt", original: nil),
                                                               .sinceHead("a.txt", original: nil, untracked: false),
                                                               .untracked("dir/nested.txt")]))),
    .init("paths.display", "paths", .read(.displayPatches([.unstaged("tab\there.txt", original: nil),
                                                             .unstaged("quote\"and\\back.txt", original: nil),
                                                             .unstaged("glob*[x]?.txt", original: nil),
                                                             .unstaged("binary.bin", original: nil),
                                                             .unstaged("link", original: nil),
                                                             .commit("HEAD")]))),
    .init("branch-diff.display", "branch-diff", .read(.displayPatches([.branch("new-name.txt", original: "old-name.txt", base: "refs/heads/main"),
                                                                       .branch("shared.txt", original: nil, base: "refs/heads/main"),
                                                                       .branch("gone.txt", original: nil, base: "refs/heads/main"),
                                                                       .branch("added file.txt", original: nil, base: "refs/heads/main"),
                                                                       .branch("main.txt", original: nil, base: "refs/heads/main")]))),
    .init("detached.display-commit", "detached", .read(.displayPatches([.commit("HEAD"), .commit("main")]))),

    // Whole change sets: chat context, commit-message drafting and committed chat reviews.
    .init("unborn.summary", "unborn", .read(.summaries([.staged, .sinceHead, .sinceParent(staged: true)]))),
    .init("partial.summary", "partial", .read(.summaries([.staged, .sinceHead, .sinceParent(staged: true),
                                                          .sinceParent(staged: false), .commit("HEAD")]))),
    .init("renames.summary", "renames", .read(.summaries([.staged, .sinceHead]))),
    .init("paths.summary", "paths", .read(.summaries([.sinceHead, .commit("HEAD")]))),
    .init("detached.summary", "detached", .read(.summaries([.commits(from: "main", to: "HEAD"), .commit("main")]))),

    // Branch Changes.
    .init("branch-diff.compare", "branch-diff", .read(.branchComparison(remote: nil, base: "refs/heads/main"))),
    .init("branch-diff.compare-other", "branch-diff", .read(.branchComparison(remote: nil, base: "refs/heads/feature~1", branch: "refs/heads/main"))),
    .init("remote.compare", "remote", .read(.branchComparison(remote: "origin", base: "refs/remotes/origin/main"))),
    .init("remote.compare-ahead", "remote", .read(.branchComparison(remote: nil, base: "refs/heads/feature"))),
    .init("detached.compare", "detached", .read(.branchComparison(remote: nil, base: "refs/heads/main"))),

    // Diffs as hunks.
    .init("unborn.staged-diff", "unborn", .read(.stagedDiff)),
    .init("partial.staged-diff", "partial", .read(.stagedDiff)),
    .init("partial.unstaged-diff", "partial", .read(.unstagedDiff)),
    .init("renames.staged-diff", "renames", .read(.stagedDiff)),
    .init("renames.unstaged-diff", "renames", .read(.unstagedDiff)),
    .init("paths.unstaged-diff", "paths", .read(.unstagedDiff)),
    .init("submodule.unstaged-diff", "submodule", feature: "submodules", .read(.unstagedDiff)),

    // Branches and conflicts.
    .init("branches.list", "branches", .read(.branches)),
    .init("remote.branches", "remote", .read(.branches)),
    .init("merge-conflict.conflicts", "merge-conflict", .read(.conflicts)),
    .init("rebase-conflict.conflicts", "rebase-conflict", .read(.conflicts)),

    // Whole-file and hunk staging.
    .init("unborn.stage-untracked", "unborn", .write(.stage(["untracked.txt", "dir/nested.txt"]))),
    .init("unborn.unstage", "unborn", .write(.unstage(["a.txt"]))),
    .init("partial.stage-hunk", "partial", .write(.stageHunk("file.txt", 0))),
    .init("partial.unstage-hunk", "partial", .write(.unstageHunk("file.txt", 0))),
    .init("partial.stage-file", "partial", .write(.stage(["other.txt"]))),
    .init("partial.unstage-file", "partial", .write(.unstage(["staged.txt"]))),
    .init("renames.stage-all", "renames", .write(.stage(["moved/renamed.txt", "kept-deleted.txt", "mode.sh", "untracked.txt"]))),
    .init("renames.unstage-rename", "renames", .write(.unstage(["new-name.txt"]))),
    .init("paths.stage-all", "paths", .write(.stage(["-dash.txt", "with space.txt", "tab\there.txt", "new\nline.txt",
                                                      "quote\"and\\back.txt", "glob*[x]?.txt", "caf\u{E9}.txt",
                                                      "deep/a/b/c/d.txt", "日本語/ファイル.txt", "binary.bin", "link"]))),
    .init("paths.stage-hunk", "paths", .write(.stageHunk("-dash.txt", 0))),
    // Quoted names in patch headers: stage the whole file, then unstage its hunk.
    .init("paths.unstage-hunk-quoted", "paths", .write(.sequence([.stage(["quote\"and\\back.txt", "tab\there.txt"]),
                                                                 .unstageHunk("quote\"and\\back.txt", 0),
                                                                 .unstageHunk("tab\there.txt", 0)]))),
    .init("locked.stage", "locked", expect: .fails, .write(.stage(["file.txt"]))),

    // Commits.
    .init("unborn.first-commit", "unborn", .write(.commit(Fixed.message, .staged))),
    .init("partial.commit-staged", "partial", .write(.commit(Fixed.message, .staged))),
    .init("renames.commit", "renames", .write(.commit(Fixed.message, .staged))),
    .init("paths.stage-commit", "paths", .write(.sequence([.stage(["glob*[x]?.txt", "new\nline.txt", "link"]),
                                                           .commit(Fixed.message, .staged)]))),
    .init("detached.commit", "detached", .write(.sequence([.stage(["file1.txt"]), .commit(Fixed.message, .staged)]))),
    // Commit box scopes: every tracked change (`commit --all`), or new files too (`add --all` first).
    .init("partial.commit-tracked", "partial", .write(.commit(Fixed.message, .tracked))),
    .init("renames.commit-all", "renames", .write(.commit(Fixed.message, .all))),
    .init("merge-conflict.commit-unresolved", "merge-conflict", expect: .fails, .write(.commit(Fixed.message, .staged))),
    .init("hooks.commit", "hooks", feature: "hooks", expect: .fails, .write(.commit(Fixed.message, .staged))),
    .init("lfs-clone.stage-commit", "lfs-clone", feature: "lfs", .write(.sequence([.stage(["asset.bin"]), .commit(Fixed.message, .staged)]))),
    .init("lfs.stage-commit", "lfs", feature: "lfs", .write(.sequence([.stage(["asset.bin", "readme.txt"]), .commit(Fixed.message, .staged)]))),
    .init("submodule.stage-commit", "submodule", feature: "submodules", .write(.sequence([.stage(["app.txt", "lib"]), .commit(Fixed.message, .staged)]))),
    .init("reftable.stage-commit", "reftable", feature: "reftable", .write(.sequence([.stage(["file.txt"]), .commit(Fixed.message, .staged)]))),
    .init("sha256.stage-commit", "sha256", feature: "sha256", .write(.sequence([.stage(["file.txt"]), .commit(Fixed.message, .staged)]))),

    // Amend keeps the author and parents; sign-off joins trailers already there and isn't repeated.
    .init("partial.amend-first", "partial", .write(.commitRequest(Fixed.message, GitCommitRequest(amend: true)))),
    .init("detached.amend", "detached", .write(.commitRequest(Fixed.message, GitCommitRequest(scope: .tracked, amend: true)))),
    .init("branches.amend-reword", "branches", .write(.commitRequest(Fixed.message, GitCommitRequest(amend: true)))),
    .init("merge-conflict.amend", "merge-conflict", expect: .fails, .write(.commitRequest(Fixed.message, GitCommitRequest(amend: true)))),
    .init("partial.sign-off", "partial", .write(.commitRequest(Fixed.message, GitCommitRequest(signOff: true)))),
    .init("partial.sign-off-trailers", "partial", .write(.sequence([
        .commitRequest("Subject\n\nBody\n\nReviewed-by: Someone <s@pre.invalid>\n", GitCommitRequest(signOff: true)),
        .commitRequest("Subject\n\nSigned-off-by: \(Fixed.name) <\(Fixed.email)>\n", GitCommitRequest(scope: .tracked, signOff: true)),
        .commitRequest("Amended: subject", GitCommitRequest(amend: true, signOff: true)),
        .commitRequest("Subject only", GitCommitRequest(amend: true, signOff: true)),
        .commitRequest("Subject\n\nBody\n\n# one\n\n# two\n", GitCommitRequest(amend: true, signOff: true))
    ]))),
    .init("hooks.commit-skip-hooks", "hooks", .write(.commitRequest(Fixed.message, GitCommitRequest(skipHooks: true)))),

    // Discard (worktree back to the index; staged work survives).
    .init("partial.discard", "partial", .write(.discard(["other.txt", "file.txt"]))),
    .init("partial.discard-hunk", "partial", .write(.discardHunk("file.txt", 0))),
    .init("paths.discard", "paths", .write(.discard(["quote\"and\\back.txt", "glob*[x]?.txt", "link"]))),

    // Branches.
    .init("branches.create", "branches", .write(.createBranch("feature/two"))),
    .init("detached.create-branch", "detached", .write(.createBranch("rescue"))),
    .init("branches.switch-refuses-overwrite", "branches", expect: .fails, .write(.switchBranch("two"))),
    .init("branches.switch", "branches", .write(.sequence([.discard(["shared.txt"]), .switchBranch("two")]))),

    .init("detached.create-branch-at", "detached", .write(.createBranchAt("earlier", "HEAD~1"))),
    .init("branches.create-at-refuses-overwrite", "branches", expect: .fails, .write(.createBranchAt("copy", "refs/heads/two"))),
    .init("branches.create-at-existing", "branches", expect: .fails, .write(.createBranchAt("two", "HEAD~1"))),

    // A resolved merge or rebase stays on its branch, even when the other branch has the same tip.
    .init("merge-conflict.branch-refused", "merge-conflict", .write(.sequence([
        .repoGit(["add", "-A"]), .repoGit(["branch", "same"]),
        .mustFail(.createBranchAt("copy", "HEAD")), .mustFail(.createBranch("copy")), .mustFail(.switchBranch("same"))
    ]))),
    .init("rebase-conflict.branch-refused", "rebase-conflict", .write(.sequence([
        .repoGit(["add", "-A"]), .repoGit(["branch", "same"]),
        .mustFail(.createBranchAt("copy", "HEAD")), .mustFail(.createBranch("copy")), .mustFail(.switchBranch("same"))
    ]))),

    // Merging and cherry-picking local branches.
    .init("branch-diff.merge", "branch-diff", .write(.merge("main"))),
    .init("branch-diff.merge-into-main", "branch-diff", .write(.sequence([.switchBranch("main"), .merge("feature")]))),
    .init("branch-diff.merge-up-to-date", "branch-diff", .write(.sequence([.merge("main"), .merge("main")]))),
    .init("branch-diff.merge-keeps-edits", "branch-diff", .write(.sequence([.writeFile("new-name.txt", "edited\n"), .merge("main")]))),
    .init("remote.merge-fast-forward", "remote", .write(.merge("feature"))),
    .init("detached.merge-fast-forward", "detached", .write(.merge("main"))),
    .init("merge-conflict.merge-stops", "merge-conflict", .write(.sequence([.abort, .mergeConflict("feature")]))),
    .init("rebase-conflict.merge-during-rebase", "rebase-conflict", expect: .fails, .write(.merge("main"))),
    .init("branch-diff.cherry-pick", "branch-diff", .write(.cherryPick("main"))),
    .init("rebase-conflict.cherry-pick-stops", "rebase-conflict", .write(.sequence([.abort, .cherryPickConflict("main")]))),
    .init("rebase-conflict.cherry-pick-continue", "rebase-conflict", .write(.sequence([
        .abort, .cherryPickConflict("main"),
        .writeFile("shared.txt", lines(6, replacing: [4: "line 4 resolved"])), .stage(["shared.txt"]), .continueOperation
    ]))),
    // With another comment character host Git keeps the picked message's `#` lines, as embedded always does.
    .init("rebase-conflict.cherry-pick-continue-hash", "rebase-conflict", .write(.sequence([
        .abort, .switchBranch("main"), .repoGit(["config", "core.commentChar", ";"]),
        .commitRequest("#123 Fix login\n\n#hash body", GitCommitRequest(amend: true)), .switchBranch("topic"),
        .cherryPickConflict("main"),
        .writeFile("shared.txt", lines(6, replacing: [4: "line 4 resolved"])), .stage(["shared.txt"]), .continueOperation
    ]))),
    .init("rebase-conflict.cherry-pick-abort", "rebase-conflict", .write(.sequence([.abort, .cherryPickConflict("main"), .abort]))),

    // Going back to a commit: the index and tracked files change, HEAD and untracked files don't.
    .init("branch-diff.revert-to", "branch-diff", .write(.revertTo("HEAD~2"))),
    .init("renames.revert-to", "renames", .write(.revertTo("HEAD"))),
    .init("detached.revert-to", "detached", .write(.revertTo("HEAD~1"))),

    // Conflicts.
    .init("merge-conflict.resolve-commit", "merge-conflict", .write(.sequence([
        .writeFile("both.txt", lines(6, replacing: [3: "line 3 resolved"])),
        .removeFile("modify-delete.txt"),
        .stage(["both.txt", "added-both.txt", "delete-modify.txt", "modify-delete.txt"]),
        .commit("Merge feature\n", .staged)
    ]))),
    .init("merge-conflict.abort", "merge-conflict", .write(.abort)),
    // Whole-file sides; taking the side that deleted a file removes it.
    .init("merge-conflict.take-sides", "merge-conflict", .write(.sequence([
        .takeSide("both.txt", true), .takeSide("delete-modify.txt", true), .takeSide("modify-delete.txt", false)
    ]))),
    .init("merge-conflict.merge-message", "merge-conflict", .read(.mergeMessage)),
    .init("partial.merge-message", "partial", .read(.mergeMessage)),

    // Ignore rules from .gitignore and .git/info/exclude; tracked, visible and missing files aren't ignored.
    .init("ignored.paths", "ignored", .read(.ignored(["tracked.log", "new.log", "local.txt", "dir/deep.txt", "dir/[a].txt", "visible.txt", "missing.log"]))),

    // Per-file line counts for the Changes list.
    .init("partial.line-stats", "partial", .read(.lineStats)),
    .init("renames.line-stats", "renames", .read(.lineStats)),
    .init("paths.line-stats", "paths", .read(.lineStats)),
    .init("rebase-conflict.continue", "rebase-conflict", .write(.sequence([
        .writeFile("shared.txt", lines(6, replacing: [4: "line 4 resolved"])),
        .stage(["shared.txt"]),
        .continueOperation
    ]))),
    .init("rebase-conflict.abort", "rebase-conflict", .write(.abort)),

    // Snapshots for remote runs: trees without touching the live index, kept under refs/pre/.
    .init("unborn.snapshot", "unborn", .write(.snapshot)),
    .init("partial.snapshot", "partial", .write(.snapshot)),
    .init("renames.snapshot", "renames", .write(.snapshot)),
    .init("paths.snapshot", "paths", .write(.snapshot)),
    .init("remote.snapshot", "remote", .write(.snapshot)),

    // Remotes over a local bare origin. Authentication, server identity and lost replies need a
    // network server: scripts/verify-ipad-git-remotes.sh checks those in the iPad simulator.
    .init("return.incremental", "branches", .write(.returnCommits([
        .commit("shared.txt", "host 1\n"), .bring, .commit("shared.txt", "host 1\nhost 2\n"), .commitBinary("big.bin", 3_000_000), .bring, .bring]))),
    .init("return.interrupted", "branches", .write(.returnCommits([
        .commit("shared.txt", "host 1\n"), .bring, .commitBinary("big.bin", 200_000), .bringCut, .bring]))),
    .init("return.local-commits", "branches", .write(.returnCommits([
        .commit("a.txt", "1\n"), .bring, .here(["update-ref", "refs/heads/quiet-harbor", "refs/heads/two"]), .bring, .commit("a.txt", "2\n"), .bring]))),
    .init("return.rewritten", "branches", .write(.returnCommits([
        .commit("a.txt", "1\n"), .bring, .host(["reset", "-q", "--hard", "HEAD~1"]), .commit("a.txt", "2\n"), .bring]))),
    .init("return.checked-out", "branches", .write(.returnCommits([
        .commit("a.txt", "1\n"), .bring, .here(["stash", "-q"]), .here(["switch", "-q", "quiet-harbor"]), .commit("a.txt", "2\n"), .bring,
        .here(["switch", "-q", "main"]), .bring]))),
    .init("return.checked-out-elsewhere", "branches", .write(.returnCommits([
        .commit("a.txt", "1\n"), .bring, .here(["worktree", "add", "-q", "../linked", "quiet-harbor"]), .commit("a.txt", "2\n"), .bring]))),
    .init("return.deleted-here", "branches", .write(.returnCommits([
        .commit("a.txt", "1\n"), .bring, .here(["branch", "-D", "quiet-harbor"]), .bring, .commit("a.txt", "2\n"), .bring]))),
    .init("return.name-taken", "branches", .write(.returnCommits([
        .here(["branch", "quiet-harbor", "refs/heads/two"]), .commit("a.txt", "1\n"), .bring]))),
    .init("return.merges-known-history", "branches", .write(.returnCommits([
        .commit("a.txt", "1\n"), .bring, .host(["merge", "-q", "--no-edit", "origin/two"]), .bring]))),
    .init("return.take-rewritten", "branches", .write(.returnCommits([
        .commit("a.txt", "1\n"), .bring, .host(["reset", "-q", "--hard", "HEAD~1"]), .commit("a.txt", "2\n"), .bring,
        .here(["stash", "-q"]), .here(["switch", "-q", "quiet-harbor"]), .takeRewritten, .here(["switch", "-q", "main"]), .takeRewritten, .bring,
        .here(["update-ref", "refs/heads/quiet-harbor", "refs/heads/two"]), .deleteBranch]))),
    .init("return.merge-and-delete", "branches", .write(.returnCommits([
        .commit("a.txt", "1\n"), .compare, .bring, .here(["stash", "-q"]), .here(["commit", "-q", "--allow-empty", "-m", "later"]), .compare,
        .here(["merge", "-q", "--no-edit", "quiet-harbor"]), .compare,
        .here(["worktree", "add", "-q", "../linked", "quiet-harbor"]), .deleteBranch,
        .here(["worktree", "remove", "../linked"]), .deleteBranch, .compare]))),
    .init("take.checked-out", "branches", .write(.takeCommits([
        .here(["stash", "-q"]), .bring, .commit("a.txt", "1\n"), .bring, .commit("a.txt", "2\n"), .bringCut, .bring]))),
    .init("take.keeps-other-edits", "branches", .write(.takeCommits([
        .here(["stash", "-q"]), .hereFile("mine.txt", "mine\n"), .hereFile("staged.txt", "mine\n"), .here(["add", "staged.txt"]), .commit("a.txt", "1\n"), .bring]))),
    .init("take.files-in-the-way", "branches", .write(.takeCommits([
        .here(["stash", "-q"]), .commit(".gitignore", "*.log\n"), .bring, .commit("ignored.log", "theirs\n"), .commit("new.txt", "theirs\n"), .commit("shared.txt", "theirs\n"),
        .hereFile("ignored.log", "mine\n"), .hereFile("new.txt", "mine\n"), .hereFile("shared.txt", "mine\n"), .bring]))),
    .init("take.diverged", "branches", .write(.takeCommits([
        .here(["stash", "-q"]), .here(["commit", "-q", "--allow-empty", "-m", "own"]), .commit("a.txt", "1\n"), .bring, .mergeHost]))),
    .init("take.conflict", "branches", .write(.takeCommits([
        .here(["stash", "-q"]), .hereFile("both.txt", "mine\n"), .here(["add", "both.txt"]), .here(["commit", "-q", "-m", "own"]), .commit("both.txt", "theirs\n"), .bring, .mergeHost]))),
    .init("take.merge-ignored-in-the-way", "branches", .write(.takeCommits([
        .here(["stash", "-q"]), .hereFile(".gitignore", "*.log\n"), .here(["add", ".gitignore"]), .here(["commit", "-q", "-m", "own"]), .hereFile("own.log", "mine\n"),
        .commit("own.log", "theirs\n"), .bring, .mergeHost]))),
    .init("take.branch-ignored-in-the-way", "branches", .write(.takeCommits([
        .here(["stash", "-q"]), .here(["switch", "-q", "-c", "adds"]), .hereFile("own.log", "theirs\n"), .here(["add", "own.log"]), .here(["commit", "-q", "-m", "adds"]),
        .here(["switch", "-q", "main"]), .hereFile(".gitignore", "*.log\n"), .here(["add", ".gitignore"]), .here(["commit", "-q", "-m", "own"]),
        .hereFile("own.log", "mine\n"), .mergeBranch("adds")]))),
    .init("take.fast-forward-ignored-in-the-way", "branches", .write(.takeCommits([
        .here(["stash", "-q"]), .here(["switch", "-q", "-c", "adds"]), .hereFile("own.log", "theirs\n"), .here(["add", "own.log"]), .here(["commit", "-q", "-m", "adds"]),
        .here(["switch", "-q", "main"]), .here(["config", "core.excludesFile", ".git/ignored"]), .hereFile(".git/ignored", "*.log\n"), .hereFile("own.log", "mine\n"), .mergeBranch("adds")]))),
    .init("take.merge-untracked-here", "branches", .write(.takeCommits([
        .here(["stash", "-q"]), .here(["rm", "-q", "--cached", "shared.txt"]), .hereFile(".gitignore", "shared.txt\n"), .here(["add", ".gitignore"]),
        .here(["commit", "-q", "-m", "own"]), .commit("a.txt", "1\n"), .bring, .mergeHost]))),
    .init("take.not-checked-out", "branches", .write(.takeCommits([
        .here(["stash", "-q"]), .here(["branch", "side"]), .host(["switch", "-q", "-c", "side"]), .commit("a.txt", "1\n"), .bring]))),
    .init("take.replaced-branch-folder", "branches", .write(.takeCommits([
        .here(["stash", "-q"]), .here(["branch", "side/one"]), .host(["switch", "-q", "-c", "side/one"]), .commit("a.txt", "1\n"), .bring,
        .here(["branch", "-D", "side/one"]), .here(["branch", "side"]), .host(["switch", "-q", "--detach"]), .host(["branch", "-q", "-D", "side/one"]),
        .host(["switch", "-q", "-c", "side"]), .commit("a.txt", "2\n"), .bring]))),

    .init("remote.clone-bundle", "remote", .write(.cloneBundle)),
    .init("remote.fetch", "remote", .write(.sequence([
        .originCommit(path: "file.txt", text: "one\ntwo\nthree\nfour\n", message: "Upstream 4"), .fetch, .originRefs]))),
    .init("remote.fetch-prune", "remote", .write(.sequence([
        .originGit(["branch", "gone", "main"]), .fetch, .originGit(["branch", "-D", "gone"]), .fetch]))),
    .init("remote.pull-merge", "remote", .write(.sequence([.pull, .originRefs]))),
    .init("remote.pull-fast-forward", "remote", .write(.sequence([
        .originCommit(path: "file.txt", text: "one\ntwo\nthree\nfour\n", message: "Upstream 4"),
        .repoGit(["reset", "-q", "--hard", "HEAD~2"]), .pull]))),
    .init("remote.pull-conflict", "remote", .write(.sequence([
        .originCommit(path: "local.txt", text: "remote\n", message: "Upstream adds local.txt"), .pullConflict]))),
    .init("remote-dirty.pull", "remote-dirty", expect: .fails, .write(.pull)),
    .init("remote.pull-upstream-deleted", "remote", .write(.sequence([
        .repoGit(["reset", "-q", "--hard", "HEAD~2"]), .originGit(["branch", "-m", "main", "renamed"]), .pullRefused]))),
    .init("remote.push-rejected", "remote", expect: .fails, .write(.push(force: false))),
    .init("remote.push-publish", "remote", .write(.sequence([.switchBranch("feature"), .push(force: false), .originRefs]))),
    .init("remote.push-after-pull", "remote", .write(.sequence([.pull, .push(force: false), .originRefs]))),
    .init("remote.push-force", "remote", .write(.sequence([.push(force: true), .originRefs]))),
    .init("remote.push-force-stale", "remote", expect: .fails, .write(.sequence([
        .originCommit(path: "other.txt", text: "other\n", message: "Upstream other"), .push(force: true)]))),
]
