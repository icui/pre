#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreCore

/// Git in one worktree's folder. Its changes are compared with the
/// last commit there.
struct WorktreeFolder: Sendable {
    let path: String
    let git: GitRunner

    /// Whether a real folder is here that is a linked worktree of the repository at `checkout`, by Git's list and by its
    /// own Git directory.
    func isWorktree(of checkout: String) async -> Bool {
        let container = (self.path as NSString).deletingLastPathComponent
        guard WorktreeFiles.isDirectory(self.path), WorktreeFiles.isDirectory(container),
              WorktreeFiles.isDirectory((container as NSString).deletingLastPathComponent),
              let path = WorktreeFiles.canonical(self.path) else { return false }
        let fields = ((try? await git.data(["worktree", "list", "--porcelain", "-z"], in: checkout)) ?? Data())
            .split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        // The first entry is the main checkout, which is never a managed copy.
        guard fields.filter({ $0.hasPrefix("worktree ") }).dropFirst()
            .contains(where: { WorktreeFiles.canonical(String($0.dropFirst(9))) == path }) else { return false }
        let common = ["rev-parse", "--path-format=absolute", "--git-common-dir"]
        guard let top = try? await git.text(["rev-parse", "--show-toplevel"], in: self.path), WorktreeFiles.canonical(top) == path,
              let own = try? await git.text(common, in: self.path), let shared = try? await git.text(common, in: checkout),
              let ownPath = WorktreeFiles.canonical(own), ownPath == WorktreeFiles.canonical(shared) else { return false }
        return true
    }

    // MARK: State

    /// The branch checked out there, or nil when HEAD is detached.
    func branch() async -> String? {
        guard let ref = try? await git.text(["symbolic-ref", "--quiet", "HEAD"], in: path), ref.hasPrefix("refs/heads/") else { return nil }
        return String(ref.dropFirst("refs/heads/".count))
    }

    /// What Pre rewrites by itself whenever a window is open on the folder.
    private static let windowState: Set<String> = [".gitignore", "main-area.json", "terminal-history.json", ".DS_Store"]

    /// Whether a `.pre` folder in the copy holds something a person made there, such as a chat,
    /// tasks or settings. Copies start without any, and `changedFiles` leaves `.pre/` out.
    func hasSavedState(comparedWith base: String) async throws -> Bool {
        func paths(_ arguments: [String]) async throws -> [String] {
            try await git.data(arguments, in: path).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        }
        func isSaved(_ path: String) -> Bool {
            let parts = path.split(separator: "/").map(String.init)
            guard let folder = parts.lastIndex(of: ".pre") else { return false }
            return !(folder == parts.count - 2 && Self.windowState.contains(parts[folder + 1]))
        }
        // Committed `.pre/` files, against the baseline: on disk, then as staged.
        let diff = ["diff", "--name-only", "-z", "--no-renames", "--no-ext-diff"], files = [base, "--", ".pre"]
        if try await paths(diff + files).contains(where: isSaved) { return true }
        if try await paths(diff + ["--cached"] + files).contains(where: isSaved) { return true }
        // Without an exclude option this lists ignored files too; whole folders come as one entry ending in "/".
        for file in try await paths(["ls-files", "-z", "--others", "--directory"]) where GitBaselines.isPrivate(file) {
            guard file.hasSuffix("/") else {
                if isSaved(file) { return true }
                continue
            }
            let folder = path + "/" + file
            for name in try FileManager.default.subpathsOfDirectory(atPath: folder)
            where !WorktreeFiles.isDirectory(folder + name) && isSaved(file + name) { return true }
        }
        return false
    }

    func head() async -> CommitID? {
        try? CommitID(try await git.text(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: path))
    }

    /// The last commit there, or the empty tree without one.
    private func base() async -> String { await head()?.value ?? "4b825dc642cb6eb9a060e54bf8d69288fbee4904" }

    func hasUnmerged() async throws -> Bool { try await !git.data(["ls-files", "--unmerged", "-z"], in: path).isEmpty }

    /// Files whose staged version is neither the last commit's nor the one on disk, so only the index has it.
    func stagedOnly() async throws -> Set<String> {
        let trees = try await GitBaselines.trees(at: path, head: await head(), git: git)
        let staged = try await GitBaselines.changedPaths(from: await base(), to: trees.index, in: path, git: git)
        return Set(staged).intersection(try await GitBaselines.changedPaths(from: trees.index, to: trees.working, in: path, git: git))
    }

    /// What isn't committed there.
    struct Edits: Sendable {
        /// The files the next commit would have.
        let files: [String]
        /// Files changed only as staged. Unknown, so empty, while files have conflicts.
        let stagedOnly: [String]
        /// Names the exact commit, files and staged versions.
        let state: String
        var isEmpty: Bool { files.isEmpty && stagedOnly.isEmpty }
    }

    func edits() async throws -> Edits {
        let head = await head(), base = await base(), working: String, index: String
        var stagedOnly: Set<String> = []
        if try await hasUnmerged() {
            working = try await GitBaselines.workingTree(at: path, head: head, git: git)
            index = try await git.text(["hash-object", "--stdin"], in: path, stdin: try await git.data(["ls-files", "--stage", "-z"], in: path))
        } else {
            (index, working) = try await GitBaselines.trees(at: path, head: head, git: git)
            stagedOnly = Set(try await GitBaselines.changedPaths(from: base, to: index, in: path, git: git))
        }
        let files = try await GitBaselines.changedPaths(from: base, to: working, in: path, git: git)
        return Edits(files: files, stagedOnly: stagedOnly.subtracting(files).sorted(), state: [head?.value ?? "", index, working].joined(separator: " "))
    }

    /// Its changes with what's staged, without contents.
    func changeList() async throws -> HostChangeList {
        let head = await head(), base = await base()
        // Git can't say what's staged until every conflict is.
        guard try await !hasUnmerged() else {
            let tree = try await GitBaselines.workingTree(at: path, head: head, git: git)
            return try await GitBaselines.changeList(from: base, to: tree, in: path, git: git)
        }
        let trees = try await GitBaselines.trees(at: path, head: head, git: git)
        var list = try await GitBaselines.changeList(from: base, to: trees.working, in: path, git: git)
        let staged = Set(try await GitBaselines.changedPaths(from: base, to: trees.index, in: path, git: git))
        guard !staged.isEmpty else { return list }
        let differs = Set(try await GitBaselines.changedPaths(from: trees.index, to: trees.working, in: path, git: git))
        let changed = Set(try await GitBaselines.changedPaths(from: base, to: trees.working, in: path, git: git))
        list.entries = list.entries.map { entry in
            var entry = entry
            if staged.contains(entry.path) { entry.staging = differs.contains(entry.path) ? .partial : .staged }
            return entry
        }
        list.stagedOnly = staged.subtracting(changed).sorted()
        return list
    }

    // MARK: Merging

    /// The commits being merged, or none without a merge in progress.
    func mergeHeads() async throws -> [String] {
        let file = try await git.text(["rev-parse", "--path-format=absolute", "--git-path", "MERGE_HEAD"], in: path)
        return ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    /// Conflicted files nobody has resolved. An edited text file without markers counts as resolved. A
    /// binary file, or one that a side deleted, has no markers, so it stays here until it's staged.
    func unresolvedFiles() async throws -> [String] {
        var stages: [String: Set<Character>] = [:]
        for entry in try await git.data(["ls-files", "--unmerged", "-z"], in: path).split(separator: 0) {
            // "mode hash stage TAB path"
            let fields = String(decoding: entry, as: UTF8.self).split(separator: "\t", maxSplits: 1)
            if fields.count == 2, let stage = fields[0].last { stages[String(fields[1]), default: []].insert(stage) }
        }
        guard !stages.isEmpty else { return [] }
        // "path NUL attribute NUL value NUL". Git writes markers this long, or 7 without a usable value.
        let attributes = try await git.data(["check-attr", "-z", "--stdin", "conflict-marker-size"], in: path,
                                            stdin: Data(stages.keys.joined(separator: "\0").utf8))
            .split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        var sizes: [String: Int] = [:]
        for i in stride(from: 0, to: attributes.count - 2, by: 3) { sizes[attributes[i]] = Int(attributes[i + 2]).flatMap { $0 > 0 ? $0 : nil } }
        return stages.filter { name, found in
            let file = path + "/" + name
            guard found.isSuperset(of: ["2", "3"]), WorktreeFiles.isRegular(file),
                  let data = FileManager.default.contents(atPath: file), !data.contains(0) else { return true }
            return data.split(separator: 10).contains { line in
                [UInt8(ascii: "<"), UInt8(ascii: ">")].contains { line.starts(with: Array(repeating: $0, count: sizes[name] ?? 7) + [32]) }
            }
        }.keys.sorted()
    }

    /// The commit being cherry-picked, if one is.
    func pickHead() async -> CommitID? {
        try? CommitID(try await git.text(["rev-parse", "--verify", "--quiet", "CHERRY_PICK_HEAD^{commit}"], in: path))
    }

    /// Take back a merge of `commit`, or a cherry-pick of it, that was started with nothing uncommitted: the files it changed or that
    /// conflicted go back to the last commit. Edits made since to any other file stay.
    func cancel(_ verb: String, of commit: CommitID) async throws {
        let paths = try await mergePaths(of: commit, isPick: verb == "cherry-pick")
        func names(_ arguments: [String]) async throws -> [String] {
            try await git.data(arguments + ["--name-only", "-z", "--no-renames", "--no-ext-diff"], in: path).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        }
        try await GitBaselines.retryingLock { [git] in
            // Git's abort drops every staged change, so others are unstaged first.
            let others = Data(try await names(["diff", "--cached"]).filter { !paths.contains($0) }.map { $0 + "\0" }.joined().utf8)
            if !others.isEmpty { _ = try await git.data(["reset", "--quiet", "--pathspec-from-file=-", "--pathspec-file-nul", "HEAD"], in: path, stdin: others) }
            // It also refuses over a file of the merge that was edited but not staged.
            let resolving = Data(Set(try await names(["diff"])).intersection(paths).sorted().map { $0 + "\0" }.joined().utf8)
            if !resolving.isEmpty { _ = try await git.data(["add", "--all", "--force", "--pathspec-from-file=-", "--pathspec-file-nul"], in: path, stdin: resolving) }
            _ = try await git.data([verb, "--abort"], in: path)
        }
    }

    /// The files merging or picking `commit` changes from the last commit, or leaves with conflicts.
    private func mergePaths(of commit: CommitID, isPick: Bool) async throws -> Set<String> {
        let output: Data
        do {
            output = try await git.data(["merge-tree", "--write-tree", "--name-only", "--no-messages", "-z"] + (isPick ? ["--merge-base=" + commit.value + "^"] : []) + ["HEAD", commit.value], in: path)
        } catch let failure as GitProcess.Failure where failure.status == 1 {
            output = failure.output
        } catch let failure as GitProcess.Failure where failure.status == 129 {
            throw ManagedWorktreeError.refused("Cancelling this without losing other edits needs Git \(isPick ? "2.40" : "2.38") or later on the host. Update Git there, then try again.")
        }
        // The tree comes first, then the files with conflicts.
        var fields = output.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        guard !fields.isEmpty else { throw ManagedWorktreeError.refused("Couldn’t tell which files it changed.") }
        let tree = fields.removeFirst()
        return Set(fields).union(try await GitBaselines.changedPaths(from: "HEAD", to: tree, in: path, git: git))
    }

    // MARK: Committing

    /// Commit the files as `revision` has them, except those in `leavingOut`, with the hooks active there and without signing. With
    /// `amending`, the last commit, they go into that one. Refused while the last commit has files a hook added, in `unsettled`.
    func commit(on branch: String, unsettled: HookAdditions?, revision: CommitID, leavingOut: Set<String> = [], amending: CommitID? = nil, message: String, author: GitIdentity, signingOff: Bool = false,
                skippingHooks: Bool, environment: [String: String], run: AccountCommit) async throws -> HostCommitResult {
        guard await self.branch() == branch, let head = await self.head() else {
            throw ManagedWorktreeError.refused("This worktree isn’t on \(branch) any more. Switch back to it in a terminal first.")
        }
        guard unsettled?.commit != head else {
            throw ManagedWorktreeError.refused("A hook added files to the last commit. Choose Undo Commit or Keep Commit first.")
        }
        let operation = try await GitBaselines.operation(at: path, git: git), merged = try await mergeHeads()
        guard amending == nil || amending == head else { throw ManagedWorktreeError.refused("“\(branch)” has a newer commit. Nothing was amended.") }
        if let operation, amending != nil || !leavingOut.isEmpty {
            throw ManagedWorktreeError.refused("A \(operation) is in progress. Commit all of its files, or cancel it, first.")
        }
        if let operation, !["merge", "cherry-pick"].contains(operation) {
            throw ManagedWorktreeError.refused("A \(operation) is in progress in this worktree. Finish or abort it in a terminal first.")
        }
        if let file = try await unresolvedFiles().first {
            throw ManagedWorktreeError.refused("\(file) still has a conflict. Resolve it, then commit. If it’s resolved, stage it with git add (or git rm) in a terminal there.")
        }
        guard !author.name.isEmpty, !author.email.isEmpty, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ManagedWorktreeError.refused("A commit needs a message, a name and an email address.")
        }
        let tree = try await GitBaselines.workingTree(at: path, head: head, git: git)
        guard tree == revision.value else {
            throw ManagedWorktreeError.refused("Files in this worktree changed since you looked. Check them, then commit again.")
        }
        // Files shown as changed are committed as they are on disk. One that's only staged isn't.
        let shown = Set(try await GitBaselines.changedPaths(from: head.value, to: tree, in: path, git: git))
        // Git can't say what's staged until every conflict is.
        if leavingOut.isEmpty, try await !hasUnmerged(), let file = try await stagedOnly().subtracting(shown).sorted().first {
            throw ManagedWorktreeError.refused("\(file) has a staged version that differs from the file. Commit or unstage it in a terminal there first.")
        }
        // A merge can end with the files as they were.
        if merged.isEmpty, amending == nil, shown.subtracting(leavingOut).isEmpty { throw ManagedWorktreeError.refused("There’s nothing to commit.") }
        var chosen = tree, staged: [(path: String, mode: String, hash: String)] = []
        if !leavingOut.isEmpty {
            chosen = try await GitBaselines.tree(on: head.value, with: shown.subtracting(leavingOut), of: tree, in: path, git: git)
            let index = try await GitBaselines.trees(at: path, head: head, git: git).index
            staged = try await GitBaselines.filePairs(from: head.value, to: index, in: path, git: git)
                .filter { leavingOut.contains($0.path) || !shown.contains($0.path) }.map { ($0.path, $0.modes[1], $0.hashes[1]) }
        }
        return try await GitBaselines.commit(tree: chosen, on: head, in: path, message: message, author: author, amending: amending != nil,
                                             signingOff: signingOff, skippingHooks: skippingHooks, staged: staged, environment: environment, run: run, git: git)
    }

    /// Point `ref`, `update-ref`'s arguments that name one, from `commit` back at `parent` and keep every edit.
    func undo(_ commit: CommitID, to parent: CommitID, added: Set<String>, moving ref: [String]) async throws {
        let parents = try await git.text(["rev-parse", commit.value + "^@"], in: path).split(separator: "\n").map(String.init)
        let merged = parents.first == parent.value ? Array(parents.dropFirst()) : []
        let mergeHead = try await git.text(["rev-parse", "--path-format=absolute", "--git-path", "MERGE_HEAD"], in: path)
        let mergeMode = try await git.text(["rev-parse", "--path-format=absolute", "--git-path", "MERGE_MODE"], in: path)
        // The merge is in progress again, so that the next commit still has both parents.
        // Without the mode, Git leaves out a parent the other one already has.
        if !merged.isEmpty {
            try Data("no-ff".utf8).write(to: URL(fileURLWithPath: mergeMode))
            try Data((merged.joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: mergeHead))
        }
        do {
            _ = try await git.data(["update-ref", "-m", "undo commit"] + ref + [parent.value, commit.value], in: path)
        } catch {
            if !merged.isEmpty {
                unlink(mergeHead)
                unlink(mergeMode)
            }
            throw error
        }
        let trees = try await GitBaselines.trees(at: path, head: parent, git: git)
        let differs = Set(try await GitBaselines.changedPaths(from: trees.index, to: trees.working, in: path, git: git))
        let same = try await GitBaselines.filePairs(from: parent.value, to: trees.index, in: path, git: git)
            .filter { !differs.contains($0.path) && (merged.isEmpty || added.contains($0.path)) }.map { ($0.path, $0.modes[0], $0.hashes[0]) }
        try await GitBaselines.retryingLock { [git] in try await GitBaselines.stage(same, in: path, git: git) }
        _ = try? await git.data(["update-index", "-q", "--refresh"], in: path)
    }

    // MARK: Ignored files

    /// Delete ignored files, such as build caches, except in `.pre`.
    func deleteIgnored() async throws {
        for file in try await deletableIgnored() { try delete(file) }
    }

    private func deletableIgnored() async throws -> [String] {
        let ignored = try await ignoredFiles()
        return (ignored.files + ignored.folders).filter { !GitBaselines.isPrivate($0) }
    }

    /// Bytes on disk that `deleteIgnored` would free.
    func ignoredSize() async throws -> Int64 {
        try await deletableIgnored().reduce(0) { $0 + WorktreeFiles.size(path + "/" + $1) }
    }

    /// Ignored files outside folders ignored as a whole, and those folders. Git also names folders
    /// that only happen to hold nothing but ignored files, so those are looked into.
    func ignoredFiles() async throws -> (files: [String], folders: [String]) {
        var waiting = try await git.data(["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"], in: path)
            .split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        var files: Set<String> = [], folders: Set<String> = [], seen: Set<String> = []
        while !waiting.isEmpty {
            let paths = waiting.filter { seen.insert($0).inserted }
            waiting = []
            guard !paths.isEmpty else { break }
            let matched = try await ignored(paths)
            for entry in paths {
                if !entry.hasSuffix("/") {
                    if matched.contains(entry) { files.insert(entry) }
                } else if matched.contains(entry) {
                    folders.insert(String(entry.dropLast()))
                } else {
                    for name in try FileManager.default.contentsOfDirectory(atPath: path + "/" + entry) {
                        waiting.append(entry + name + (WorktreeFiles.isDirectory(path + "/" + entry + name) ? "/" : ""))
                    }
                }
            }
        }
        func isInside(_ entry: String) -> Bool {
            var parent = (entry as NSString).deletingLastPathComponent
            while !parent.isEmpty {
                if folders.contains(parent) { return true }
                parent = (parent as NSString).deletingLastPathComponent
            }
            return false
        }
        return (files.filter { !isInside($0) }.sorted(), folders.filter { !isInside($0) }.sorted())
    }

    /// Which of `paths` an ignore rule names. An error must stop the caller: a secret it missed would stay.
    private func ignored(_ paths: [String]) async throws -> Set<String> {
        // It refuses the literal pathspecs other commands get, and `./` keeps a leading colon from meaning something.
        let list = Data(paths.map { "./" + $0 + "\0" }.joined().utf8)
        do {
            return Set(try await git.data(["--no-literal-pathspecs", "check-ignore", "-z", "--stdin"], in: path, stdin: list)
                .split(separator: 0).map { String(decoding: $0.dropFirst(2), as: UTF8.self) })
        } catch let error as GitProcess.Failure where error.status == 1 {
            return []
        }
    }

    /// Links go, never what they point to.
    func delete(_ relative: String) throws {
        let full = path + "/" + (try RelativePath(relative).value)
        guard WorktreeFiles.exists(full) else { return }
        try FileManager.default.removeItem(atPath: full)
    }
}

extension GitBaselines {
    /// The merge, rebase, cherry-pick or revert in progress there, if any.
    public static func operation(at path: String, git: GitRunner) async throws -> String? {
        for (marker, name) in [("MERGE_HEAD", "merge"), ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert"),
                               ("rebase-merge", "rebase"), ("rebase-apply", "rebase")] {
            let file = try await git.text(["rev-parse", "--path-format=absolute", "--git-path", marker], in: path)
            if WorktreeFiles.exists(file) { return name }
        }
        return nil
    }

    /// The tree of `head` with only `paths` as `other` has them.
    static func tree(on head: String, with paths: Set<String>, of other: String, in checkout: String, git: GitRunner) async throws -> String {
        let pairs = try await filePairs(from: head, to: other, in: checkout, git: git).filter { paths.contains($0.path) }.map { ($0.path, $0.modes[1], $0.hashes[1]) }
        return try await withScratch { scratch in
            let env = ["GIT_INDEX_FILE": scratch + "/index"]
            _ = try await git.data(["read-tree", head], in: checkout, environment: env)
            try await stage(pairs, in: checkout, environment: env, git: git)
            return try await git.text(["write-tree"], in: checkout, environment: env)
        }
    }

    /// Another Git command (a prompt's `git status`, say) can hold the index for a moment.
    static func retryingLock(_ body: () async throws -> Void) async throws {
        for attempt in 0... {
            do { return try await body() } catch {
                guard error.localizedDescription.contains(".lock") else { throw error }
                guard attempt < 8 else {
                    throw GitBaselineError.refused("Another Git command is running in this folder. Try again when it’s done.")
                }
                try await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// A commit on top of HEAD with `paths` as they are on disk, on no branch. The same files on the same commit always give the same one.
    /// Refused if one is changed only as staged, which the commit wouldn't have.
    public static func snapshot(of paths: [String], at checkout: String, git: GitRunner) async throws -> CommitID {
        let head = try await git.text(["rev-parse", "--verify", "HEAD^{commit}"], in: checkout)
        let list = Data(paths.map { $0 + "\0" }.joined().utf8)
        let tree = try await withScratch { scratch in
            let env = ["GIT_INDEX_FILE": scratch + "/index"]
            _ = try await git.data(["read-tree", head], in: checkout, environment: env)
            // One could be ignored but staged by hand.
            _ = try await git.data(["add", "--all", "--force", "--pathspec-from-file=-", "--pathspec-file-nul"], in: checkout, environment: env, stdin: list)
            return try await git.text(["write-tree"], in: checkout, environment: env)
        }
        let staged = try await git.data(["diff-index", "--cached", "--ita-invisible-in-index", "-z", "--no-renames", "--name-only", head, "--"], in: checkout)
            .split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        let stagedOnly = Set(staged).intersection(paths).subtracting(try await changedPaths(from: head, to: tree, in: checkout, git: git)).sorted()
        guard stagedOnly.isEmpty else { throw GitBaselineError.refused(WorktreeFiles.stagedOnly(stagedOnly)) }
        return try CommitID(try await git.text(["commit-tree", tree, "-p", head, "-m", "Pre edits"], in: checkout, environment: identity))
    }

    /// Put `paths` back to HEAD, staged versions included, if they're still what `snapshot` has. New files are deleted.
    public static func discard(_ snapshot: CommitID, of paths: [String], at checkout: String, git: GitRunner) async throws {
        guard try await self.snapshot(of: paths, at: checkout, git: git) == snapshot else {
            throw GitBaselineError.refused("Files here changed meanwhile, so they stay here too. The host has them as they were before that.")
        }
        let changes = try await changedFiles(from: snapshot.value + "^", to: snapshot.value, in: checkout, git: git)
        func list(_ paths: [String]) -> Data { Data(paths.map { $0 + "\0" }.joined().utf8) }
        try await retryingLock { _ = try await git.data(["reset", "--quiet", "--pathspec-from-file=-", "--pathspec-file-nul", "HEAD"], in: checkout, stdin: list(paths)) }
        let new = changes.filter { $0.status == "A" }.map(\.path), known = changes.filter { $0.status != "A" }.map(\.path)
        try WorktreeFiles.deleteNew(new, at: checkout)
        if !known.isEmpty {
            try await retryingLock { _ = try await git.data(["restore", "--quiet", "--worktree", "--pathspec-from-file=-", "--pathspec-file-nul"], in: checkout, stdin: list(known)) }
        }
    }

    /// How `local` and `other`, both in the repository, stand to each other.
    public static func relation(of local: CommitID, to other: CommitID, in path: String, git: GitRunner) async throws -> BranchRelation {
        let counts = try await git.text(["rev-list", "--left-right", "--count", "\(local)...\(other)", "--"], in: path).split(whereSeparator: \.isWhitespace)
        guard counts.count == 2 else { throw GitBaselineError.refused("Couldn’t compare \(local.value.prefix(9)) with \(other.value.prefix(9)).") }
        return BranchRelation(isAhead: counts[0] != "0", isBehind: counts[1] != "0")
    }

    /// The files that differ between two commits, with Git's status letter.
    public static func changedFiles(from: String, to: String, in path: String, git: GitRunner) async throws -> [(path: String, status: Character)] {
        let fields = try await git.data(["diff-tree", "-r", "-z", "--no-renames", "--name-status", from, to], in: path)
            .split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        return stride(from: 0, to: fields.count - 1, by: 2).map { (fields[$0 + 1], fields[$0].first ?? "M") }
    }

    /// What one chat turn changed: its saved result against the state captured before it, its parent.
    static func runChanges(_ run: ProcessRunID, after cursor: WorktreeChanges.Cursor?, in checkout: String, git: GitRunner) async throws -> WorktreeChanges {
        let result = "refs/pre/results/\(run)"
        let base = try await git.text(["rev-parse", "--verify", result + "^"], in: checkout)
        let tree = try await git.text(["rev-parse", "--verify", result + "^{tree}"], in: checkout)
        return try await changesBatch(from: base, to: tree, after: cursor, in: checkout, git: git)
    }
}

extension WorktreeFiles {
    /// Why files don't move when only the index has their changes: on disk they're as in the last commit.
    public static func stagedOnly(_ files: [String]) -> String {
        "These files have changes that are only staged: \(files.prefix(5).joined(separator: ", "))\(files.count > 5 ? " and \(files.count - 5) more" : ""). Commit or unstage them, then try again. Nothing was moved."
    }

    /// Delete files, and the folders that leaves empty. Links go, never what they point to.
    public static func deleteNew(_ paths: [String], at root: String) throws {
        for path in paths {
            let relative = try RelativePath(path).value
            if exists(root + "/" + relative) { try FileManager.default.removeItem(atPath: root + "/" + relative) }
            var parent = (relative as NSString).deletingLastPathComponent
            // `rmdir` refuses one that isn't empty.
            while !parent.isEmpty, rmdir(root + "/" + parent) == 0 { parent = (parent as NSString).deletingLastPathComponent }
        }
    }

    /// Bytes a file or folder takes on disk. Links count as themselves.
    static func size(_ path: String) -> Int64 {
        func own(_ path: String) -> Int64 {
            var info = stat()
            return lstat(path, &info) == 0 ? Int64(info.st_blocks) * 512 : 0
        }
        guard isDirectory(path), let files = FileManager.default.enumerator(atPath: path) else { return own(path) }
        var total = own(path)
        while let file = files.nextObject() as? String { total += own(path + "/" + file) }
        return total
    }

    /// Files at `root` that would be written over if its checkout moved by `changes`: those in `edited`, and others Git doesn't
    /// track, ignored ones included, where the new commit has a file.
    public static func inTheWay(of changes: [(path: String, status: Character)], edited: Set<String>, at root: String) -> [String] {
        let removed = changes.filter { $0.status == "D" }.map(\.path)
        // A tracked folder that becomes a file, or a name that only changes case, is there too.
        var replaced = Set(removed.map { $0.lowercased() })
        for path in removed {
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty, replaced.insert(parent.lowercased()).inserted { parent = (parent as NSString).deletingLastPathComponent }
        }
        var found: Set<String> = []
        for (path, status) in changes {
            if edited.contains(path) { found.insert(path) }
            // An edited file, or one Git doesn't track, where the commit has a folder.
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty {
                let isUntracked = status == "A" && !replaced.contains(parent.lowercased()) && exists(root + "/" + parent) && !isDirectory(root + "/" + parent)
                if isUntracked || edited.contains(parent) { found.insert(parent) }
                parent = (parent as NSString).deletingLastPathComponent
            }
            guard status == "A" else { continue }
            if !replaced.contains(path.lowercased()) {
                if exists(root + "/" + path) { found.insert(path) }
            } else if isDirectory(root + "/" + path) {
                // A tracked folder becomes this file. Whatever else is in it would go too.
                for name in (try? FileManager.default.subpathsOfDirectory(atPath: root + "/" + path)) ?? [] {
                    let file = path + "/" + name
                    if !replaced.contains(file.lowercased()), !isDirectory(root + "/" + file) { found.insert(file) }
                }
            }
        }
        return found.sorted()
    }
}

extension GitIdentity {
    var environment: [String: String] {
        ["GIT_AUTHOR_NAME": name, "GIT_AUTHOR_EMAIL": email, "GIT_COMMITTER_NAME": name, "GIT_COMMITTER_EMAIL": email]
    }
}
