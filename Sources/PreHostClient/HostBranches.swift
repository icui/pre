import Foundation
import PreCore

/// The host's one worktree for each of this device's branches.
extension HostConnection {
    /// `measuringSize` adds how much disk space each takes, which can take a while.
    public func branchWorktrees(measuringSize: Bool = false) async throws -> [BranchWorktreeStatus] {
        guard case .branchWorktrees(let list) = try await call(.listBranchWorktrees(measuringSize: measuringSize)) else { throw HostConnectionError.unexpected("listBranchWorktrees") }
        return list
    }

    /// The worktree of `branch`, made or brought forward to `commit` where nothing is in the way. Send the commit first. `root` is the
    /// approved folder on the host for projects' worktrees.
    public func ensureBranchWorktree(_ branch: String, at commit: CommitID, root: String, project: String) async throws -> EnsuredBranchWorktree {
        guard case .ensuredBranchWorktree(let ensured) = try await performOnce(.ensureBranchWorktree(branch: branch, commit: commit, root: root, project: project)) else {
            throw HostConnectionError.unexpected("ensureBranchWorktree")
        }
        return ensured
    }

    /// Make the worktree exactly a sent commit, after the person saw what it has in `status` and agreed to lose it.
    public func resetBranchWorktree(_ status: BranchWorktreeStatus, to commit: CommitID) async throws -> BranchWorktreeStatus {
        guard let state = status.state else { throw HostConnectionError.failure(.git(message: status.problem ?? "The host’s changes can’t be read.")) }
        guard case .branchWorktree(let status) = try await performOnce(.resetBranchWorktree(branch: status.branch, commit: commit, state: state)) else {
            throw HostConnectionError.unexpected("resetBranchWorktree")
        }
        return status
    }

    /// Merge a sent commit of this device's branch `source` into the worktree of `branch`. Conflicts stay there to resolve.
    public func merge(_ commit: CommitID, of source: String, intoBranch branch: String, author: GitIdentity) async throws -> BranchMergeResult {
        guard case .branchMerge(let result) = try await performOnce(.mergeIntoBranchWorktree(branch: branch, commit: commit, source: source, author: author)) else {
            throw HostConnectionError.unexpected("mergeIntoBranchWorktree")
        }
        return result
    }

    public func cancelMerge(inBranch branch: String) async throws { try await confirm(.cancelBranchMerge(branch: branch)) }

    public func changes(inBranch branch: String) async throws -> HostChangeList {
        guard case .changeList(let list) = try await call(.listBranchChanges(branch: branch)) else { throw HostConnectionError.unexpected("listBranchChanges") }
        return list
    }

    /// One batch of the contents of `changes(inBranch:)`.
    public func review(branch: String, after cursor: WorktreeChanges.Cursor? = nil, paths: Set<String>? = nil, omitsBefore: Bool = false) async throws -> WorktreeChanges {
        guard case .worktreeChanges(let changes) = try await call(.reviewBranch(branch: branch, after: cursor, paths: paths, omitsBefore: omitsBefore)) else {
            throw HostConnectionError.unexpected("reviewBranch")
        }
        return changes
    }

    /// Commit what `changes(inBranch:)` showed at `revision`, with the hooks active there.
    public func commit(branch: String, revision: CommitID, message: String, author: GitIdentity, signingOff: Bool, skippingHooks: Bool) async throws -> HostCommitResult {
        guard case .commitResult(let result) = try await performOnce(.commitBranch(branch: branch, revision: revision, message: message, author: author,
                                                                                   signingOff: signingOff, skippingHooks: skippingHooks)) else {
            throw HostConnectionError.unexpected("commitBranch")
        }
        return result
    }

    public func cancelCommit(inBranch branch: String) async throws {
        guard case .ok = try await call(.cancelBranchCommit(branch: branch)) else { throw HostConnectionError.unexpected("cancelBranchCommit") }
    }

    public func settleHookAdditions(inBranch branch: String, commit: CommitID, undoing: Bool) async throws {
        try await confirm(.settleBranchHookAdditions(branch: branch, commit: commit, undoing: undoing))
    }

    /// Write a bundle of `commit`, on the host's `branch`, to `destination`, without what's reachable from `haves`.
    public func downloadCommits(ofBranch branch: String, at commit: CommitID, excluding haves: [CommitID], to destination: URL) async throws {
        try await download(.exportBranchCommits(branch: branch, commit: commit, haves: haves), to: destination)
    }

    /// Delete the worktree's ignored files.
    public func cleanBranchWorktree(_ branch: String) async throws { try await confirm(.cleanBranchWorktree(branch: branch)) }

    /// Delete the worktree and the host's branch. Commits that none of `haves` contain count as work that would be lost.
    public func removeBranchWorktree(_ branch: String, haves: [CommitID], discardingWork: Bool) async throws {
        try await confirm(.removeBranchWorktree(branch: branch, haves: haves, discardingWork: discardingWork))
    }
}
