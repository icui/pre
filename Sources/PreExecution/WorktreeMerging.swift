import Foundation
import PreCore

/// Merging between a worktree's branch and the client's branch it started from. The client makes the
/// final merge. Conflicts are found here without changing anything, and resolved in the worktree.
extension ManagedWorktrees {
    /// The worktree on its own branch with nothing in progress, held for the caller, and its latest commit.
    private func takeForMerge(_ id: String) async throws -> (record: RunWorktree, branch: WorktreeBranch, lease: WorktreeLease, head: CommitID) {
        guard let record = record(id), let branch = record.branch, let lease = WorktreeLease.take(on: record.state) else {
            throw ManagedWorktreeError.unknown(id)
        }
        try await verify(record)
        guard await currentBranch(of: record) == branch.name, let head = await head(of: record) else {
            throw ManagedWorktreeError.refused("This worktree isn’t on \(branch.name) any more. Switch back to it in a terminal first.")
        }
        if let operation = try await GitBaselines.operation(at: record.path, git: git) {
            throw ManagedWorktreeError.refused("A \(operation) is in progress in this worktree. Finish or cancel it first.")
        }
        return (record, branch, lease, head)
    }

    /// Remember the client's latest commit on the base branch. Commits it has aren't only here.
    private func note(_ target: CommitID, in id: String) async throws {
        guard await git.succeeds(["cat-file", "-e", target.value + "^{commit}"], in: checkout) else {
            throw ManagedWorktreeError.refused("The host doesn’t have commit \(target.value.prefix(9)). Send it again.")
        }
        try update(id) { $0.branch?.target = target }
    }

    /// Whether something keeps using it. Reading its changes holds it for a moment too.
    func isInUse(_ record: RunWorktree) async -> Bool {
        for _ in 0..<5 {
            guard WorktreeLease.isHeld(on: record.state) else { return false }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return true
    }

    /// What merging its latest commit with `target` would do. No file, index or branch changes.
    public func checkMerge(_ id: String, target: CommitID) async throws -> HostMergeCheck {
        guard let found = record(id) else { throw ManagedWorktreeError.unknown(id) }
        let isInUse = await isInUse(found)
        let (_, _, lease, head) = try await takeForMerge(id)
        defer { withExtendedLifetime(lease) {} }
        try await note(target, in: id)
        return HostMergeCheck(commit: head, conflicts: try await conflicts(merging: head, into: target), isInUse: isInUse)
    }

    private func conflicts(merging commit: CommitID, into target: CommitID) async throws -> [String] {
        do {
            _ = try await git.data(["merge-tree", "--write-tree", "--name-only", "--no-messages", "-z", target.value, commit.value], in: checkout)
            return []
        } catch let failure as GitProcess.Failure where failure.status == 1 {
            // The tree comes first, then the files.
            return failure.output.split(separator: 0).dropFirst().map { String(decoding: $0, as: UTF8.self) }
        } catch let failure as GitProcess.Failure where failure.status == 129 {
            throw ManagedWorktreeError.refused("Checking for conflicts needs Git 2.38 or later on the host. Update Git there, then try again.")
        }
    }

    /// Merge `target` into the worktree. Conflicts leave the merge in progress there, to resolve or cancel.
    public func mergeBase(_ id: String, target: CommitID, author: GitIdentity, reconnecting: CommitID?) async throws -> HostMergeCheck {
        let (record, branch, lease, head) = try await takeForMerge(id)
        defer { withExtendedLifetime(lease) {} }
        // Cancelling then brings back exactly what was here.
        let changed = try await uncommittedFiles(in: record), staged = try await stagedOnly(in: record)
        guard changed.isEmpty, staged.isEmpty else {
            throw ManagedWorktreeError.refused("This worktree has uncommitted changes. Commit them first.")
        }
        let message: String
        if let reconnecting {
            guard head == reconnecting else { throw ManagedWorktreeError.refused("The worktree changed. Try merging again.") }
            // The device's copy of this branch isn't its base. Keep the recorded base for subsequent checks.
            message = "Merge device and host commits on \(branch.name)"
        } else {
            try await note(target, in: id)
            message = "Merge branch '\(branch.baseBranch)' into \(branch.name)"
        }
        do {
            _ = try await git.data(["merge", "--quiet", "--no-edit", "-m", message, target.value],
                                   in: record.path, environment: author.environment)
        } catch {
            guard try await GitBaselines.operation(at: record.path, git: git) == "merge" else { throw error }
            return HostMergeCheck(commit: head, conflicts: try await unresolvedFiles(in: record), isInUse: false)
        }
        return HostMergeCheck(commit: await self.head(of: record) ?? head, conflicts: [], isInUse: false)
    }

    /// Put the worktree back to its last commit, dropping a merge in progress and what was done to resolve it. Edits to other files stay.
    public func cancelMerge(_ id: String) async throws {
        guard let record = record(id), let branch = record.branch, let lease = WorktreeLease.take(on: record.state) else {
            throw ManagedWorktreeError.unknown(id)
        }
        defer { withExtendedLifetime(lease) {} }
        try await verify(record)
        let heads = try await mergeHeads(in: record)
        guard !heads.isEmpty else { throw ManagedWorktreeError.refused("There’s no merge in progress in this worktree.") }
        if let target = branch.target, heads == [target.value] { return try await folder(record).cancelMerge(of: target) }
        _ = try await git.data(["merge", "--abort"], in: record.path)
    }
}
