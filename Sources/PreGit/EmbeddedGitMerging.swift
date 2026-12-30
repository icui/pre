import Clibgit2
import EditorCore
import Foundation

// Merge, cherry-pick, amend, sign-off, going back to a commit and branching from one, as host
// Git does them (`HostGitService`). Each checks everything it can before writing, so a refusal
// leaves the repository as it was; only a conflict stops with an operation in progress.
extension GitRepository {
    /// `git merge --no-edit <branch>`: fast-forwards, or merges and commits. `committer` is asked
    /// only when a merge commit is needed. A conflict leaves the merge in progress and throws.
    public func merge(_ name: String, committer: () throws -> GitSignature) throws {
        try requireNoOperation("merging")
        var ref: OpaquePointer?
        try GitError.check(git_branch_lookup(&ref, pointer, name, GIT_BRANCH_LOCAL))
        defer { git_reference_free(ref) }
        var annotated: OpaquePointer?
        try GitError.check(git_annotated_commit_from_ref(&annotated, pointer, ref))
        defer { git_annotated_commit_free(annotated) }
        if let id = git_annotated_commit_id(annotated)?.pointee { try checkUntracked(merging: id) }
        // Git leaves the destination out of the title only on the usual default branches.
        let destination = try currentBranch() ?? "HEAD"
        try merge(annotated, name: name, title: "Merge branch '\(name)'" + (["main", "master"].contains(destination) ? "" : " into \(destination)"), committer: committer)
    }

    /// The same for a commit no branch has to be on.
    func mergeCommit(_ commit: String, title: String, committer: () throws -> GitSignature) throws {
        try requireNoOperation("merging")
        var oid = git_oid(), annotated: OpaquePointer?
        try GitError.check(git_oid_fromstr(&oid, commit))
        try GitError.check(git_annotated_commit_lookup(&annotated, pointer, &oid))
        defer { git_annotated_commit_free(annotated) }
        try checkUntracked(merging: oid)
        try merge(annotated, name: commit, title: title, committer: committer)
    }

    private func checkUntracked(merging commit: git_oid) throws {
        guard let head = try refTarget("HEAD"), let root = workingDirectory else { return }
        var ours = git_oid(), theirs = commit, base = git_oid()
        try GitError.check(git_oid_fromstr(&ours, head))
        guard git_merge_base(&base, pointer, &ours, &theirs) == 0 else { return }
        let their = try CommitID(Self.hex(theirs))
        try BranchTransferGit.checkUntracked(try changedFiles(from: try CommitID(head), to: their),
                                             incoming: Set(try changedFiles(from: try CommitID(Self.hex(base)), to: their).map(\.path)), at: root.path)
    }

    private func merge(_ annotated: OpaquePointer?, name: String, title: String, committer: () throws -> GitSignature) throws {
        let analysis = try mergeAnalysis(annotated)
        if analysis & GIT_MERGE_ANALYSIS_UP_TO_DATE.rawValue != 0 { return }
        let branch = try currentBranch()
        let fastForwards = try configString("merge.ff")?.lowercased()
        let canFastForward = analysis & (GIT_MERGE_ANALYSIS_FASTFORWARD.rawValue | GIT_MERGE_ANALYSIS_UNBORN.rawValue) != 0
        if canFastForward, !["false", "no", "off", "0"].contains(fastForwards ?? "") {
            guard let target = git_annotated_commit_id(annotated)?.pointee else { return }
            try fastForward(branch.map { "refs/heads/\($0)" } ?? "HEAD", to: target, message: "merge \(name): Fast-forward")
            return
        }
        if fastForwards == "only" { throw GitError(code: -1, message: "Not possible to fast-forward, aborting.") }

        let signature = try committer()
        try requireCleanIndex("merge")
        do { try startMerge(annotated, theirLabel: name) } catch let error as GitError {
            // Keep the title for the commit box when the merge stops; libgit2 wrote its own.
            if operation() == "merge" {
                try? (title + "\n").write(to: gitDirectory.appending(path: "MERGE_MSG"), atomically: true, encoding: .utf8)
            }
            throw error
        }
        try commit(message: title + "\n", author: signature, committer: signature)
    }

    /// Up to date, fast-forward or a real merge, as `git_merge_analysis_t` bits.
    func mergeAnalysis(_ annotated: OpaquePointer?) throws -> UInt32 {
        var analysis = git_merge_analysis_t(0)
        var preference = git_merge_preference_t(0)
        var heads: [OpaquePointer?] = [annotated]
        try heads.withUnsafeMutableBufferPointer { buffer in
            try GitError.check(git_merge_analysis(&analysis, &preference, pointer, buffer.baseAddress, 1))
        }
        return analysis.rawValue
    }

    /// Merges into the index and worktree without committing. A conflict throws with the merge
    /// in progress; local changes it would overwrite make it refuse before writing.
    func startMerge(_ annotated: OpaquePointer?, theirLabel: String) throws {
        var options = git_merge_options()
        try GitError.check(git_merge_options_init(&options, UInt32(GIT_MERGE_OPTIONS_VERSION)))
        var checkout = try conflictCheckoutOptions()
        var heads: [OpaquePointer?] = [annotated]
        try theirLabel.withCString { label in
            checkout.their_label = label
            try heads.withUnsafeMutableBufferPointer { buffer in
                try GitError.check(git_merge(pointer, buffer.baseAddress, 1, &options, &checkout))
            }
        }
        if try hasConflicts() {
            throw GitError(code: GIT_EMERGECONFLICT.rawValue, message: "Automatic merge failed; fix conflicts and then commit the result.")
        }
    }

    /// `git cherry-pick <revision>`: applies one commit onto HEAD, keeping its author and message.
    /// A local branch wins over a tag with the same name. A conflict leaves the cherry-pick in progress and throws.
    public func cherryPick(_ revision: String, committer: () throws -> GitSignature) throws {
        try requireNoOperation("cherry-picking")
        let picked = try commitObject((try? refTarget("refs/heads/\(revision)")) ?? revision)
        defer { git_commit_free(picked) }
        let info = try commit(Self.hex(git_commit_id(picked).pointee))
        guard info.parents.count < 2 else {
            throw GitError(code: -1, message: "Commit \(info.id.prefix(7)) is a merge. Cherry-pick the commits it merged instead.")
        }
        let signature = try committer()
        try requireCleanIndex("cherry-pick")

        var short = git_buf()
        defer { git_buf_dispose(&short) }
        try GitError.check(git_object_short_id(&short, picked))
        let subject = git_commit_summary(picked).map { String(cString: $0) } ?? ""
        var options = git_cherrypick_options()
        try GitError.check(git_cherrypick_options_init(&options, UInt32(GIT_CHERRYPICK_OPTIONS_VERSION)))
        options.checkout_opts = try conflictCheckoutOptions()
        try "\(String(cString: short.ptr)) (\(subject))".withCString { label in
            options.checkout_opts.their_label = label
            try GitError.check(git_cherrypick(pointer, picked, &options))
        }
        if try hasConflicts() {
            throw GitError(code: GIT_EMERGECONFLICT.rawValue,
                           message: "Could not apply \(info.id.prefix(7)). Resolve the conflicts, then continue the cherry-pick.")
        }
        if try diff(staged: true).isEmpty {
            try GitError.check(git_repository_state_cleanup(pointer))
            throw GitError(code: -1, message: "This branch already has the changes from \(info.id.prefix(7)).")
        }
        try commit(message: info.message, author: info.author, committer: signature)
        try GitError.check(git_repository_state_cleanup(pointer))
    }

    /// `git restore --source=<revision> --staged --worktree -- .`: the index and every tracked
    /// file become what the commit has. HEAD, and untracked files elsewhere, stay.
    public func revertTo(_ revision: String) throws {
        let commit = try commitObject(revision)
        defer { git_commit_free(commit) }
        var options = git_checkout_options()
        try GitError.check(git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)))
        options.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue
        try GitError.check(git_checkout_tree(pointer, commit, &options))
    }

    /// `git switch --create <name> <revision>`: refuses, creating nothing, when local changes
    /// would be overwritten; otherwise they come along.
    public func createBranch(_ name: String, at revision: String) throws {
        try requireNoOperation("creating a branch")
        let commit = try commitObject(revision)
        defer { git_commit_free(commit) }
        var ref: OpaquePointer?
        try GitError.check(git_branch_create(&ref, pointer, name, commit, 0))
        defer { git_reference_free(ref) }
        do {
            var options = git_checkout_options()
            try GitError.check(git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)))
            options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
            try GitError.check(git_checkout_tree(pointer, commit, &options))
        } catch {
            _ = git_branch_delete(ref)
            throw error
        }
        try GitError.check(git_repository_set_head(pointer, git_reference_name(ref)))
    }

    /// `git commit --amend`: replaces HEAD's commit with the index and `message`, keeping its
    /// parents and author.
    public func amend(message: String, committer: GitSignature, signOff: Bool = false) throws -> String {
        try requireNoOperation("amending")
        guard let head = try headCommitObject() else { throw GitError(code: -1, message: "There is no commit to amend yet.") }
        defer { git_commit_free(head) }
        let author = try commit(Self.hex(git_commit_id(head).pointee)).author
        let index = try self.index()
        defer { git_index_free(index) }
        var treeID = git_oid()
        try GitError.check(git_index_write_tree(&treeID, index))
        var tree: OpaquePointer?
        try GitError.check(git_tree_lookup(&tree, pointer, &treeID))
        defer { git_tree_free(tree) }
        var parents: [OpaquePointer?] = []
        defer { parents.forEach { git_commit_free($0) } }
        for i in 0..<git_commit_parentcount(head) {
            var parent: OpaquePointer?
            try GitError.check(git_commit_parent(&parent, head, i))
            parents.append(parent)
        }
        var made = try createCommit(updating: nil, author: author, committer: committer,
                                    message: try Self.cleaned(message, signOff: signOff ? committer : nil),
                                    tree: tree, parents: parents)
        // git_commit_create only moves a ref whose tip is the first parent, so move it here.
        var updated: OpaquePointer?
        let ref = try currentBranch().map { "refs/heads/\($0)" } ?? "HEAD"
        try GitError.check(git_reference_create_matching(&updated, pointer, ref, &made, 1, git_commit_id(head), "commit (amend)"))
        git_reference_free(updated)
        return Self.hex(made)
    }

    /// Git's `--cleanup=whitespace`, then `--signoff` when `signOff` names the committer: its own
    /// paragraph, or the end of the trailers already there, unless it is already the last one.
    static func cleaned(_ message: String, signOff: GitSignature? = nil) throws -> String {
        var buffer = git_buf()
        defer { git_buf_dispose(&buffer) }
        try GitError.check(git_message_prettify(&buffer, message, 0, 0))
        let text = String(cString: buffer.ptr)
        guard let signOff else { return text }
        // Git signs off above trailing `#` and blank lines, which it takes for comments. A message
        // of nothing else (`#123 Fix`) keeps its subject and is signed at the end.
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let bodyCount = (lines.lastIndex { !$0.isEmpty && !$0.hasPrefix("#") } ?? lines.count - 2) + 1
        let body = lines.prefix(bodyCount).map { $0 + "\n" }.joined()
        let rest = lines.dropFirst(bodyCount).joined(separator: "\n")
        let identity = "\(signOff.name) <\(signOff.email)>"
        var trailers = git_message_trailer_array()
        try GitError.check(git_message_trailers(&trailers, body))
        defer { git_message_trailer_array_free(&trailers) }
        if trailers.count > 0, let last = trailers.trailers?[trailers.count - 1],
           String(cString: last.key) == "Signed-off-by", String(cString: last.value) == identity {
            return text
        }
        return body + (trailers.count > 0 ? "" : "\n") + "Signed-off-by: \(identity)\n" + rest
    }

    // MARK: Checks

    func requireNoOperation(_ doing: String) throws {
        let current = operation()
        guard current == "none" else {
            throw GitError(code: -1, message: "Finish or abort the \(current) in progress before \(doing).")
        }
    }

    /// Host Git refuses to merge or cherry-pick over staged changes, which would end up in the new commit.
    private func requireCleanIndex(_ what: String) throws {
        guard try diff(staged: true).isEmpty else {
            throw GitError(code: GIT_ECONFLICT.rawValue, message: "Commit or unstage your staged changes before you \(what).")
        }
    }

    private func hasConflicts() throws -> Bool {
        let index = try self.index()
        defer { git_index_free(index) }
        return git_index_has_conflicts(index) != 0
    }

    private func conflictCheckoutOptions() throws -> git_checkout_options {
        var options = git_checkout_options()
        try GitError.check(git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)))
        options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue | GIT_CHECKOUT_ALLOW_CONFLICTS.rawValue
            | GIT_CHECKOUT_CONFLICT_STYLE_MERGE.rawValue
        return options
    }
}
