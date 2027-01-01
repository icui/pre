import Clibgit2
import EditorCore
import Foundation

// History and the patches diff and commit panes show (plan step 7), matching what host Git
// prints for `git log`, `git diff -M` and `git show --pretty=medium`.

extension GitRepository {
    /// Commits reachable from HEAD, newest first, skipping the first `skip`; with `path`, only
    /// commits whose tree entry at `path` differs from every parent's (as `git log -- <path>`
    /// shows them without following a side branch). Empty on an unborn branch.
    public func history(limit: Int = 100, skip: Int = 0, path: String? = nil) throws -> [GitHistoryEntry] {
        guard try headCommit() != nil else { return [] }
        var walk: OpaquePointer?
        try GitError.check(git_revwalk_new(&walk, pointer))
        defer { git_revwalk_free(walk) }
        try GitError.check(git_revwalk_sorting(walk, GIT_SORT_TIME.rawValue))
        try GitError.check(git_revwalk_push_head(walk))
        let path = path.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
        var result: [GitHistoryEntry] = []
        var skipped = 0
        var oid = git_oid()
        while result.count < limit, git_revwalk_next(&oid, walk) == 0 {
            var commit: OpaquePointer?
            try GitError.check(git_commit_lookup(&commit, pointer, &oid))
            defer { git_commit_free(commit) }
            if let path, try !changes(commit, path) { continue }
            guard skipped >= skip else { skipped += 1; continue }
            let parents = (0..<git_commit_parentcount(commit)).map { Self.hex(git_commit_parent_id(commit, $0).pointee) }
            let author = git_commit_author(commit)!.pointee
            result.append(.init(id: Self.hex(oid), parents: parents,
                                subject: git_commit_summary(commit).map { String(cString: $0) } ?? "",
                                author: String(cString: author.name),
                                date: Date(timeIntervalSince1970: TimeInterval(author.when.time))))
        }
        return result
    }

    /// Whether `commit` changes `path` against every parent (a root commit: whether it has it).
    private func changes(_ commit: OpaquePointer?, _ path: String) throws -> Bool {
        let own = try entryID(commit, path)
        let count = git_commit_parentcount(commit)
        guard count > 0 else { return own != nil }
        for i in 0..<count {
            var parent: OpaquePointer?
            try GitError.check(git_commit_parent(&parent, commit, i))
            defer { git_commit_free(parent) }
            if try entryID(parent, path) == own { return false }
        }
        return true
    }

    /// The object at `path` in `commit`'s tree, as hex, or nil when there is none.
    private func entryID(_ commit: OpaquePointer?, _ path: String) throws -> String? {
        var tree: OpaquePointer?
        try GitError.check(git_commit_tree(&tree, commit))
        defer { git_tree_free(tree) }
        var entry: OpaquePointer?
        let code = git_tree_entry_bypath(&entry, tree, path)
        if code == GIT_ENOTFOUND.rawValue { return nil }
        try GitError.check(code)
        defer { git_tree_entry_free(entry) }
        return Self.hex(git_tree_entry_id(entry).pointee)
    }

    /// The patch a diff or commit pane shows, as host Git prints it; empty without a difference.
    /// A merge commit shows its header and message only, without host Git's combined diff.
    public func displayPatch(_ source: GitPatchSource) throws -> Data {
        var options = git_diff_options()
        try GitError.check(git_diff_options_init(&options, UInt32(GIT_DIFF_OPTIONS_VERSION)))
        options.context_lines = 3
        options.flags |= GIT_DIFF_DISABLE_PATHSPEC_MATCH.rawValue
        let untrackedFlags = GIT_DIFF_INCLUDE_UNTRACKED.rawValue | GIT_DIFF_SHOW_UNTRACKED_CONTENT.rawValue
            | GIT_DIFF_RECURSE_UNTRACKED_DIRS.rawValue
        var diff: OpaquePointer?
        var header = Data()
        var renames = true
        func paths(_ path: String, _ original: String?) -> [String] { [original, path].compactMap { $0 } }
        func withPaths(_ paths: [String], _ body: () throws -> Void) throws {
            try Self.withStrarray(paths) { array in
                options.pathspec = array.pointee
                try body()
            }
        }
        switch source {
        case .staged(let path, let original):
            try withPaths(paths(path, original)) {
                let tree = try headTree()
                defer { if tree != nil { git_tree_free(tree) } }
                try GitError.check(git_diff_tree_to_index(&diff, pointer, tree, nil, &options))
            }
        case .unstaged(let path, let original):
            try withPaths(paths(path, original)) {
                try GitError.check(git_diff_index_to_workdir(&diff, pointer, nil, &options))
            }
        case .untracked(let path):
            options.flags |= untrackedFlags
            renames = false
            try withPaths([path]) {
                try GitError.check(git_diff_index_to_workdir(&diff, pointer, nil, &options))
            }
        case .sinceHead(let path, let original, let untracked):
            if untracked { options.flags |= untrackedFlags }
            renames = !untracked
            try withPaths(paths(path, original)) {
                let tree = try headTree()
                defer { if tree != nil { git_tree_free(tree) } }
                try GitError.check(git_diff_tree_to_workdir_with_index(&diff, pointer, tree, &options))
            }
        case .commit(let id):
            var object: OpaquePointer?
            try GitError.check(git_revparse_single(&object, pointer, try GitName.checked(id, "commit")))
            defer { git_object_free(object) }
            var commit: OpaquePointer?
            try GitError.check(git_object_peel(&commit, object, GIT_OBJECT_COMMIT))
            defer { git_object_free(commit) }
            header = try showHeader(commit)
            let parentCount = git_commit_parentcount(commit)
            guard parentCount < 2 else { return header }
            var tree: OpaquePointer?
            try GitError.check(git_commit_tree(&tree, commit))
            defer { git_tree_free(tree) }
            var parentTree: OpaquePointer?
            if parentCount == 1 {
                var parent: OpaquePointer?
                try GitError.check(git_commit_parent(&parent, commit, 0))
                defer { git_commit_free(parent) }
                try GitError.check(git_commit_tree(&parentTree, parent))
            }
            defer { if parentTree != nil { git_tree_free(parentTree) } }
            try GitError.check(git_diff_tree_to_tree(&diff, pointer, parentTree, tree, &options))
        case .branch(let path, let original, let base, let branch):
            renames = false  // branchDiff detects them
            try withPaths(paths(path, original)) {
                diff = try branchDiff(base: base, branch: branch, options: &options).diff
            }
        }
        defer { git_diff_free(diff) }
        if renames {
            var find = git_diff_find_options()
            try GitError.check(git_diff_find_options_init(&find, UInt32(GIT_DIFF_FIND_OPTIONS_VERSION)))
            find.flags = GIT_DIFF_FIND_RENAMES.rawValue
            try GitError.check(git_diff_find_similar(diff, &find))
        }
        var buffer = git_buf()
        defer { git_buf_dispose(&buffer) }
        try GitError.check(git_diff_to_buf(&buffer, diff, GIT_DIFF_FORMAT_PATCH))
        let patch = Self.tabAfterSpacedNames(buffer.ptr.map { Data(bytes: $0, count: buffer.size) } ?? Data())
        guard !header.isEmpty else { return patch }
        return patch.isEmpty ? header : header + Data("\n".utf8) + patch
    }

    /// A whole change set's files and patch with one line of context, as `git diff -M --unified=1`.
    public func summary(_ source: GitSummarySource) throws -> GitChangeSummary {
        var options = git_diff_options()
        try GitError.check(git_diff_options_init(&options, UInt32(GIT_DIFF_OPTIONS_VERSION)))
        options.context_lines = 1
        var diff: OpaquePointer?
        switch source {
        case .staged, .sinceHead, .sinceParent:
            let base: OpaquePointer?
            let staged: Bool
            switch source {
            case .sinceParent(let index):
                let head = try headCommitObject()
                defer { if head != nil { git_commit_free(head) } }
                base = try firstParentTree(of: head)
                staged = index
            default:
                base = try headTree()
                staged = source == .staged || base == nil
            }
            defer { if base != nil { git_tree_free(base) } }
            if staged {
                try GitError.check(git_diff_tree_to_index(&diff, pointer, base, nil, &options))
            } else {
                try GitError.check(git_diff_tree_to_workdir_with_index(&diff, pointer, base, &options))
            }
        case .commit(let id):
            let commit = try commitObject(id)
            defer { git_commit_free(commit) }
            let old = try firstParentTree(of: commit)
            defer { if old != nil { git_tree_free(old) } }
            var new: OpaquePointer?
            try GitError.check(git_commit_tree(&new, commit))
            defer { git_tree_free(new) }
            try GitError.check(git_diff_tree_to_tree(&diff, pointer, old, new, &options))
        case .commits(let from, let to):
            let (one, two) = (try commitObject(from), try commitObject(to))
            defer { git_commit_free(one); git_commit_free(two) }
            var old: OpaquePointer?, new: OpaquePointer?
            try GitError.check(git_commit_tree(&old, one))
            defer { git_tree_free(old) }
            try GitError.check(git_commit_tree(&new, two))
            defer { git_tree_free(new) }
            try GitError.check(git_diff_tree_to_tree(&diff, pointer, old, new, &options))
        }
        defer { git_diff_free(diff) }
        var find = git_diff_find_options()
        try GitError.check(git_diff_find_options_init(&find, UInt32(GIT_DIFF_FIND_OPTIONS_VERSION)))
        find.flags = GIT_DIFF_FIND_RENAMES.rawValue
        try GitError.check(git_diff_find_similar(diff, &find))
        var files: [GitBranchDiff.File] = []
        for i in 0..<git_diff_num_deltas(diff) {
            guard let delta = git_diff_get_delta(diff, i)?.pointee else { continue }
            let path = String(cString: delta.new_file.path ?? delta.old_file.path)
            let letter: Character
            var original: String?
            switch delta.status {
            case GIT_DELTA_ADDED: letter = "A"
            case GIT_DELTA_DELETED: letter = "D"
            case GIT_DELTA_RENAMED: letter = "R"; original = String(cString: delta.old_file.path)
            case GIT_DELTA_COPIED: letter = "C"; original = String(cString: delta.old_file.path)
            case GIT_DELTA_TYPECHANGE: letter = "T"
            default: letter = "M"
            }
            files.append(.init(path: path, original: original, status: letter))
        }
        var buffer = git_buf()
        defer { git_buf_dispose(&buffer) }
        try GitError.check(git_diff_to_buf(&buffer, diff, GIT_DIFF_FORMAT_PATCH))
        let patch = Self.tabAfterSpacedNames(buffer.ptr.map { Data(bytes: $0, count: buffer.size) } ?? Data())
        return GitChangeSummary(files: files.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }, patch: patch)
    }

    /// The commit a revision names; the caller frees it.
    func commitObject(_ revision: String) throws -> OpaquePointer? {
        var object: OpaquePointer?
        try GitError.check(git_revparse_single(&object, pointer, try GitName.checked(revision, "commit")))
        defer { git_object_free(object) }
        var commit: OpaquePointer?
        try GitError.check(git_object_peel(&commit, object, GIT_OBJECT_COMMIT))
        return commit
    }

    /// The tree of `commit`'s first parent; nil without a commit or for a root commit. Frees nothing of `commit`.
    private func firstParentTree(of commit: OpaquePointer?) throws -> OpaquePointer? {
        guard let commit else { return nil }
        guard git_commit_parentcount(commit) > 0 else { return nil }
        var parent: OpaquePointer?
        try GitError.check(git_commit_parent(&parent, commit, 0))
        defer { git_commit_free(parent) }
        var tree: OpaquePointer?
        try GitError.check(git_commit_tree(&tree, parent))
        return tree
    }

    /// Local and remote-tracking branches with their commits, without `<remote>/HEAD`, in byte order.
    public func branchRefs() throws -> [GitBranchRef] {
        var iterator: OpaquePointer?
        try GitError.check(git_branch_iterator_new(&iterator, pointer, GIT_BRANCH_ALL))
        defer { git_branch_iterator_free(iterator) }
        var result: [GitBranchRef] = []
        var ref: OpaquePointer?
        var type = GIT_BRANCH_ALL
        while git_branch_next(&ref, &type, iterator) == 0 {
            defer { git_reference_free(ref) }
            let name = String(cString: git_reference_name(ref))
            if name.hasPrefix("refs/remotes/") && name.hasSuffix("/HEAD") { continue }
            guard let target = git_reference_target(ref) else { continue }
            result.append(.init(name: name, commit: Self.hex(target.pointee)))
        }
        return result.sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
    }

    /// The full refname `refs/remotes/<remote>/HEAD` points to, if it exists.
    public func remoteHead(_ remote: String) throws -> String? {
        var ref: OpaquePointer?
        let code = git_reference_lookup(&ref, pointer, "refs/remotes/\(try GitName.checked(remote, "remote"))/HEAD")
        if code == GIT_ENOTFOUND.rawValue || code == GIT_EINVALIDSPEC.rawValue { return nil }
        try GitError.check(code)
        defer { git_reference_free(ref) }
        return git_reference_symbolic_target(ref).map { String(cString: $0) }
    }

    /// As `git rev-list --left-right --count HEAD...refs/heads/<base>`.
    func aheadBehind(base: String) throws -> (ahead: Int, behind: Int) {
        var head = git_oid(), other = git_oid(), ahead = 0, behind = 0
        try GitError.check(git_reference_name_to_id(&head, pointer, "HEAD"))
        try GitError.check(git_reference_name_to_id(&other, pointer, "refs/heads/" + base))
        try GitError.check(git_graph_ahead_behind(&ahead, &behind, pointer, &head, &other))
        return (ahead, behind)
    }

    /// Branch Changes of `branch` against `base`, as `git diff -M base...branch` and `git rev-list --count base..branch`.
    public func compareBranch(base: String, branch: String) throws -> GitBranchComparison {
        var options = git_diff_options()
        try GitError.check(git_diff_options_init(&options, UInt32(GIT_DIFF_OPTIONS_VERSION)))
        let (diff, baseID, tip) = try branchDiff(base: base, branch: branch, options: &options)
        defer { git_diff_free(diff) }
        var files: [GitBranchDiff.File] = []
        var stats: [String: GitLineStat] = [:]
        for i in 0..<git_diff_num_deltas(diff) {
            var patch: OpaquePointer?
            try GitError.check(git_patch_from_diff(&patch, diff, i))
            defer { git_patch_free(patch) }
            guard let delta = git_patch_get_delta(patch)?.pointee else { continue }
            let path = String(cString: delta.new_file.path ?? delta.old_file.path)
            let letter: Character
            var original: String?
            switch delta.status {
            case GIT_DELTA_ADDED: letter = "A"
            case GIT_DELTA_DELETED: letter = "D"
            case GIT_DELTA_RENAMED: letter = "R"; original = String(cString: delta.old_file.path)
            case GIT_DELTA_COPIED: letter = "C"; original = String(cString: delta.old_file.path)
            case GIT_DELTA_TYPECHANGE: letter = "T"
            default: letter = "M"
            }
            files.append(.init(path: path, original: original, status: letter))
            guard delta.flags & GIT_DIFF_FLAG_BINARY.rawValue == 0 else { continue }
            var context = 0, added = 0, removed = 0
            try GitError.check(git_patch_line_stats(&context, &added, &removed, patch))
            stats[path] = GitLineStat(added: added, removed: removed)
        }
        var walk: OpaquePointer?
        try GitError.check(git_revwalk_new(&walk, pointer))
        defer { git_revwalk_free(walk) }
        var hidden = baseID, shown = tip
        try GitError.check(git_revwalk_push(walk, &shown))
        try GitError.check(git_revwalk_hide(walk, &hidden))
        var count = 0
        var oid = git_oid()
        while git_revwalk_next(&oid, walk) == 0 { count += 1 }
        files.sort { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        return GitBranchComparison(baseCommit: Self.hex(baseID), files: files, stats: stats, commitCount: count)
    }

    /// The diff from `branch`'s merge base with `base` to `branch`, renames detected, and the commits of both.
    private func branchDiff(base: String, branch: String, options: inout git_diff_options) throws -> (diff: OpaquePointer?, base: git_oid, tip: git_oid) {
        var object: OpaquePointer?
        try GitError.check(git_revparse_single(&object, pointer, try GitName.checked(base, "base")))
        defer { git_object_free(object) }
        var baseCommit: OpaquePointer?
        try GitError.check(git_object_peel(&baseCommit, object, GIT_OBJECT_COMMIT))
        defer { git_object_free(baseCommit) }
        let baseID = git_commit_id(baseCommit).pointee
        guard let head = branch == "HEAD" ? try headCommitObject() : try commitObject(branch) else { throw GitServiceError.failed("No commits yet.") }
        defer { git_commit_free(head) }
        var mergeBase = git_oid()
        var one = baseID, two = git_commit_id(head).pointee
        let code = git_merge_base(&mergeBase, pointer, &one, &two)
        if code == GIT_ENOTFOUND.rawValue { throw GitServiceError.failed("\(base)...\(branch): no merge base") }
        try GitError.check(code)
        var baseTreeCommit: OpaquePointer?
        try GitError.check(git_commit_lookup(&baseTreeCommit, pointer, &mergeBase))
        defer { git_commit_free(baseTreeCommit) }
        var oldTree: OpaquePointer?, newTree: OpaquePointer?
        try GitError.check(git_commit_tree(&oldTree, baseTreeCommit))
        defer { git_tree_free(oldTree) }
        try GitError.check(git_commit_tree(&newTree, head))
        defer { git_tree_free(newTree) }
        var diff: OpaquePointer?
        try GitError.check(git_diff_tree_to_tree(&diff, pointer, oldTree, newTree, &options))
        var find = git_diff_find_options()
        try GitError.check(git_diff_find_options_init(&find, UInt32(GIT_DIFF_FIND_OPTIONS_VERSION)))
        find.flags = GIT_DIFF_FIND_RENAMES.rawValue
        do { try GitError.check(git_diff_find_similar(diff, &find)) } catch { git_diff_free(diff); throw error }
        return (diff, baseID, git_commit_id(head).pointee)
    }

    /// `git show --pretty=medium` up to the end of the message: commit, merge parents, author,
    /// date in the author's zone and the message indented by four spaces.
    private func showHeader(_ commit: OpaquePointer?) throws -> Data {
        var text = "commit \(Self.hex(git_commit_id(commit).pointee))\n"
        let parentCount = git_commit_parentcount(commit)
        if parentCount > 1 {
            var short: [String] = []
            for i in 0..<parentCount {
                var parent: OpaquePointer?
                try GitError.check(git_commit_parent(&parent, commit, i))
                defer { git_commit_free(parent) }
                var buffer = git_buf()
                defer { git_buf_dispose(&buffer) }
                try GitError.check(git_object_short_id(&buffer, parent))
                short.append(String(cString: buffer.ptr))
            }
            text += "Merge: \(short.joined(separator: " "))\n"
        }
        let author = git_commit_author(commit)!.pointee
        text += "Author: \(String(cString: author.name)) <\(String(cString: author.email))>\n"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: Int(author.when.offset) * 60)
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy Z"
        text += "Date:   \(formatter.string(from: Date(timeIntervalSince1970: TimeInterval(author.when.time))))\n\n"
        var lines = String(cString: git_commit_message(commit)).split(separator: "\n", omittingEmptySubsequences: false)
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        text += lines.map { "    \($0)\n" }.joined()
        return Data(text.utf8)
    }

    /// Git ends a `---`/`+++` file name containing a space with a tab, so patch tools find where
    /// the name ends; libgit2 doesn't. Only file headers change, never hunk lines.
    static func tabAfterSpacedNames(_ patch: Data) -> Data {
        var lines = patch.split(separator: 10, omittingEmptySubsequences: false).map { Data($0) }
        var inHeader = false
        for i in lines.indices {
            let line = lines[i]
            if line.starts(with: Data("diff --git ".utf8)) { inHeader = true }
            else if line.starts(with: Data("@@ ".utf8)) { inHeader = false }
            else if inHeader, line.starts(with: Data("--- ".utf8)) || line.starts(with: Data("+++ ".utf8)),
                    line.dropFirst(4).contains(32), line.dropFirst(4) != Data("/dev/null".utf8) {
                lines[i].append(9)
            }
        }
        return Data(lines.joined(separator: [10]))
    }
}
