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
        versions: { paths, commit, root in try await Task.detached { try GitRepository.open(at: root).versions(of: paths, in: commit) }.value },
        fastForward: { commit, settled, root in try await Task.detached { try GitRepository.open(at: root).take(commit, settled) }.value })
}

extension GitRepository {
    /// Fast-forward HEAD and its branch to a commit that's here, with the files.
    fileprivate func take(_ commit: CommitID, _ settled: [SettledFile]) throws {
        guard let head = try headCommitObject() else { throw GitSnapshot.Failure.refused("There’s no commit here yet.") }
        defer { git_commit_free(head) }
        guard try contains(CommitID(Self.hex(git_commit_id(head).pointee)), in: commit) else {
            throw GitSnapshot.Failure.refused("The commit doesn’t follow the one checked out here.")
        }
        var target = git_oid()
        try GitError.check(git_oid_fromstr(&target, commit.value))
        do {
            let written = settled.filter { $0.outcome != .asIs }
            try FileBackup.protecting(written.map(\.path), in: workingDirectory ?? gitDirectory) {
                for file in written { try write(file) }
                try fastForward(try currentBranch().map { "refs/heads/\($0)" } ?? "HEAD", to: target, message: "pre: commit from a host",
                                keepingIgnored: true, settled: settled.map { ($0.path, $0.there) })
            }
        } catch let error as GitError where error.code == GIT_ECONFLICT.rawValue {
            let own = Set(settled.map(\.path))
            let files = try added(from: head, to: target).filter { !own.contains($0) && WorktreeFiles.exists((workingDirectory ?? gitDirectory).appending(path: $0).path) }
            throw files.isEmpty ? error : GitSnapshot.Failure.refused("These files here would be overwritten: \(files.prefix(5).joined(separator: ", ")). Move them away first.")
        }
    }

    fileprivate func versions(of paths: Set<String>, in commit: CommitID) throws -> [String: String] {
        var oid = git_oid(), object: OpaquePointer?, tree: OpaquePointer?
        defer {
            git_tree_free(tree)
            git_commit_free(object)
        }
        try GitError.check(git_oid_fromstr(&oid, commit.value))
        try GitError.check(git_commit_lookup(&object, pointer, &oid))
        try GitError.check(git_commit_tree(&tree, object))
        var versions: [String: String] = [:]
        for path in paths {
            var entry: OpaquePointer?
            let code = git_tree_entry_bypath(&entry, tree, path)
            if code == GIT_ENOTFOUND.rawValue { continue }
            try GitError.check(code)
            defer { git_tree_entry_free(entry) }
            guard git_tree_entry_type(entry) != GIT_OBJECT_TREE else { continue }
            versions[path] = String(git_tree_entry_filemode(entry).rawValue, radix: 8) + " " + Self.hex(git_tree_entry_id(entry).pointee)
        }
        return versions
    }

    /// Write what was decided for a file, with this repository's line endings.
    private func write(_ file: SettledFile) throws {
        let url = (workingDirectory ?? gitDirectory).appending(path: file.path)
        var oid = git_oid(), mode: String
        switch file.outcome {
        case .asIs: return
        case .merged(let text, let merged):
            mode = merged
            try text.withUnsafeBytes { try GitError.check(git_blob_create_from_buffer(&oid, pointer, $0.baseAddress, $0.count)) }
        case .committed:
            guard !SyncedFile.isMissing(file.there) else { return try FileBackup.remove(url) }
            let parts = file.there.split(separator: " ").map(String.init)
            mode = parts[0]
            try GitError.check(git_oid_fromstr(&oid, parts[1]))
        }
        guard ["100644", "100755", "120000"].contains(mode) else { throw GitSnapshot.Failure.refused("\(file.path) isn’t an ordinary file.") }
        var blob: OpaquePointer?, options = git_blob_filter_options(), text = git_buf()
        defer {
            git_buf_dispose(&text)
            git_blob_free(blob)
        }
        try GitError.check(git_blob_lookup(&blob, pointer, &oid))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if mode == "120000" {
            let target = String(decoding: UnsafeRawBufferPointer(start: git_blob_rawcontent(blob), count: Int(git_blob_rawsize(blob))), as: UTF8.self)
            try FileBackup.remove(url)
            return try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
        }
        try GitError.check(git_blob_filter_options_init(&options, UInt32(GIT_BLOB_FILTER_OPTIONS_VERSION)))
        // On by default, this returns nothing at all for a binary file. The filters tell by themselves, as in Git.
        options.flags &= ~GIT_BLOB_FILTER_CHECK_FOR_BINARY.rawValue
        try GitError.check(git_blob_filter(&text, blob, file.path, &options))
        try (text.ptr.map { Data(bytes: $0, count: text.size) } ?? Data()).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: mode == "100755" ? 0o755 : 0o644], ofItemAtPath: url.path)
    }

    /// Paths `target` has that `head` doesn't.
    private func added(from head: OpaquePointer, to target: git_oid) throws -> [String] {
        try changed(from: head, to: target).filter(\.isAdded).map(\.path)
    }

    private func changed(from head: OpaquePointer, to target: git_oid) throws -> [(path: String, isAdded: Bool)] {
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
            guard let delta = git_diff_get_delta(diff, index)?.pointee else { return nil }
            return (delta.new_file.path ?? delta.old_file.path).map { (String(cString: $0), delta.status == GIT_DELTA_ADDED) }
        }
    }

    /// The paths that change from HEAD to `target`, for a checkout that leaves some alone.
    func changedPaths(to target: git_oid) throws -> [String] {
        guard let head = try headCommitObject() else { return [] }
        defer { git_commit_free(head) }
        return try changed(from: head, to: target).map(\.path)
    }

    /// Put exact versions in the index. Files aren't touched.
    func stage(_ versions: [(path: String, version: String)]) throws {
        let index = try self.index()
        defer { git_index_free(index) }
        for (path, version) in versions {
            guard !SyncedFile.isMissing(version) else {
                try GitError.check(git_index_remove_bypath(index, path))
                continue
            }
            let parts = version.split(separator: " ").map(String.init)
            var entry = git_index_entry()
            entry.mode = UInt32(parts[0], radix: 8) ?? 0
            try GitError.check(git_oid_fromstr(&entry.id, parts[1]))
            try path.withCString {
                entry.path = $0
                try GitError.check(git_index_add(index, &entry))
            }
        }
        try GitError.check(git_index_write(index))
    }
}
