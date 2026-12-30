import EditorCore
import Foundation
import PreCore
import PreHostClient
import PreWorkspaceUI

/// Bringing the commits of a host's worktrees here, each to an ordinary local branch.
extension HostSync {
    /// Every window has its own `HostSync`, and two can show the same repository. Each turn reads the host
    /// and the record again, so a list read earlier never moves a branch.
    private static var turns: [String: Task<Void, Never>] = [:]

    func returnInTurn(_ project: Identity<Workspace>, _ host: UUID, _ body: @escaping () async -> Void) async {
        let key = "\(project)/\(host)", previous = Self.turns[key]
        let work = Task {
            await previous?.value
            await body()
        }
        Self.turns[key] = work
        await work.value
        if Self.turns[key] == work { Self.turns[key] = nil }
    }

    /// How a worktree's commits stand here.
    public func returned(_ worktree: String, root: URL, host: UUID) -> ReturnedBranch? { record(root: root, host: host).branches?[worktree] }

    /// Whether every commit on the worktree's branch is here, as far as its host said last.
    func hasAllCommits(of status: ManagedWorktreeStatus, root: URL, host: UUID) -> Bool {
        status.tip == status.branch?.base || status.tip == status.branch?.target || status.tip == returned(status.id, root: root, host: host)?.commit
    }

    /// A worktree's branch for Branch Changes, once some of its commits are here.
    public func branchTarget(_ worktree: String, root: URL) -> BranchChangesTarget? {
        for host in hosts.list.hosts {
            guard let branch = status(of: worktree, root: root, host: host.id)?.branch,
                  let commit = returned(worktree, root: root, host: host.id)?.commit else { continue }
            return BranchChangesTarget(worktree: worktree, branch: branch.name, host: host.name, commit: commit.value,
                                       baseBranch: branch.baseBranch, baseCommit: branch.base.value)
        }
        return nil
    }

    private func save(_ branch: ReturnedBranch, of worktree: String, _ project: Identity<Workspace>, _ host: UUID) {
        guard branch != record(project, host).branches?[worktree] else { return }
        try? update(project, host) { $0.branches = ($0.branches ?? [:]).merging([worktree: branch]) { $1 } }
    }

    /// For each worktree still on its own branch, copy the commits this repository lacks, then move the local branch if it may.
    func returnCommits(of all: [ManagedWorktreeStatus], _ project: Identity<Workspace>, _ root: URL, over connection: HostConnection, _ host: UUID) async {
        await forgetBranches(project, root, host)
        for status in all {
            // A commit that may still be undone there waits, also while its last hooks run: what they added isn't known yet.
            guard let branch = status.branch, branch.hookAdditions == nil, !status.isCommitting, status.problem == nil, !status.isOnOtherBranch, let commit = status.head else { continue }
            var here = record(project, host).branches?[status.id] ?? ReturnedBranch(name: branch.name)
            // The branch appears with the first commit of its own.
            guard (commit != branch.base && commit != branch.target) || here.commit != nil else { continue }
            let before = here
            defer { tellReturned(status.id, since: before, project, root, host) }
            do {
                if here.commit != commit {
                    try await receive(commit, of: status.id, root, over: connection)
                    here.commit = commit
                    here.problem = nil
                    save(here, of: status.id, project, host)
                }
                try await move(branch.name, status.id, here, project, root, host)
            } catch HostConnectionError.closed {
                // Reconnecting starts again from what's here.
                return
            } catch {
                if error is CancellationError { return }
                here.problem = error.localizedDescription
                save(here, of: status.id, project, host)
            }
        }
    }

    private func tellReturned(_ worktree: String, since before: ReturnedBranch, _ project: Identity<Workspace>, _ root: URL, _ host: UUID) {
        let here = record(project, host).branches?[worktree]
        // A branch brought back at the same commit changes only its hold.
        if here?.commit != before.commit || here?.left != before.left || (before.hold != nil && here?.hold == nil) { commitsReturned?(root) }
    }

    func receive(_ commit: CommitID, of worktree: String, _ root: URL, over connection: HostConnection) async throws {
        let known = try await git.branches.known(commit, root)
        guard !known.isHere else { return try await git.branches.receive(nil, commit, worktree, root) }
        returning.insert(worktree)
        defer { returning.remove(worktree) }
        let file = FileManager.default.temporaryDirectory.appending(path: "pre-\(UUID().uuidString).bundle")
        defer { try? FileManager.default.removeItem(at: file) }
        try await connection.downloadCommits(of: worktree, at: commit, excluding: known.tips, to: file)
        try await git.branches.receive(file, commit, worktree, root)
    }

    private func move(_ name: String, _ worktree: String, _ branch: ReturnedBranch, _ project: Identity<Workspace>, _ root: URL, _ host: UUID) async throws {
        guard let commit = branch.commit else { return }
        var here = branch
        here.hold = try await git.branches.move(name, commit, here.left, root)
        if here.hold == nil { here.left = commit }
        here.problem = nil
        save(here, of: worktree, project, host)
    }

    /// Branches here may have changed: move those that were held if they may move now. Asks no host.
    /// `restoring` names a worktree whose deleted local branch the person wants again.
    func settleBranches(root: URL, host: UUID, restoring: String? = nil) async {
        guard let project = HostProjectIDs.known(for: root, in: projectsURL),
              restoring != nil || worktrees(root: root, host: host).contains(where: { returned($0.id, root: root, host: host)?.hold != nil }) else { return }
        await returnInTurn(project, host) { [self] in
            for status in worktrees(root: root, host: host) where !status.isOnOtherBranch && status.problem == nil {
                guard let name = status.branch?.name, var here = record(project, host).branches?[status.id], here.hold != nil else { continue }
                let before = here
                defer { tellReturned(status.id, since: before, project, root, host) }
                if status.id == restoring { here.left = nil }
                do { try await move(name, status.id, here, project, root, host) } catch {
                    here.problem = error.localizedDescription
                    save(here, of: status.id, project, host)
                }
            }
        }
    }

    /// Apply only the branch update the person confirmed, against the same local and host tips.
    func updateReturnedBranch(_ worktree: String, expected: ReturnedBranch, from local: CommitID, backup: String? = nil,
                              root: URL, host: ExecutionHostProfile) async throws {
        let project = try HostProjectIDs.identity(for: root, in: projectsURL)
        var problem: (any Error)?
        await returnInTurn(project, host.id) { [self] in
            guard var here = record(project, host.id).branches?[worktree], here == expected, let commit = here.commit else { return }
            do {
                if here.hold == .nameTaken, let backup {
                    // Preserve the exact tip the person saw before replacing it. Never overwrite another copy.
                    guard try await git.branches.tip(here.name, root) == local,
                          try await git.branches.move(backup, local, nil, root) == nil else {
                        throw GitSnapshot.Failure.refused("The local branches changed. Try merging again.")
                    }
                    try await git.branches.replace(here.name, local, commit, root)
                } else if here.hold == .nameTaken {
                    // Reconnecting can only fast-forward. Never claim the branch if the move fails.
                    if let hold = try await git.branches.move(here.name, commit, local, root) {
                        throw GitSnapshot.Failure.refused(hold.explanation(branch: here.name, host: host.name))
                    }
                } else if here.hold == .rewritten, here.left == local {
                    try await git.branches.replace(here.name, local, commit, root)
                } else { return }
            } catch { return problem = error }
            (here.left, here.hold, here.problem) = (commit, nil, nil)
            save(here, of: worktree, project, host.id)
            commitsReturned?(root)
        }
        if let problem { throw problem }
    }

    /// Whether a worktree's latest commit here isn't on its local branch, as that may not move.
    func hasHeldCommits(_ worktree: String, root: URL, host: UUID) -> Bool {
        guard let here = returned(worktree, root: root, host: host), let commit = here.commit else { return false }
        return commit != here.left
    }

    /// Worktrees no longer listed need nothing kept here but their local branches. Runs in turn.
    func forgetBranches(_ project: Identity<Workspace>, _ root: URL, _ host: UUID) async {
        let record = record(project, host), listed = Set((record.worktrees ?? []).map(\.id))
        var kept = false
        for (worktree, here) in record.branches ?? [:] where !listed.contains(worktree) {
            do {
                if let commit = here.commit, commit != here.left {
                    try await keep(commit, of: here, root)
                    kept = true
                }
            } catch { continue } // Its private ref still holds the commit. The next turn tries again.
            await git.branches.forget(worktree, root)
            try? update(project, host) { record in
                record.branches?[worktree] = nil
                if record.branches?.isEmpty == true { record.branches = nil }
            }
        }
        if kept { commitsReturned?(root) }
    }

    /// Put a commit its branch couldn't move to on that branch if it may move now, or on the first free `<name>-<n>`.
    private func keep(_ commit: CommitID, of branch: ReturnedBranch, _ root: URL) async throws {
        if try await git.branches.move(branch.name, commit, branch.left, root) == nil { return }
        for name in [branch.name] + (2...99).map({ "\(branch.name)-\($0)" }) {
            if try await git.branches.move(name, commit, nil, root) == nil { return }
        }
        throw GitSnapshot.Failure.git("There’s no free branch name for \(branch.name).")
    }
}
