import Clibgit2
import EditorCore
import Foundation
import PreCore

/// The iPad's (embedded Git) side of sending a repository to Pre Server (step 31): preview,
/// capture, incremental v2 Git bundle creation, and ref cleanup using libgit2. HEAD, local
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

    /// Make `folder` a new, empty repository, after the person agreed. Nothing is committed.
    public static func initialize(_ folder: URL) throws {
        _ = try GitRepository.create(at: folder)
    }

    /// Read what a transfer would send from the repository containing `workspace`. `drafts`
    /// are repository-relative paths with unsaved edits.
    public static func preview(workspace: URL, drafts: [String] = []) throws -> GitTransfer.Preview {
        let root = try repositoryRoot(workspace)
        let repo = try GitRepository.open(at: root)
        return try repo.transferPreview(workspace: workspace, root: root, drafts: drafts)
    }

    /// What the first approval shows about `preview`, which has no problems.
    public static func summary(of preview: GitTransfer.Preview) throws -> GitTransfer.Summary {
        try GitRepository.open(at: preview.root).transferSummary(preview)
    }

    /// Record the approved preview as a baseline, adding the `untracked` files and `drafts`
    /// (repository-relative path to unsaved bytes) the person chose. Refuses, recording nothing,
    /// if HEAD, the staged state or any tracked file changed since the preview.
    public static func capture(_ preview: GitTransfer.Preview, untracked: [String] = [],
                               drafts: [String: Data] = [:]) throws -> GitBaseline {
        guard preview.problems.isEmpty else { throw Failure.refused(preview.problems[0]) }
        let repo = try GitRepository.open(at: preview.root)
        return try repo.captureBaseline(preview, untracked: untracked, drafts: drafts)
    }

    /// A v2 Git bundle of the baseline without the objects reachable from `haves` this repository
    /// also has. Returns nil when the host already holds the baseline.
    public static func bundle(_ baseline: GitBaseline, excluding haves: [CommitID], root: URL) throws -> Data? {
        let repo = try GitRepository.open(at: root)
        return try repo.bundle(baseline, excluding: haves)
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

    /// Drop the local ref of a baseline no longer needed.
    public static func release(_ baseline: GitBaseline, root: URL) {
        guard let repo = try? GitRepository.open(at: root) else { return }
        repo.releaseBaseline(baseline)
    }

    /// Reads the blob bytes of `relativePath` from `snapshot` commit in `root`, or nil if absent.
    /// Used offline to flag diagnostics whose local file changed since the run's baseline.
    public static func blob(at relativePath: String, in snapshot: CommitID, root: URL) -> Data? {
        guard let repo = try? GitRepository.open(at: root) else { return nil }
        return repo.blob(at: relativePath, in: snapshot)
    }

    /// The contents of `hashes` this repository has. Others are left out.
    public static func blobs(_ hashes: Set<String>, root: URL) throws -> [String: Data] {
        let repo = try GitRepository.open(at: root)
        return hashes.reduce(into: [:]) { $0[$1] = repo.blob($1) }
    }
}

extension GitRepository {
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
        return blob(entryOID)
    }

    func blob(_ hash: String) -> Data? {
        var oid = git_oid()
        guard git_oid_fromstr(&oid, hash) == 0 else { return nil }
        return blob(&oid)
    }

    private func blob(_ oid: UnsafePointer<git_oid>) -> Data? {
        var blob: OpaquePointer?
        guard git_blob_lookup(&blob, pointer, oid) == 0, let blob else { return nil }
        defer { git_blob_free(blob) }
        let size = Int(git_blob_rawsize(blob))
        guard size >= 0 else { return nil }
        if size == 0 { return Data() }
        guard let raw = git_blob_rawcontent(blob) else { return nil }
        return Data(bytes: raw, count: size)
    }
    func transferPreview(workspace: URL, root: URL, drafts: [String]) throws -> GitTransfer.Preview {
        let status = try self.status()
        let head = try status.head.map { try CommitID($0) }
        var problems: [String] = []

        if git_repository_is_shallow(pointer) == 1 {
            problems.append("This is a shallow clone, so part of its history isn’t on this device. Fetch the full history first.")
        }
        let conflicted = status.entries.filter(\.conflicted).map(\.path).sorted()
        if !conflicted.isEmpty {
            problems.append("Resolve the conflicts in \(conflicted.prefix(3).joined(separator: ", ")) first.")
        }
        if status.operation != "none" {
            problems.append("Finish or abort the \(status.operation) in progress first.")
        }
        for limitation in try limitations() {
            switch limitation {
            case .submodules(let paths):
                problems.append("Submodules (\(paths.prefix(3).joined(separator: ", "))) can’t be sent yet.")
            case .filters(let names):
                problems.append("Git filters (\(names.prefix(3).joined(separator: ", "))) can’t be sent from this device yet.")
            case .unsupportedRepository(let message):
                problems.append(message)
            case .hooks, .staleLocks:
                break
            }
        }

        var indexOIDString = ""
        var trackedOIDString = ""

        if conflicted.isEmpty {
            do {
                let trees = try inMemoryTrees()
                indexOIDString = Self.hex(trees.index)
                trackedOIDString = Self.hex(trees.tracked)
            } catch let error as GitError {
                problems.append(error.message)
            }
        }

        let untracked = status.entries
            .filter { $0.worktree == "?" && !Self.isPrivate($0.path) }
            .map(\.path)
            .sorted()
        let sendableDrafts = try sendableDraftPaths(drafts).sorted()

        return GitTransfer.Preview(
            root: root,
            workspace: workspace,
            head: head,
            branch: status.branch,
            untracked: untracked,
            drafts: sendableDrafts,
            problems: problems,
            index: indexOIDString,
            tracked: trackedOIDString
        )
    }

    func commitPreview(workspace: URL, root: URL) throws -> GitTransfer.CommitPreview {
        let status = try self.status()
        let head = try status.head.map { try CommitID($0) }
        if let problem = GitTransfer.worktreeProblem(hasCommit: head != nil, branch: status.branch) { throw GitSnapshot.Failure.refused(problem) }
        guard let head, let branch = status.branch else { throw GitSnapshot.Failure.refused("Check out a branch to create worktrees.") }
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
        return GitTransfer.CommitPreview(root: root, workspace: workspace, head: head, branch: branch,
                                         hasUncommittedEdits: status.entries.contains { !Self.isPrivate($0.path) },
                                         branches: Set(try branches().map(\.name)), commits: commits, unpushed: unpushed, hasRemotes: try hasRemotes())
    }

    func transferSummary(_ preview: GitTransfer.Preview) throws -> GitTransfer.Summary {
        func tree(_ hex: String) throws -> OpaquePointer? {
            var oid = git_oid(), tree: OpaquePointer?
            try GitError.check(git_oid_fromstr(&oid, hex))
            try GitError.check(git_tree_lookup(&tree, pointer, &oid))
            return tree
        }
        let index = try tree(preview.index)
        defer { git_tree_free(index) }
        let tracked = try tree(preview.tracked)
        defer { git_tree_free(tracked) }
        let head = try headTree()
        defer { if head != nil { git_tree_free(head) } }

        let changed = try changedPaths(from: head, to: index).union(changedPaths(from: index, to: tracked))
        let (commits, unpushed) = try commitCounts(head: preview.head)
        return GitTransfer.Summary(commits: commits, unpushed: unpushed, hasRemotes: try hasRemotes(),
                                   changedFiles: changed.count, externalLinks: Self.externalLinks(in: tracked, root: preview.root))
    }

    func captureBaseline(_ preview: GitTransfer.Preview, untracked: [String], drafts: [String: Data]) throws -> GitBaseline {
        guard preview.problems.isEmpty else { throw GitSnapshot.Failure.refused(preview.problems[0]) }
        let currentHead = try headCommit().map { try CommitID($0.id) }
        guard currentHead == preview.head else {
            throw GitSnapshot.Failure.refused("HEAD moved after the preview. Preview again.")
        }
        let trees = try inMemoryTrees()
        guard Self.hex(trees.index) == preview.index else {
            throw GitSnapshot.Failure.refused("Staged changes changed after the preview. Preview again.")
        }
        guard Self.hex(trees.tracked) == preview.tracked else {
            throw GitSnapshot.Failure.refused("Files changed after the preview. Preview again.")
        }
        let offered = Set(preview.untracked)
        guard untracked.allSatisfy(offered.contains), Set(drafts.keys).isSubset(of: Set(preview.drafts)) else {
            throw GitSnapshot.Failure.refused("Choose files from the preview.")
        }
        let built = try baseline(untracked: untracked, drafts: drafts)
        return GitBaseline(
            snapshot: try CommitID(built.snapshot),
            index: try CommitID(built.index),
            head: try built.head.map { try CommitID($0) },
            branch: preview.branch
        )
    }

    /// Build a v2 Git bundle containing `baseline.snapshot` and every object it needs that isn't
    /// reachable from `haves`. Returns nil when `haves` already contains `baseline.snapshot`.
    func bundle(_ baseline: GitBaseline, excluding haves: [CommitID]) throws -> Data? {
        try bundle(baseline.snapshot, named: GitBaseline.snapshotRef(baseline.snapshot), excluding: haves)
    }

    /// The same for any commit, called `ref` in the bundle.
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

    func releaseBaseline(_ baseline: GitBaseline) {
        _ = git_reference_remove(pointer, GitBaseline.snapshotRef(baseline.snapshot))
    }

    // MARK: Internals

    /// Compute the staged tree and tracked working tree in memory without touching the live index.
    private func inMemoryTrees() throws -> (index: git_oid, tracked: git_oid) {
        let index = try self.index()
        defer { git_index_free(index) }
        defer { _ = git_index_read(index, 1) }
        let parent = try headCommitObject()
        defer { if parent != nil { git_commit_free(parent) } }
        try resetPrivate(index, head: parent)
        var staged = git_oid()
        try GitError.check(git_index_write_tree(&staged, index))
        try GitError.check(git_index_update_all(index, nil, nil, nil))
        try resetPrivate(index, head: parent)
        var tracked = git_oid()
        try GitError.check(git_index_write_tree(&tracked, index))
        return (staged, tracked)
    }

    /// Changed paths, with a rename under its new name only.
    private func changedPaths(from oldTree: OpaquePointer?, to newTree: OpaquePointer?) throws -> Set<String> {
        var options = git_diff_options()
        try GitError.check(git_diff_options_init(&options, UInt32(GIT_DIFF_OPTIONS_VERSION)))
        var diff: OpaquePointer?
        try GitError.check(git_diff_tree_to_tree(&diff, pointer, oldTree, newTree, &options))
        defer { git_diff_free(diff) }

        var find = git_diff_find_options()
        try GitError.check(git_diff_find_options_init(&find, UInt32(GIT_DIFF_FIND_OPTIONS_VERSION)))
        find.flags = GIT_DIFF_FIND_RENAMES.rawValue
        try GitError.check(git_diff_find_similar(diff, &find))

        return Set((0..<git_diff_num_deltas(diff)).compactMap { index in
            guard let delta = git_diff_get_delta(diff, index)?.pointee else { return nil }
            return (delta.new_file.path ?? delta.old_file.path).map { String(cString: $0) }
        })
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

    private func sendableDraftPaths(_ paths: [String]) throws -> [String] {
        let index = try self.index()
        defer { git_index_free(index) }
        return paths.filter { path in
            guard !Self.isPrivate(path) else { return false }
            if git_index_get_bypath(index, path, 0) != nil { return true }
            var ignored: Int32 = 0
            if git_ignore_path_is_ignored(&ignored, pointer, path) == 0, ignored != 0 { return false }
            return true
        }
    }

    private static func externalLinks(in tree: OpaquePointer?, root: URL) -> [String] {
        guard let tree else { return [] }
        final class Collector {
            let root: URL
            let rootPath: String
            var links: [String] = []
            init(root: URL) {
                self.root = root
                self.rootPath = FileNode.canonical(root).path
            }
        }
        let collector = Collector(root: root)
        let payload = Unmanaged.passUnretained(collector).toOpaque()
        _ = git_tree_walk(tree, GIT_TREEWALK_PRE, { prefix, entry, payload in
            guard let entry, let payload, git_tree_entry_filemode(entry) == GIT_FILEMODE_LINK,
                  let namePtr = git_tree_entry_name(entry) else { return 0 }
            let collector = Unmanaged<Collector>.fromOpaque(payload).takeUnretainedValue()
            let dir = prefix.map { String(cString: $0) } ?? ""
            let path = dir + String(cString: namePtr)
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: collector.root.appending(path: path).path) {
                let base = target.hasPrefix("/") ? URL(fileURLWithPath: target)
                    : collector.root.appending(path: path).deletingLastPathComponent().appending(path: target)
                let resolved = base.standardizedFileURL.path
                if resolved != collector.rootPath && !resolved.hasPrefix(collector.rootPath + "/") {
                    collector.links.append(path)
                }
            }
            return 0
        }, payload)
        return collector.links.sorted()
    }
}
