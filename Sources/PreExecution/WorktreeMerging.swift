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

    /// Put the worktree back to its last commit, dropping a merge in progress and what was done to resolve it.
    public func cancelMerge(_ id: String) async throws {
        guard let record = record(id), let branch = record.branch, let lease = WorktreeLease.take(on: record.state) else {
            throw ManagedWorktreeError.unknown(id)
        }
        defer { withExtendedLifetime(lease) {} }
        try await verify(record)
        let heads = try await mergeHeads(in: record)
        guard !heads.isEmpty else { throw ManagedWorktreeError.refused("There’s no merge in progress in this worktree.") }
        do { _ = try await git.data(["merge", "--abort"], in: record.path) } catch {
            // Git won't drop edits made since to files the merge changed. A merge Pre made started
            // without uncommitted files, so all of them are from resolving it.
            guard let target = branch.target, heads == [target.value] else { throw error }
            try await GitBaselines.retryingLock { [git] in _ = try await git.data(["reset", "--quiet", "--hard", "HEAD"], in: record.path) }
        }
    }

    /// The commits being merged, or none without a merge in progress.
    func mergeHeads(in record: RunWorktree) async throws -> [String] {
        let file = try await git.text(["rev-parse", "--path-format=absolute", "--git-path", "MERGE_HEAD"], in: record.path)
        return ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    /// Conflicted files nobody has resolved. An edited text file without markers counts as resolved. A
    /// binary file, or one that a side deleted, has no markers, so it stays here until it's staged.
    func unresolvedFiles(in record: RunWorktree) async throws -> [String] {
        var stages: [String: Set<Character>] = [:]
        for entry in try await git.data(["ls-files", "--unmerged", "-z"], in: record.path).split(separator: 0) {
            // "mode hash stage TAB path"
            let fields = String(decoding: entry, as: UTF8.self).split(separator: "\t", maxSplits: 1)
            if fields.count == 2, let stage = fields[0].last { stages[String(fields[1]), default: []].insert(stage) }
        }
        guard !stages.isEmpty else { return [] }
        // "path NUL attribute NUL value NUL". Git writes markers this long, or 7 without a usable value.
        let attributes = try await git.data(["check-attr", "-z", "--stdin", "conflict-marker-size"], in: record.path,
                                            stdin: Data(stages.keys.joined(separator: "\0").utf8))
            .split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        var sizes: [String: Int] = [:]
        for i in stride(from: 0, to: attributes.count - 2, by: 3) { sizes[attributes[i]] = Int(attributes[i + 2]).flatMap { $0 > 0 ? $0 : nil } }
        return stages.filter { path, found in
            let file = record.path + "/" + path
            guard found.isSuperset(of: ["2", "3"]), WorktreeFiles.isRegular(file),
                  let data = FileManager.default.contents(atPath: file), !data.contains(0) else { return true }
            return data.split(separator: 10).contains { line in
                [UInt8(ascii: "<"), UInt8(ascii: ">")].contains { line.starts(with: Array(repeating: $0, count: sizes[path] ?? 7) + [32]) }
            }
        }.keys.sorted()
    }
}

extension GitIdentity {
    var environment: [String: String] {
        ["GIT_AUTHOR_NAME": name, "GIT_AUTHOR_EMAIL": email, "GIT_COMMITTER_NAME": name, "GIT_COMMITTER_EMAIL": email]
    }
}
