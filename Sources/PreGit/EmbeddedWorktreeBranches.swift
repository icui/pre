import Clibgit2
import EditorCore
import Foundation
import PreCore

extension WorktreeBranchGit {
    /// The iPad's Git, off the main thread.
    public static let embedded = WorktreeBranchGit(
        known: { commit, root in try await work { try GitRepository.open(at: root).knownCommits(asking: commit, tips: ["refs/heads/*", "refs/pre/worktrees/*"]) } },
        receive: { bundle, commit, worktree, root in
            try await work {
                let repository = try GitRepository.open(at: root)
                if let bundle { try repository.importBundle(bundle, holding: commit) }
                try repository.keep(commit, as: ReturnedBranch.ref(worktree))
            }
        },
        move: { branch, commit, left, root in try await work { try GitRepository.open(at: root).moveBranch(branch, to: commit, left: left) } },
        tip: { branch, root in try await work { try GitRepository.open(at: root).refTarget("refs/heads/" + branch).map { try CommitID($0) } } },
        contains: { commit, other, root in try await work { try GitRepository.open(at: root).contains(commit, in: other) } },
        mergesCleanly: { commit, root in try await work { try GitRepository.open(at: root).mergesCleanly(commit) } },
        replace: { branch, old, commit, root in try await work { try GitRepository.open(at: root).replaceBranch(branch, at: old, with: commit) } },
        forget: { worktree, root in
            try? await work {
                let repository = try GitRepository.open(at: root)
                _ = git_reference_remove(repository.pointer, ReturnedBranch.ref(worktree))
            }
        })

    private static func work<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(operation: body).value
    }
}

extension GitRepository {
    func mergesCleanly(_ commit: CommitID) throws -> Bool {
        guard let ours = try headCommitObject() else { return true }
        defer { git_commit_free(ours) }
        var oid = try Self.oid(commit), theirs: OpaquePointer?
        try GitError.check(git_commit_lookup(&theirs, pointer, &oid))
        defer { git_commit_free(theirs) }
        // As `merge` does it, but only in memory.
        var options = git_merge_options()
        try GitError.check(git_merge_options_init(&options, UInt32(GIT_MERGE_OPTIONS_VERSION)))
        var index: OpaquePointer?
        try GitError.check(git_merge_commits(&index, pointer, ours, theirs, &options))
        defer { git_index_free(index) }
        return git_index_has_conflicts(index) == 0
    }

    func replaceBranch(_ branch: String, at old: CommitID, with commit: CommitID?) throws {
        let name = "refs/heads/" + branch
        var ref: OpaquePointer?
        try GitError.check(git_reference_lookup(&ref, pointer, name))
        defer { git_reference_free(ref) }
        guard git_branch_is_checked_out(ref) != 1 else { throw ReturnedBranch.isCheckedOut(branch) }
        guard let target = git_reference_target(ref), Self.hex(target.pointee) == old.value else {
            throw GitSnapshot.Failure.refused("The branch \(branch) moved. Try again.")
        }
        guard let commit else { return try GitError.check(git_branch_delete(ref)) }
        var new = try Self.oid(commit), expected = try Self.oid(old), made: OpaquePointer?
        try GitError.check(git_reference_create_matching(&made, pointer, name, &new, 1, &expected, "pre: rewritten on a host"))
        git_reference_free(made)
    }

    func moveBranch(_ branch: String, to commit: CommitID, left: CommitID?) throws -> ReturnedBranch.Hold? {
        let name = "refs/heads/" + branch
        var ref: OpaquePointer?
        let code = git_reference_lookup(&ref, pointer, name)
        if code != GIT_ENOTFOUND.rawValue { try GitError.check(code) }
        defer { git_reference_free(ref) }
        let local = try ref.flatMap { git_reference_target($0) }.map { try CommitID(Self.hex($0.pointee)) }
        var target = try Self.oid(commit), follows = true
        if let left, left != commit {
            var old = try Self.oid(left)
            follows = try hasCommit(left) && git_graph_descendant_of(pointer, &target, &old) == 1
        }
        switch ReturnedBranch.move(from: local, left: left, to: commit, isCheckedOut: ref.map { git_branch_is_checked_out($0) == 1 } ?? false, followsLeft: follows) {
        case .none: return nil
        case .hold(let hold): return hold
        case .create, .fastForward:
            var made: OpaquePointer?
            if let local {
                var old = try Self.oid(local)
                try GitError.check(git_reference_create_matching(&made, pointer, name, &target, 1, &old, "pre: commits from a host"))
            } else {
                try GitError.check(git_reference_create(&made, pointer, name, &target, 0, "pre: commits from a host"))
            }
            git_reference_free(made)
            return nil
        }
    }
}
