import Clibgit2
import Darwin
import EditorCore
import Foundation
import PreGitShim

// The Git contract's operations on libgit2 (plan step 26). Results use Git's own vocabulary
// (status letters, refnames, hunk ranges) so they compare directly with host Git.
// .agents/skills/source-control/references/git-contract.md defines each operation.

/// One changed path, as `git status --porcelain=v2` reports it: `.` for an unchanged side,
/// `?` in the worktree column for an untracked file, and `UU`/`AA`/`DU`/… for conflicts.
public struct GitStatusEntry: Equatable, Sendable, Codable {
    public var path: String
    public var original: String?
    public var index: String
    public var worktree: String
    public var conflicted: Bool
}

public struct GitRepositoryStatus: Equatable, Sendable {
    /// The branch HEAD names, also when it has no commit yet; nil when detached.
    public var branch: String?
    /// The commit HEAD points to; nil on an unborn branch.
    public var head: String?
    /// The upstream's short name, such as `origin/main`.
    public var upstream: String?
    public var ahead = 0
    public var behind = 0
    /// `none`, `merge`, `rebase`, `cherry-pick` or `revert`.
    public var operation = "none"
    public var entries: [GitStatusEntry] = []
}

/// A repository feature the embedded backend can't honor. Writes it would bypass are refused.
public enum GitLimitation: Equatable, Sendable, CustomStringConvertible {
    /// Executable hooks that host Git would run (names), or a `core.hooksPath`.
    case hooks([String])
    /// Clean/smudge filters named by attributes, such as `lfs`, configured or not.
    case filters([String])
    /// Gitlinks in the index (paths).
    case submodules([String])
    /// Lock files another process left (paths relative to the Git directory).
    case staleLocks([String])
    /// The repository can't be opened at all (reftable, SHA-256, unknown extensions).
    case unsupportedRepository(String)

    public var description: String {
        switch self {
        case .hooks(let names): "Hooks don't run in embedded Git: \(names.joined(separator: ", "))"
        case .filters(let names): "Filters aren't supported in embedded Git: \(names.joined(separator: ", "))"
        case .submodules(let paths): "Submodules aren't supported in embedded Git: \(paths.joined(separator: ", "))"
        case .staleLocks(let paths): "Another Git process left lock files: \(paths.joined(separator: ", "))"
        case .unsupportedRepository(let message): "Embedded Git can't open this repository: \(message)"
        }
    }
}

/// Kinds of writes, for deciding which limitations block them.
public enum GitWriteKind: Sendable {
    case stage, unstage, applyToIndex, commit, branch, checkout, discard, snapshot
}

extension GitRepository {
    /// Limitations found without changing anything. Unsupported formats show up as an open failure.
    public static func limitations(at url: URL) -> [GitLimitation] {
        do { return try open(at: url).limitations() } catch {
            return [.unsupportedRepository((error as? GitError)?.message ?? "\(error)")]
        }
    }

    public func limitations() throws -> [GitLimitation] {
        var result: [GitLimitation] = []
        let gitDir = URL(fileURLWithPath: String(cString: git_repository_path(pointer)), isDirectory: true)
        let fm = FileManager.default

        var hooksDir = gitDir.appending(path: "hooks", directoryHint: .isDirectory)
        if let custom = try configString("core.hooksPath") {
            hooksDir = URL(fileURLWithPath: custom, relativeTo: workingDirectory ?? gitDir).standardizedFileURL
        }
        let hooks = ((try? fm.contentsOfDirectory(atPath: hooksDir.path)) ?? [])
            .filter { !$0.hasSuffix(".sample") && fm.isExecutableFile(atPath: hooksDir.appending(path: $0).path) }
            .sorted()
        if !hooks.isEmpty { result.append(.hooks(hooks)) }

        let index = try self.index()
        defer { git_index_free(index) }
        var attributeFiles = [gitDir.appending(path: "info/attributes")]
        var gitlinks: [String] = []
        for i in 0..<git_index_entrycount(index) {
            guard let entry = git_index_get_byindex(index, i)?.pointee else { continue }
            let path = String(cString: entry.path)
            if entry.mode == GIT_FILEMODE_COMMIT.rawValue { gitlinks.append(path) }
            if (path as NSString).lastPathComponent == ".gitattributes", let root = workingDirectory {
                attributeFiles.append(root.appending(path: path))
            }
        }
        if let root = workingDirectory { attributeFiles.append(root.appending(path: ".gitattributes")) }
        var filters = Set<String>()
        for file in Set(attributeFiles) {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for token in text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }) where token.hasPrefix("filter=") {
                // The attribute alone counts: a clone of an LFS repository has it without any filter
                // configuration (git lfs install writes that globally), and committing raw bytes there
                // would put binaries where collaborators expect pointers.
                filters.insert(String(token.dropFirst("filter=".count)))
            }
        }
        if !filters.isEmpty { result.append(.filters(filters.sorted())) }
        if !gitlinks.isEmpty { result.append(.submodules(gitlinks.sorted())) }

        var locks: [String] = []
        if let walker = fm.enumerator(at: gitDir, includingPropertiesForKeys: nil) {
            for case let url as URL in walker where url.pathExtension == "lock" {
                locks.append(String(url.path.dropFirst(gitDir.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            }
        }
        if !locks.isEmpty { result.append(.staleLocks(locks.sorted())) }
        return result
    }

    /// The limitation that makes `kind` unsafe here, if any. Lock files aren't preempted: libgit2
    /// fails at once with `GIT_ELOCKED` and leaves foreign locks alone.
    public func blockingLimitation(for kind: GitWriteKind) throws -> GitLimitation? {
        try limitations().first { limitation in
            switch limitation {
            case .hooks: kind == .commit
            case .filters, .submodules: true
            case .staleLocks, .unsupportedRepository: false
            }
        }
    }

    // MARK: Reads

    public func status() throws -> GitRepositoryStatus {
        var result = GitRepositoryStatus()
        var headRef: OpaquePointer?
        let headCode = git_repository_head(&headRef, pointer)
        defer { if headRef != nil { git_reference_free(headRef) } }
        if headCode == GIT_EUNBORNBRANCH.rawValue || headCode == GIT_ENOTFOUND.rawValue {
            var symbolic: OpaquePointer?
            try GitError.check(git_reference_lookup(&symbolic, pointer, "HEAD"))
            defer { git_reference_free(symbolic) }
            result.branch = git_reference_symbolic_target(symbolic).map { Self.branchName(String(cString: $0)) }
        } else {
            try GitError.check(headCode)
            result.head = git_reference_target(headRef).map { Self.hex($0.pointee) }
            if git_repository_head_detached(pointer) != 1 {
                result.branch = Self.branchName(String(cString: git_reference_name(headRef)))
                var upstream: OpaquePointer?
                if git_branch_upstream(&upstream, headRef) == 0 {
                    defer { git_reference_free(upstream) }
                    result.upstream = String(cString: git_reference_shorthand(upstream))
                    if let local = git_reference_target(headRef), let remote = git_reference_target(upstream) {
                        var ahead = 0, behind = 0
                        try GitError.check(git_graph_ahead_behind(&ahead, &behind, pointer, local, remote))
                        (result.ahead, result.behind) = (ahead, behind)
                    }
                }
            }
        }
        result.operation = operation()

        var options = git_status_options()
        try GitError.check(git_status_options_init(&options, UInt32(GIT_STATUS_OPTIONS_VERSION)))
        options.show = GIT_STATUS_SHOW_INDEX_AND_WORKDIR
        options.flags = GIT_STATUS_OPT_INCLUDE_UNTRACKED.rawValue | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS.rawValue
            | GIT_STATUS_OPT_RENAMES_HEAD_TO_INDEX.rawValue | GIT_STATUS_OPT_SORT_CASE_SENSITIVELY.rawValue
        var list: OpaquePointer?
        try GitError.check(git_status_list_new(&list, pointer, &options))
        defer { git_status_list_free(list) }
        let index = try self.index()
        defer { git_index_free(index) }
        for i in 0..<git_status_list_entrycount(list) {
            guard let entry = git_status_byindex(list, i)?.pointee else { continue }
            let flags = entry.status.rawValue
            func has(_ flag: git_status_t) -> Bool { flags & flag.rawValue != 0 }
            if has(GIT_STATUS_IGNORED) { continue }
            let staged = entry.head_to_index?.pointee
            let unstaged = entry.index_to_workdir?.pointee
            let path = (staged?.new_file.path ?? unstaged?.new_file.path).map { String(cString: $0) } ?? ""
            if has(GIT_STATUS_CONFLICTED) {
                let code = try conflictCode(path, index: index)
                result.entries.append(.init(path: path, original: nil, index: String(code.first!),
                                            worktree: String(code.last!), conflicted: true))
                continue
            }
            if has(GIT_STATUS_WT_NEW) && staged == nil {
                result.entries.append(.init(path: path, original: nil, index: ".", worktree: "?", conflicted: false))
                continue
            }
            let indexLetter = has(GIT_STATUS_INDEX_NEW) ? "A" : has(GIT_STATUS_INDEX_DELETED) ? "D"
                : has(GIT_STATUS_INDEX_RENAMED) ? "R" : has(GIT_STATUS_INDEX_TYPECHANGE) ? "T"
                : has(GIT_STATUS_INDEX_MODIFIED) ? "M" : "."
            let worktreeLetter = has(GIT_STATUS_WT_DELETED) ? "D" : has(GIT_STATUS_WT_TYPECHANGE) ? "T"
                : has(GIT_STATUS_WT_MODIFIED) ? "M" : "."
            let original = has(GIT_STATUS_INDEX_RENAMED) ? staged?.old_file.path.map { String(cString: $0) } : nil
            result.entries.append(.init(path: path, original: original, index: indexLetter,
                                        worktree: worktreeLetter, conflicted: false))
        }
        return result
    }

    /// Commits reachable from HEAD, newest first; empty on an unborn branch.
    public func history(limit: Int = 100) throws -> [GitHistoryEntry] {
        guard try headCommit() != nil else { return [] }
        var walk: OpaquePointer?
        try GitError.check(git_revwalk_new(&walk, pointer))
        defer { git_revwalk_free(walk) }
        try GitError.check(git_revwalk_sorting(walk, GIT_SORT_TIME.rawValue))
        try GitError.check(git_revwalk_push_head(walk))
        var result: [GitHistoryEntry] = []
        var oid = git_oid()
        while result.count < limit, git_revwalk_next(&oid, walk) == 0 {
            var commit: OpaquePointer?
            try GitError.check(git_commit_lookup(&commit, pointer, &oid))
            defer { git_commit_free(commit) }
            let parents = (0..<git_commit_parentcount(commit)).map { Self.hex(git_commit_parent_id(commit, $0).pointee) }
            result.append(.init(id: Self.hex(oid), parents: parents,
                                subject: git_commit_summary(commit).map { String(cString: $0) } ?? ""))
        }
        return result
    }

    /// Staged (HEAD to index) or unstaged (index to worktree) changes as hunks, without renames.
    public func diff(staged: Bool) throws -> [GitFileDiff] {
        var options = git_diff_options()
        try GitError.check(git_diff_options_init(&options, UInt32(GIT_DIFF_OPTIONS_VERSION)))
        options.context_lines = 3
        var diff: OpaquePointer?
        if staged {
            let tree = try headTree()
            defer { if tree != nil { git_tree_free(tree) } }
            try GitError.check(git_diff_tree_to_index(&diff, pointer, tree, nil, &options))
        } else {
            try GitError.check(git_diff_index_to_workdir(&diff, pointer, nil, &options))
        }
        defer { git_diff_free(diff) }
        var files: [GitFileDiff] = []
        for i in 0..<git_diff_num_deltas(diff) {
            var patch: OpaquePointer?
            try GitError.check(git_patch_from_diff(&patch, diff, i))
            defer { git_patch_free(patch) }
            guard let delta = git_patch_get_delta(patch)?.pointee else { continue }
            let path = String(cString: (delta.new_file.path ?? delta.old_file.path)!)
            var file = GitFileDiff(path: path, binary: delta.flags & GIT_DIFF_FLAG_BINARY.rawValue != 0, hunks: [])
            for h in 0..<git_patch_num_hunks(patch) {
                var hunkPointer: UnsafePointer<git_diff_hunk>?
                var lineCount = 0
                try GitError.check(git_patch_get_hunk(&hunkPointer, &lineCount, patch, h))
                guard let hunk = hunkPointer?.pointee else { continue }
                var lines: [String] = []
                for l in 0..<lineCount {
                    var linePointer: UnsafePointer<git_diff_line>?
                    try GitError.check(git_patch_get_line_in_hunk(&linePointer, patch, h, l))
                    guard let line = linePointer?.pointee, [" ", "+", "-"].contains(Character(UnicodeScalar(UInt8(bitPattern: line.origin)))) else { continue }
                    var text = String(decoding: UnsafeRawBufferPointer(start: line.content, count: line.content_len), as: UTF8.self)
                    if text.hasSuffix("\n") { text.removeLast() }
                    lines.append(String(Character(UnicodeScalar(UInt8(bitPattern: line.origin)))) + text)
                }
                file.hunks.append(.init(oldStart: Int(hunk.old_start), oldLines: Int(hunk.old_lines),
                                        newStart: Int(hunk.new_start), newLines: Int(hunk.new_lines), lines: lines))
            }
            files.append(file)
        }
        return files
    }

    /// Added and removed lines per path, as `git diff [--cached] --numstat` reports them: renames
    /// detected (keyed by the new path, as status shows them) and binary files left out.
    public func lineStats(staged: Bool) throws -> [String: (added: Int, removed: Int)] {
        var options = git_diff_options()
        try GitError.check(git_diff_options_init(&options, UInt32(GIT_DIFF_OPTIONS_VERSION)))
        var diff: OpaquePointer?
        if staged {
            let tree = try headTree()
            defer { if tree != nil { git_tree_free(tree) } }
            try GitError.check(git_diff_tree_to_index(&diff, pointer, tree, nil, &options))
        } else {
            try GitError.check(git_diff_index_to_workdir(&diff, pointer, nil, &options))
        }
        defer { git_diff_free(diff) }
        var find = git_diff_find_options()
        try GitError.check(git_diff_find_options_init(&find, UInt32(GIT_DIFF_FIND_OPTIONS_VERSION)))
        find.flags = GIT_DIFF_FIND_RENAMES.rawValue
        try GitError.check(git_diff_find_similar(diff, &find))
        var result: [String: (added: Int, removed: Int)] = [:]
        for i in 0..<git_diff_num_deltas(diff) {
            var patch: OpaquePointer?
            try GitError.check(git_patch_from_diff(&patch, diff, i))
            defer { git_patch_free(patch) }
            guard let delta = git_patch_get_delta(patch)?.pointee, delta.flags & GIT_DIFF_FLAG_BINARY.rawValue == 0,
                  let path = delta.new_file.path ?? delta.old_file.path else { continue }
            var context = 0, added = 0, removed = 0
            try GitError.check(git_patch_line_stats(&context, &added, &removed, patch))
            result[String(cString: path)] = (added, removed)
        }
        return result
    }

    /// One file's staged or unstaged patch as `git diff` prints it, for building hunk patches.
    /// `path` is literal. Empty when the file has no change on that side.
    public func patchText(for path: String, staged: Bool) throws -> Data {
        var options = git_diff_options()
        try GitError.check(git_diff_options_init(&options, UInt32(GIT_DIFF_OPTIONS_VERSION)))
        options.context_lines = 3
        options.flags |= GIT_DIFF_DISABLE_PATHSPEC_MATCH.rawValue
        var diff: OpaquePointer?
        try Self.withStrarray([path]) { array in
            options.pathspec = array.pointee
            if staged {
                let tree = try headTree()
                defer { if tree != nil { git_tree_free(tree) } }
                try GitError.check(git_diff_tree_to_index(&diff, pointer, tree, nil, &options))
            } else {
                try GitError.check(git_diff_index_to_workdir(&diff, pointer, nil, &options))
            }
        }
        defer { git_diff_free(diff) }
        var buffer = git_buf()
        defer { git_buf_dispose(&buffer) }
        try GitError.check(git_diff_to_buf(&buffer, diff, GIT_DIFF_FORMAT_PATCH))
        return buffer.ptr.map { Data(bytes: $0, count: buffer.size) } ?? Data()
    }

    public func branches() throws -> [GitBranchInfo] {
        var iterator: OpaquePointer?
        try GitError.check(git_branch_iterator_new(&iterator, pointer, GIT_BRANCH_LOCAL))
        defer { git_branch_iterator_free(iterator) }
        var result: [GitBranchInfo] = []
        var ref: OpaquePointer?
        var type = GIT_BRANCH_LOCAL
        while git_branch_next(&ref, &type, iterator) == 0 {
            defer { git_reference_free(ref) }
            var upstream: OpaquePointer?
            let upstreamName: String? = git_branch_upstream(&upstream, ref) == 0
                ? String(cString: git_reference_shorthand(upstream)) : nil
            if upstream != nil { git_reference_free(upstream) }
            result.append(.init(name: Self.branchName(String(cString: git_reference_name(ref))),
                                upstream: upstreamName, isHead: git_branch_is_head(ref) == 1))
        }
        return result.sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
    }

    public func conflicts() throws -> [GitConflict] {
        let index = try self.index()
        defer { git_index_free(index) }
        var iterator: OpaquePointer?
        try GitError.check(git_index_conflict_iterator_new(&iterator, index))
        defer { git_index_conflict_iterator_free(iterator) }
        var result: [GitConflict] = []
        var ancestor: UnsafePointer<git_index_entry>?, ours: UnsafePointer<git_index_entry>?, theirs: UnsafePointer<git_index_entry>?
        while git_index_conflict_next(&ancestor, &ours, &theirs, iterator) == 0 {
            let sides = [(1, ancestor), (2, ours), (3, theirs)].compactMap { stage, entry in
                entry.map { GitConflictSide(stage: stage, mode: String($0.pointee.mode, radix: 8), id: Self.hex($0.pointee.id)) }
            }
            let path = [ancestor, ours, theirs].compactMap { $0 }.first.map { String(cString: $0.pointee.path) } ?? ""
            result.append(.init(path: path, sides: sides))
        }
        return result
    }

    // MARK: Writes

    /// Unstages whole paths: each goes back to its HEAD entry, or leaves the index if HEAD lacks it.
    /// Paths are literal (no pathspec patterns). Pass both halves of a rename.
    public func unstage(_ paths: [String]) throws {
        let index = try self.index()
        defer { git_index_free(index) }
        let tree = try headTree()
        defer { if tree != nil { git_tree_free(tree) } }
        for path in paths {
            var entry: OpaquePointer?
            if let tree, git_tree_entry_bypath(&entry, tree, path) == 0 {
                defer { git_tree_entry_free(entry) }
                var indexEntry = git_index_entry()
                indexEntry.mode = git_tree_entry_filemode(entry).rawValue
                indexEntry.id = git_tree_entry_id(entry).pointee
                try path.withCString { cPath in
                    indexEntry.path = cPath
                    try GitError.check(git_index_add(index, &indexEntry))
                }
            } else {
                try GitError.check(git_index_remove_bypath(index, path))
            }
        }
        try GitError.check(git_index_write(index))
    }

    /// Applies a unified-diff patch (one file's header plus hunks) to the index only, like
    /// `git apply --cached`; `reverse` unstages it. The worktree isn't touched.
    public func applyToIndex(_ patch: Data, reverse: Bool = false) throws {
        let text = reverse ? Self.reversedPatch(patch) : patch
        var diff: OpaquePointer?
        try text.withUnsafeBytes { bytes in
            try GitError.check(git_diff_from_buffer(&diff, bytes.baseAddress?.assumingMemoryBound(to: CChar.self), bytes.count))
        }
        defer { git_diff_free(diff) }
        try GitError.check(git_apply(pointer, diff, GIT_APPLY_LOCATION_INDEX, nil))
    }

    /// Applies a one-file patch to the worktree only, like `git apply [-R]`; the index isn't touched.
    public func applyToWorktree(_ patch: Data, reverse: Bool = false) throws {
        let text = reverse ? Self.reversedPatch(patch) : patch
        var diff: OpaquePointer?
        try text.withUnsafeBytes { bytes in
            try GitError.check(git_diff_from_buffer(&diff, bytes.baseAddress?.assumingMemoryBound(to: CChar.self), bytes.count))
        }
        defer { git_diff_free(diff) }
        try GitError.check(git_apply(pointer, diff, GIT_APPLY_LOCATION_WORKDIR, nil))
    }

    /// Creates `name` at HEAD and makes it current, keeping the index and worktree.
    public func createBranch(_ name: String) throws {
        guard let head = try headCommit() else { throw GitError(code: -1, message: "HEAD has no commit to branch from.") }
        var oid = git_oid()
        try GitError.check(git_oid_fromstr(&oid, head.id))
        var commit: OpaquePointer?
        try GitError.check(git_commit_lookup(&commit, pointer, &oid))
        defer { git_commit_free(commit) }
        var ref: OpaquePointer?
        try GitError.check(git_branch_create(&ref, pointer, name, commit, 0))
        defer { git_reference_free(ref) }
        try GitError.check(git_repository_set_head(pointer, git_reference_name(ref)))
    }

    /// Switches to local branch `name`, refusing (`GIT_ECONFLICT`) when local changes would be overwritten.
    public func switchBranch(_ name: String) throws {
        var ref: OpaquePointer?
        try GitError.check(git_branch_lookup(&ref, pointer, name, GIT_BRANCH_LOCAL))
        defer { git_reference_free(ref) }
        var target: OpaquePointer?
        try GitError.check(git_reference_peel(&target, ref, GIT_OBJECT_COMMIT))
        defer { git_object_free(target) }
        var options = git_checkout_options()
        try GitError.check(git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)))
        options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
        try GitError.check(git_checkout_tree(pointer, target, &options))
        try GitError.check(git_repository_set_head(pointer, git_reference_name(ref)))
    }

    /// Puts worktree files back to their index content, like `git restore --worktree`.
    public func discard(_ paths: [String]) throws {
        var options = git_checkout_options()
        try GitError.check(git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)))
        options.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue | GIT_CHECKOUT_DISABLE_PATHSPEC_MATCH.rawValue
        try Self.withStrarray(paths) { array in
            options.paths = array.pointee
            try GitError.check(git_checkout_index(pointer, nil, &options))
        }
    }

    /// Captures the tracked worktree as a commit on HEAD (or a root commit before the first
    /// commit) under `refs/pre/snapshots/<commit>`, and returns it with the staged tree. Builds
    /// both trees in memory: the live index file, HEAD and branches are untouched.
    public func snapshot(signature: GitSignature, message: String = "Pre snapshot\n") throws -> (commit: String, stagedTree: String) {
        let index = try self.index()
        defer { git_index_free(index) }
        // Throw away the in-memory additions; nothing here writes the index file.
        defer { _ = git_index_read(index, 1) }
        var staged = git_oid()
        try GitError.check(git_index_write_tree(&staged, index))
        try GitError.check(git_index_update_all(index, nil, nil, nil))
        var treeID = git_oid()
        try GitError.check(git_index_write_tree(&treeID, index))
        var tree: OpaquePointer?
        try GitError.check(git_tree_lookup(&tree, pointer, &treeID))
        defer { git_tree_free(tree) }
        let parent = try headCommitObject()
        defer { if parent != nil { git_commit_free(parent) } }
        let commitID = try createCommit(updating: nil, author: signature, committer: signature, message: message,
                                        tree: tree, parents: parent.map { [$0] } ?? [])
        var target = commitID
        var ref: OpaquePointer?
        try GitError.check(git_reference_create(&ref, pointer, "refs/pre/snapshots/\(Self.hex(commitID))", &target, 0, nil))
        git_reference_free(ref)
        return (Self.hex(commitID), Self.hex(staged))
    }

    /// libgit2 otherwise reads the user's global, XDG and system Git
    /// configuration. The contract harness points those at an empty folder, as host Git does
    /// with `GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1`.
    public static func ignoreUserConfiguration(emptyDirectory: URL) {
        EmbeddedGit.start()
        for level in [GIT_CONFIG_LEVEL_GLOBAL, GIT_CONFIG_LEVEL_XDG, GIT_CONFIG_LEVEL_SYSTEM, GIT_CONFIG_LEVEL_PROGRAMDATA] {
            _ = pre_git_set_config_search_path(level.rawValue, emptyDirectory.path)
        }
    }

    // MARK: Internals

    func createCommit(updating ref: String?, author: GitSignature, committer: GitSignature, message: String,
                      tree: OpaquePointer?, parents: [OpaquePointer?]) throws -> git_oid {
        let authorSignature = try author.make()
        defer { git_signature_free(authorSignature) }
        let committerSignature = try committer.make()
        defer { git_signature_free(committerSignature) }
        var commitID = git_oid()
        var parents = parents
        try parents.withUnsafeMutableBufferPointer { buffer in
            try GitError.check(git_commit_create(&commitID, pointer, ref, authorSignature, committerSignature, nil,
                                                 message, tree, buffer.count, buffer.baseAddress))
        }
        return commitID
    }

    func headCommitObject() throws -> OpaquePointer? {
        var oid = git_oid()
        let code = git_reference_name_to_id(&oid, pointer, "HEAD")
        if code == GIT_ENOTFOUND.rawValue || code == GIT_EUNBORNBRANCH.rawValue { return nil }
        try GitError.check(code)
        var commit: OpaquePointer?
        try GitError.check(git_commit_lookup(&commit, pointer, &oid))
        return commit
    }

    func headTree() throws -> OpaquePointer? {
        guard let commit = try headCommitObject() else { return nil }
        defer { git_commit_free(commit) }
        var tree: OpaquePointer?
        try GitError.check(git_commit_tree(&tree, commit))
        return tree
    }

    public func operation() -> String {
        switch UInt32(git_repository_state(pointer)) {
        case GIT_REPOSITORY_STATE_MERGE.rawValue: "merge"
        case GIT_REPOSITORY_STATE_REBASE.rawValue, GIT_REPOSITORY_STATE_REBASE_INTERACTIVE.rawValue,
             GIT_REPOSITORY_STATE_REBASE_MERGE.rawValue, GIT_REPOSITORY_STATE_APPLY_MAILBOX_OR_REBASE.rawValue: "rebase"
        case GIT_REPOSITORY_STATE_CHERRYPICK.rawValue, GIT_REPOSITORY_STATE_CHERRYPICK_SEQUENCE.rawValue: "cherry-pick"
        case GIT_REPOSITORY_STATE_REVERT.rawValue, GIT_REPOSITORY_STATE_REVERT_SEQUENCE.rawValue: "revert"
        default: "none"
        }
    }

    /// Porcelain v2's two letters for an unmerged path, from which stages exist.
    private func conflictCode(_ path: String, index: OpaquePointer) throws -> String {
        var ancestor: UnsafePointer<git_index_entry>?, ours: UnsafePointer<git_index_entry>?, theirs: UnsafePointer<git_index_entry>?
        try GitError.check(git_index_conflict_get(&ancestor, &ours, &theirs, index, path))
        switch (ancestor != nil, ours != nil, theirs != nil) {
        case (true, true, true): return "UU"
        case (false, true, true): return "AA"
        case (true, true, false): return "UD"
        case (true, false, true): return "DU"
        case (false, true, false): return "AU"
        case (false, false, true): return "UA"
        default: return "DD"
        }
    }

    public func configString(_ name: String) throws -> String? {
        var config: OpaquePointer?
        try GitError.check(git_repository_config_snapshot(&config, pointer))
        defer { git_config_free(config) }
        var value: UnsafePointer<CChar>?
        guard git_config_get_string(&value, config, name) == 0, let value else { return nil }
        return String(cString: value)
    }

    static func branchName(_ refname: String) -> String {
        refname.hasPrefix("refs/heads/") ? String(refname.dropFirst("refs/heads/".count)) : refname
    }

    static func withStrarray<T>(_ strings: [String], _ body: (UnsafeMutablePointer<git_strarray>) throws -> T) rethrows -> T {
        var pointers = strings.map { strdup($0) }
        defer { pointers.forEach { free($0) } }
        return try pointers.withUnsafeMutableBufferPointer { buffer in
            var array = git_strarray(strings: buffer.baseAddress, count: buffer.count)
            return try body(&array)
        }
    }

    /// The same patch in the other direction: hunk ranges and `+`/`-` lines swap, as do the
    /// `---`/`+++` names and new/deleted file modes. Hunk patches carry no renames or mode changes.
    static func reversedPatch(_ patch: Data) -> Data {
        var lines = patch.split(separator: 10, omittingEmptySubsequences: false).map { Data($0) }
        var inHunk = false
        func swapPrefix(_ line: Data, _ from: String, _ to: String) -> Data { Data(to.utf8) + line.dropFirst(from.utf8.count) }
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if line.starts(with: Data("@@ ".utf8)) {
                inHunk = true
                let text = String(decoding: line, as: UTF8.self)
                let parts = text.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false)
                if parts.count >= 3 {
                    let rest = parts.count == 4 ? " " + parts[3] : ""
                    lines[i] = Data("@@ -\(parts[2].dropFirst()) +\(parts[1].dropFirst())\(rest)".utf8)
                }
            } else if inHunk, line.first == UInt8(ascii: "+") {
                lines[i] = swapPrefix(line, "+", "-")
            } else if inHunk, line.first == UInt8(ascii: "-") {
                lines[i] = swapPrefix(line, "-", "+")
            } else if !inHunk, line.starts(with: Data("--- ".utf8)), i + 1 < lines.count, lines[i + 1].starts(with: Data("+++ ".utf8)) {
                // Swap the names but keep the a/ and b/ sides, which must match `diff --git`.
                let old = Data(line.dropFirst(4)), new = Data(lines[i + 1].dropFirst(4))
                // Names with a tab, quote or other special byte are C-quoted: "a/tab\there.txt".
                let devNull = Data("/dev/null".utf8), quote = UInt8(ascii: "\"")
                func renamed(_ side: Data, to prefix: String) -> Data {
                    if side == devNull { return side }
                    if side.first == quote { return Data([quote]) + Data(prefix.utf8) + Data(side.dropFirst(3)) }
                    return Data(prefix.utf8) + Data(side.dropFirst(2))
                }
                lines[i] = Data("--- ".utf8) + renamed(new, to: "a/")
                lines[i + 1] = Data("+++ ".utf8) + renamed(old, to: "b/")
                i += 1
            } else if !inHunk, line.starts(with: Data("new file mode ".utf8)) {
                lines[i] = swapPrefix(line, "new file mode ", "deleted file mode ")
            } else if !inHunk, line.starts(with: Data("deleted file mode ".utf8)) {
                lines[i] = swapPrefix(line, "deleted file mode ", "new file mode ")
            }
            i += 1
        }
        return Data(lines.joined(separator: [10]))
    }
}

extension GitSignature {
    func make() throws -> UnsafeMutablePointer<git_signature>? {
        var signature: UnsafeMutablePointer<git_signature>?
        let seconds = git_time_t(date.timeIntervalSince1970.rounded(.down))
        let offset = Int32((timeZone ?? TimeZone.current).secondsFromGMT(for: date) / 60)
        try GitError.check(git_signature_new(&signature, name, email, seconds, offset))
        return signature
    }
}
