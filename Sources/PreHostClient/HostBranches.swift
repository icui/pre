import Foundation
import PreCore

/// The host's one worktree for each of this device's branches.
extension HostConnection {
    /// `measuringSize` adds how much disk space each takes, which can take a while.
    public func branchWorktrees(measuringSize: Bool = false) async throws -> [BranchWorktreeStatus] {
        guard case .branchWorktrees(let list) = try await call(.listBranchWorktrees(measuringSize: measuringSize)) else { throw HostConnectionError.unexpected("listBranchWorktrees") }
        return list
    }

    /// The worktree of `branch`, made or brought forward to `commit` where nothing is in the way. Send the commit first, and
    /// choose the project's folder.
    public func ensureBranchWorktree(_ branch: String, at commit: CommitID, checkout: WorkspaceCheckout? = nil) async throws -> EnsuredBranchWorktree {
        guard case .ensuredBranchWorktree(let ensured) = try await performOnce(.ensureBranchWorktree(branch: branch, commit: commit, checkout: checkout)) else {
            throw HostConnectionError.unexpected("ensureBranchWorktree")
        }
        return ensured
    }

    /// Where worktrees go on this host. Sends nothing about any project.
    public func worktreePlaces() async throws -> HostWorktreePlaces { try places(await call(.worktreePlaces)) }

    /// Where new projects' folders go, for every device.
    @discardableResult
    public func setWorktreeLocation(_ location: String) async throws -> HostWorktreePlaces { try places(await performOnce(.setWorktreeLocation(location))) }

    /// Where this workspace's new worktrees go, for every device. Makes it a project there if it isn't one.
    @discardableResult
    public func setProjectFolder(_ folder: String, initialCommit: CommitID? = nil) async throws -> HostWorktreePlaces {
        try places(await performOnce(.setProjectFolder(folder: folder, initialCommit: initialCommit)))
    }

    private func places(_ reply: ServerMessage.Reply) throws -> HostWorktreePlaces {
        guard case .worktreePlaces(let places) = reply else { throw HostConnectionError.unexpected("worktreePlaces") }
        return places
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

    /// Apply a sent commit's change on top of the worktree's last commit. Conflicts stay there to resolve.
    public func cherryPick(_ commit: CommitID, ontoBranch branch: String, author: GitIdentity) async throws -> BranchMergeResult {
        guard case .branchMerge(let result) = try await performOnce(.cherryPickIntoBranchWorktree(branch: branch, commit: commit, author: author)) else {
            throw HostConnectionError.unexpected("cherryPickIntoBranchWorktree")
        }
        return result
    }

    /// Give every file there the version a sent commit has, uncommitted, after the person saw what it has in `status` and agreed to lose it.
    public func restore(_ status: BranchWorktreeStatus, to commit: CommitID) async throws {
        guard let state = status.state else { throw HostConnectionError.failure(.git(message: status.problem ?? "The host’s changes can’t be read.")) }
        try await confirm(.restoreBranchWorktree(branch: status.branch, commit: commit, state: state))
    }

    /// Take the last commit off the branch there and keep every edit.
    public func undoCommit(_ commit: CommitID, inBranch branch: String) async throws { try await confirm(.undoBranchCommit(branch: branch, commit: commit)) }

    /// Also cancels a cherry-pick.
    public func cancelMerge(inBranch branch: String) async throws { try await confirm(.cancelBranchMerge(branch: branch)) }

    /// Write the files `commit`, already sent, changes from its parent into the worktree, uncommitted. Asking again after a lost reply is safe.
    public func moveEdits(_ commit: CommitID, intoBranch branch: String) async throws { try await confirm(.moveEditsIntoBranch(branch: branch, commit: commit)) }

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

    /// Commit what `changes(inBranch:)` showed at `revision`, except the files in `leavingOut`, with the hooks active there. `amending` is
    /// the last commit there when it's replaced.
    public func commit(branch: String, revision: CommitID, leavingOut: Set<String> = [], amending: CommitID? = nil, message: String, author: GitIdentity, signingOff: Bool, skippingHooks: Bool) async throws -> HostCommitResult {
        guard case .commitResult(let result) = try await performOnce(.commitBranch(branch: branch, revision: revision, leavingOut: leavingOut, amending: amending, message: message, author: author,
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
