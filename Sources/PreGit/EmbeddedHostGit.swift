import Clibgit2
import EditorCore
import Foundation
import PreCore

extension HostGit {
    /// The iPad's Git, off the main thread.
    public static let embedded = HostGit(
        repositoryRoot: { folder in try await work { try EmbeddedGitTransfer.repositoryRoot(folder) } },
        initialize: { folder in try await work { try EmbeddedGitTransfer.initialize(folder) } },
        preview: { workspace, drafts in try await work { try EmbeddedGitTransfer.preview(workspace: workspace, drafts: drafts) } },
        capture: { preview, untracked, drafts in
            try await work { try EmbeddedGitTransfer.capture(preview, untracked: untracked, drafts: drafts) }
        },
        blob: { path, snapshot, root in
            try await work {
                guard let data = EmbeddedGitTransfer.blob(at: path, in: snapshot, root: root) else {
                    throw GitSnapshot.Failure.refused("Can’t read the uploaded draft of \(path) from the last synced snapshot.")
                }
                return data
            }
        },
        outgoingSecrets: { baseline, haves, root in
            try await work { try GitRepository.open(at: root).outgoingSecrets(baseline, excluding: haves) }
        },
        bundle: { baseline, haves, root in try await work { try EmbeddedGitTransfer.bundle(baseline, excluding: haves, root: root) } },
        release: { baseline, root in try? await work { EmbeddedGitTransfer.release(baseline, root: root) } })

    private static func work<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(operation: body).value
    }
}

extension GitRepository {
    /// `GitTransfer.outgoingSecrets` with libgit2: every version of a likely secret in the commits
    /// a transfer would add. Throws when the history can't be read in full.
    func outgoingSecrets(_ baseline: GitBaseline, excluding haves: [CommitID]) throws -> [SecretFinding] {
        var walk: OpaquePointer?
        try GitError.check(git_revwalk_new(&walk, pointer))
        defer { git_revwalk_free(walk) }
        var start = git_oid()
        try GitError.check(git_oid_fromstr(&start, baseline.snapshot.value))
        try GitError.check(git_revwalk_push(walk, &start))
        for have in haves {
            var oid = git_oid()
            var commit: OpaquePointer?
            guard git_oid_fromstr(&oid, have.value) == 0, git_commit_lookup(&commit, pointer, &oid) == 0 else { continue }
            git_commit_free(commit)
            try GitError.check(git_revwalk_hide(walk, &oid))
        }

        var found = SecretFindings(baseline)
        while true {
            var oid = git_oid()
            let next = git_revwalk_next(&oid, walk)
            if next == GIT_ITEROVER.rawValue { break }
            try GitError.check(next)
            var commit: OpaquePointer?
            try GitError.check(git_commit_lookup(&commit, pointer, &oid))
            defer { git_commit_free(commit) }
            var tree: OpaquePointer?
            try GitError.check(git_commit_tree(&tree, commit))
            defer { git_tree_free(tree) }
            // What a merge took from a parent is found there.
            var versions: [String: String]?
            for index in 0..<max(git_commit_parentcount(commit), 1) {
                var parentTree: OpaquePointer?
                defer { git_tree_free(parentTree) }
                if git_commit_parentcount(commit) > 0 {
                    var parent: OpaquePointer?
                    try GitError.check(git_commit_parent(&parent, commit, index))
                    defer { git_commit_free(parent) }
                    try GitError.check(git_commit_tree(&parentTree, parent))
                }
                let changed = try secretsChanged(from: parentTree, to: tree, commit: oid)
                versions = versions.map { $0.filter { changed[$0.key] != nil } } ?? changed
                if versions?.isEmpty == true { break }
            }
            for (path, blob) in (versions ?? [:]).sorted(by: { $0.key < $1.key }) { found.add(path, blob: blob, commit: Self.hex(oid)) }
        }
        return found.list
    }

    private func secretsChanged(from old: OpaquePointer?, to new: OpaquePointer?, commit: git_oid) throws -> [String: String] {
        var diff: OpaquePointer?
        try GitError.check(git_diff_tree_to_tree(&diff, pointer, old, new, nil))
        defer { git_diff_free(diff) }
        var changed: [String: String] = [:]
        for index in 0..<git_diff_num_deltas(diff) {
            guard let delta = git_diff_get_delta(diff, index)?.pointee, delta.status != GIT_DELTA_DELETED,
                  let name = delta.new_file.path else { continue }
            let path = String(cString: name)
            try GitTransfer.checkTransferPath(path, commit: Self.hex(commit))
            if GitTransfer.looksSecret(path) { changed[path] = Self.hex(delta.new_file.id) }
        }
        return changed
    }
}
