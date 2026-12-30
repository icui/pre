import Clibgit2
import EditorCore
import Foundation
import PreCore

extension SyncedCommitGit {
    /// The iPad's Git, off the main thread. It can't sign.
    public static let embedded = SyncedCommitGit(
        state: { root in
            let service = EmbeddedGitService(root: root)
            return State(try await service.status(), operation: try await service.operation())
        },
        hasHooks: { root in
            try await Task.detached {
                try GitRepository.open(at: root).limitations().contains {
                    if case .hooks(let names) = $0 { !hooks.isDisjoint(with: names) } else { false }
                }
            }.value
        },
        signed: { commit, _ in commit },
        fastForward: { commit, root in try await Task.detached { try GitRepository.open(at: root).take(commit) }.value })
}

extension GitRepository {
    /// Fast-forward HEAD and its branch to a commit that's here, with the files.
    fileprivate func take(_ commit: CommitID) throws {
        guard let head = try headCommitObject() else { throw GitSnapshot.Failure.refused("There’s no commit here yet.") }
        defer { git_commit_free(head) }
        guard try contains(CommitID(Self.hex(git_commit_id(head).pointee)), in: commit) else {
            throw GitSnapshot.Failure.refused("The commit doesn’t follow the one checked out here.")
        }
        var target = git_oid()
        try GitError.check(git_oid_fromstr(&target, commit.value))
        do {
            try fastForward(try currentBranch().map { "refs/heads/\($0)" } ?? "HEAD", to: target, message: "pre: commit from a host", keepingIgnored: true)
        } catch let error as GitError where error.code == GIT_ECONFLICT.rawValue {
            let files = try added(from: head, to: target).filter { WorktreeFiles.exists((workingDirectory ?? gitDirectory).appending(path: $0).path) }
            throw files.isEmpty ? error : GitSnapshot.Failure.refused("These files here would be overwritten: \(files.prefix(5).joined(separator: ", ")). Move them away first.")
        }
    }

    /// Paths `target` has that `head` doesn't.
    private func added(from head: OpaquePointer, to target: git_oid) throws -> [String] {
        var target = target, commit: OpaquePointer?, old: OpaquePointer?, new: OpaquePointer?, diff: OpaquePointer?
        defer {
            git_diff_free(diff)
            git_tree_free(old)
            git_tree_free(new)
            git_commit_free(commit)
        }
        try GitError.check(git_commit_lookup(&commit, pointer, &target))
        try GitError.check(git_commit_tree(&old, head))
        try GitError.check(git_commit_tree(&new, commit))
        try GitError.check(git_diff_tree_to_tree(&diff, pointer, old, new, nil))
        return (0..<git_diff_num_deltas(diff)).compactMap { index in
            guard let delta = git_diff_get_delta(diff, index)?.pointee, delta.status == GIT_DELTA_ADDED else { return nil }
            return delta.new_file.path.map { String(cString: $0) }
        }
    }
}
