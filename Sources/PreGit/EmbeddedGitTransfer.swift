import Clibgit2
import EditorCore
import Foundation
import PreCore

/// The iPad's (embedded Git) side of sending a branch's commits to Pre Server: the approval's preview
/// and incremental v2 Git bundles, using libgit2. HEAD, local
/// branches, the live index and remotes are never changed.
public enum EmbeddedGitTransfer {
    public typealias Failure = GitSnapshot.Failure

    /// The top folder of the repository holding `folder`.
    public static func repositoryRoot(_ folder: URL) throws -> URL {
        EmbeddedGit.start()
        var buf = git_buf()
        let code = git_repository_discover(&buf, folder.path, 0, nil)
        defer { git_buf_dispose(&buf) }
        guard code == 0, let ptr = buf.ptr else {
            throw Failure.refused("\(folder.lastPathComponent) isn’t a Git repository.")
        }
        let gitDir = String(cString: ptr)
        var raw: OpaquePointer?
        try GitError.check(git_repository_open(&raw, gitDir))
        defer { if raw != nil { git_repository_free(raw) } }
        guard let workdir = git_repository_workdir(raw) else {
            throw Failure.refused("\(folder.lastPathComponent) isn’t a Git repository.")
        }
        return FileNode.canonical(URL(fileURLWithPath: String(cString: workdir), isDirectory: true))
    }

    /// The iPad's `GitTransfer.commitPreview`.
    public static func commitPreview(workspace: URL) throws -> GitTransfer.CommitPreview {
        let root = try repositoryRoot(workspace)
        return try GitRepository.open(at: root).commitPreview(workspace: workspace, root: root)
    }

    /// The iPad's `GitTransfer.bundle(commit:excluding:root:)`.
    public static func bundle(commit: CommitID, excluding haves: [CommitID], root: URL) throws -> Data? {
        try GitRepository.open(at: root).bundle(commit, named: "refs/pre/commits/\(commit)", excluding: haves)
    }

    /// The contents of `relativePath` in commit `snapshot`, or nil if it isn't there.
    public static func blob(at relativePath: String, in snapshot: CommitID, root: URL) -> Data? {
        (try? GitRepository.open(at: root))?.blob(at: relativePath, in: snapshot)
    }
}

extension GitRepository {
    func blob(at relativePath: String, in snapshot: CommitID) -> Data? {
        var oid = git_oid()
        guard git_oid_fromstr(&oid, snapshot.value) == 0 else { return nil }
        var commit: OpaquePointer?
        guard git_commit_lookup(&commit, pointer, &oid) == 0, let commit else { return nil }
        defer { git_commit_free(commit) }
        var tree: OpaquePointer?
        guard git_commit_tree(&tree, commit) == 0, let tree else { return nil }
        defer { git_tree_free(tree) }
        var entry: OpaquePointer?
        guard git_tree_entry_bypath(&entry, tree, relativePath) == 0, let entry else { return nil }
        defer { git_tree_entry_free(entry) }
        guard git_tree_entry_type(entry) == GIT_OBJECT_BLOB, let entryOID = git_tree_entry_id(entry) else { return nil }
        var blob: OpaquePointer?
        guard git_blob_lookup(&blob, pointer, entryOID) == 0, let blob else { return nil }
        defer { git_blob_free(blob) }
        let size = Int(git_blob_rawsize(blob))
        if size == 0 { return Data() }
        guard size > 0, let raw = git_blob_rawcontent(blob) else { return nil }
        return Data(bytes: raw, count: size)
    }

    /// Check each outgoing commit against its first parent, including merges. Returns how many there are.
    private func checkPrivateFiles(_ walk: OpaquePointer?) throws -> Int {
        var count = 0
        while true {
            var oid = git_oid()
            let next = git_revwalk_next(&oid, walk)
            if next == GIT_ITEROVER.rawValue { return count }
            try GitError.check(next)
            count += 1
            var commit: OpaquePointer?
            try GitError.check(git_commit_lookup(&commit, pointer, &oid))
            defer { git_commit_free(commit) }
            var tree: OpaquePointer?
            try GitError.check(git_commit_tree(&tree, commit))
            defer { git_tree_free(tree) }
            var parentTree: OpaquePointer?
            defer { git_tree_free(parentTree) }
            if git_commit_parentcount(commit) > 0 {
                var parent: OpaquePointer?
                try GitError.check(git_commit_parent(&parent, commit, 0))
                defer { git_commit_free(parent) }
                try GitError.check(git_commit_tree(&parentTree, parent))
            }
            var diff: OpaquePointer?
            try GitError.check(git_diff_tree_to_tree(&diff, pointer, parentTree, tree, nil))
            defer { git_diff_free(diff) }
            for index in 0..<git_diff_num_deltas(diff) {
                guard let delta = git_diff_get_delta(diff, index)?.pointee, delta.status != GIT_DELTA_DELETED,
                      let name = delta.new_file.path else { continue }
                let path = String(cString: name)
                if Self.isPrivate(path) { throw GitTransfer.privateFile(path, commit: Self.hex(oid)) }
            }
        }
    }

    func commitPreview(workspace: URL, root: URL) throws -> GitTransfer.CommitPreview {
        let status = try self.status()
        let (head, branch) = try GitTransfer.requireBranch(try status.head.map { try CommitID($0) }, status.branch)
        if git_repository_is_shallow(pointer) == 1 {
            throw GitSnapshot.Failure.refused("This is a shallow clone, so part of its history isn’t on this device. Fetch the full history first.")
        }
        for limitation in try limitations() {
            switch limitation {
            case .submodules(let paths):
                throw GitSnapshot.Failure.refused("Submodules (\(paths.prefix(3).joined(separator: ", "))) can’t be sent yet.")
            case .unsupportedRepository(let message): throw GitSnapshot.Failure.refused(message)
            // No file is read, so filters have nothing to do.
            case .filters, .hooks, .staleLocks: break
            }
        }
        let (commits, unpushed) = try commitCounts(head: head)
        var initial = try Self.oid(head)
        while true {
            var commit: OpaquePointer?
            try GitError.check(git_commit_lookup(&commit, pointer, &initial))
            defer { git_commit_free(commit) }
            guard let parent = git_commit_parent_id(commit, 0) else { break }
            initial = parent.pointee
        }
        return GitTransfer.CommitPreview(root: root, workspace: workspace, head: head, initialCommit: try CommitID(Self.hex(initial)), branch: branch,
                                         commits: commits, unpushed: unpushed, hasRemotes: try hasRemotes())
    }

    /// Build a v2 Git bundle containing `tip`, called `ref`, and every object it needs that isn't
    /// reachable from `haves`. Returns nil when `haves` already contains it.
    func bundle(_ tip: CommitID, named ref: String, excluding haves: [CommitID]) throws -> Data? {
        if haves.contains(tip) { return nil }
        var snapshotOID = git_oid()
        try GitError.check(git_oid_fromstr(&snapshotOID, tip.value))

        // Only haves that exist as commits in this repository can be hidden in the revwalk
        // and listed as prerequisites.
        var knownHaves: [(CommitID, git_oid)] = []
        for have in haves {
            var oid = git_oid()
            guard git_oid_fromstr(&oid, have.value) == 0 else { continue }
            var commit: OpaquePointer?
            if git_commit_lookup(&commit, pointer, &oid) == 0 {
                git_commit_free(commit)
                knownHaves.append((have, oid))
            }
        }

        var walk: OpaquePointer?
        try GitError.check(git_revwalk_new(&walk, pointer))
        defer { git_revwalk_free(walk) }
        func startWalk() throws {
            try GitError.check(git_revwalk_push(walk, &snapshotOID))
            for (_, var oid) in knownHaves {
                try GitError.check(git_revwalk_hide(walk, &oid))
            }
        }
        try startWalk()
        guard try checkPrivateFiles(walk) > 0 else { return nil }
        // libgit2 resets a completed walk. Pack the same range we just checked.
        try startWalk()

        var packbuilder: OpaquePointer?
        try GitError.check(git_packbuilder_new(&packbuilder, pointer))
        defer { git_packbuilder_free(packbuilder) }
        try GitError.check(git_packbuilder_insert_walk(packbuilder, walk))

        var packBuf = git_buf()
        try GitError.check(git_packbuilder_write_buf(&packBuf, packbuilder))
        defer { git_buf_dispose(&packBuf) }

        var header = "# v2 git bundle\n"
        for (have, _) in knownHaves {
            header += "-\(have.value) pre\n"
        }
        header += "\(tip.value) \(ref)\n\n"

        var data = Data(header.utf8)
        if let ptr = packBuf.ptr, packBuf.size > 0 {
            data.append(UnsafeRawPointer(ptr).assumingMemoryBound(to: UInt8.self), count: packBuf.size)
        }
        return data
    }

    private func commitCounts(head: CommitID?) throws -> (commits: Int, unpushed: Int) {
        guard let head else { return (0, 0) }
        var headOID = git_oid()
        try GitError.check(git_oid_fromstr(&headOID, head.value))

        func count(hidingRemotes: Bool) throws -> Int {
            var walk: OpaquePointer?
            try GitError.check(git_revwalk_new(&walk, pointer))
            defer { git_revwalk_free(walk) }
            try GitError.check(git_revwalk_push(walk, &headOID))
            if hidingRemotes {
                var iter: OpaquePointer?
                if git_reference_iterator_glob_new(&iter, pointer, "refs/remotes/*") == 0, let iter {
                    defer { git_reference_iterator_free(iter) }
                    var ref: OpaquePointer?
                    while git_reference_next(&ref, iter) == 0, let current = ref {
                        defer { git_reference_free(current) }
                        var obj: OpaquePointer?
                        if git_reference_peel(&obj, current, GIT_OBJECT_COMMIT) == 0, let obj {
                            defer { git_object_free(obj) }
                            var oid = git_object_id(obj).pointee
                            _ = git_revwalk_hide(walk, &oid)
                        }
                    }
                }
            }
            var total = 0
            var oid = git_oid()
            while git_revwalk_next(&oid, walk) == 0 { total += 1 }
            return total
        }

        return (try count(hidingRemotes: false), try count(hidingRemotes: true))
    }

    private func hasRemotes() throws -> Bool {
        var list = git_strarray()
        try GitError.check(git_remote_list(&list, pointer))
        defer { git_strarray_dispose(&list) }
        return list.count > 0
    }
}
