#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreCore

/// Worktrees on a branch of their own. Each starts at one of the client's commits and never follows
/// its files. Deleting one keeps its folder with the base commit's files and ignored files, so
/// the next worktree finds its build caches. A folder that's used again gets a new record ID, so
/// nothing recorded for the old worktree can run in the new one.
extension ManagedWorktrees {
    /// Idle folders kept for a workspace.
    static let idleFoldersKept = 2

    // MARK: State

    /// What its changes are compared with: the last commit there for a worktree on its own branch,
    /// the approved baseline otherwise.
    func comparedWith(_ record: RunWorktree) async -> String {
        guard record.branch != nil else { return record.baseline.snapshot.value }
        return await head(of: record)?.value ?? "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
    }

    /// `changedFiles`, or for a worktree on its own branch, the files its next commit would have.
    func uncommittedFiles(in record: RunWorktree) async throws -> [String] {
        guard record.branch != nil else { return try await changedFiles(in: record) }
        let tree = try await GitBaselines.workingTree(at: record.path, head: await head(of: record), untracked: .all, git: git)
        return try await GitBaselines.changedPaths(from: await comparedWith(record), to: tree, in: record.path, git: git)
    }

    /// Files whose staged version is neither the last commit's nor the one on disk, so only the index has it.
    func stagedOnly(in record: RunWorktree) async throws -> Set<String> {
        let trees = try await GitBaselines.trees(at: record.path, head: await head(of: record), untracked: .all, git: git)
        let staged = try await GitBaselines.changedPaths(from: await comparedWith(record), to: trees.index, in: record.path, git: git)
        return Set(staged).intersection(try await GitBaselines.changedPaths(from: trees.index, to: trees.working, in: record.path, git: git))
    }

    public func currentBranch(of record: RunWorktree) async -> String? {
        guard let ref = try? await git.text(["symbolic-ref", "--quiet", "HEAD"], in: record.path), ref.hasPrefix("refs/heads/") else { return nil }
        return String(ref.dropFirst("refs/heads/".count))
    }

    /// Commits on its branch or checked out in it that the client's branch doesn't have, as far as it said.
    func newCommits(in record: RunWorktree, on branch: WorktreeBranch) async throws -> Int {
        var tips = [await head(of: record)?.value].compactMap { $0 }
        if await exists(branch.name) { tips.append("refs/heads/" + branch.name) }
        guard !tips.isEmpty else { return 0 }
        return Int(try await git.text(["rev-list", "--count"] + tips + ["--not", branch.base.value] + (branch.target.map { [$0.value] } ?? []), in: record.path)) ?? 0
    }

    private func exists(_ branch: String) async -> Bool {
        await git.succeeds(["show-ref", "--verify", "--quiet", "refs/heads/" + branch], in: checkout)
    }

    // MARK: Creating

    /// Make a worktree at `commit`, which the repository has, on the first free one of `names`. Takes an
    /// idle folder when there is one, or makes the next `<folder>-worktrees/<name>-<n>`. The caller
    /// makes one at a time.
    public func create(id: String, at commit: CommitID, names: [String], baseBranch: String, beside folder: String) async throws -> RunWorktree {
        var free: String?
        for name in names where free == nil {
            let valid = await git.succeeds(["check-ref-format", "--branch", name], in: checkout)
            if valid, !(await exists(name)) { free = name }
        }
        guard let free else {
            throw ManagedWorktreeError.refused(names.count == 1 ? "The host can’t make a branch named “\(names[0])”. It may already have one. Try another name."
                                               : "Pre couldn’t find a free branch name. Try again.")
        }
        let branch = WorktreeBranch(name: free, base: commit, baseBranch: baseBranch)
        let tree = try await git.text(["rev-parse", "--verify", commit.value + "^{tree}"], in: checkout)
        let baseline = try await GitBaselines.commit(index: tree, working: tree, head: commit, branch: free, in: checkout, git: git)
        _ = try await git.data(["update-ref", GitBaseline.snapshotRef(baseline.snapshot), baseline.snapshot.value], in: checkout)

        func record(at path: String) -> RunWorktree {
            RunWorktree(id: id, project: project, path: path, state: container + "/" + id, baseline: baseline,
                        created: Self.now(), label: free, branch: branch)
        }
        for idle in records() where idle.isIdle {
            guard let (found, lease) = try? takeAlone(idle.id) else { continue }
            defer { withExtendedLifetime(lease) {} }
            guard (try? await verify(found)) != nil else {
                // Something else may be there now, so only a folder that's gone is forgotten.
                if !WorktreeFiles.exists(found.path) { try? await deleteFolder(found) }
                continue
            }
            do {
                try await reuse(found.path, for: branch, baseline: baseline)
                let made = record(at: found.path)
                try add(made)
                await forgetRecord(found)
                return made
            } catch {
                // It can't be brought to this commit, so it's no use to later ones either.
                await dropBranch(free, at: found.path)
                try? await deleteFolder(found)
            }
        }

        let parent = folder + "-worktrees", name = (folder as NSString).lastPathComponent
        guard let path = (1...999).lazy.map({ "\(parent)/\(name)-\($0)" }).first(where: { !WorktreeFiles.exists($0) }) else {
            throw ManagedWorktreeError.refused("There are too many worktrees in \(parent).")
        }
        await forgetMissing(at: path)
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        do {
            _ = try await git.data(["worktree", "add", "--quiet", "--lock", "--reason", "Pre worktree", "-b", free, "--", path, commit.value], in: checkout)
            try await GitBaselines.verify(baseline.snapshot, at: path, git: git)
            let made = record(at: path)
            try add(made)
            return made
        } catch {
            _ = try? await git.data(["worktree", "remove", "--force", "--force", "--", path], in: checkout)
            _ = try? await git.data(["branch", "-D", "--", free], in: checkout)
            rmdir(parent)
            throw error
        }
    }

    /// Switch an idle folder to a new branch, writing only files that differ. What the last branch
    /// ignored and this one doesn't goes, and secrets are looked for again under the new rules.
    private func reuse(_ path: String, for branch: WorktreeBranch, baseline: GitBaseline) async throws {
        _ = try await git.data(["checkout", "--quiet", "--force", "--no-track", "-b", branch.name, branch.base.value, "--"], in: path)
        try await empty(path)
        try await GitBaselines.verify(baseline.snapshot, at: path, git: git)
    }

    // MARK: Committing

    /// Commit the files as `revision` has them, without hooks or signing.
    public func commit(_ id: String, revision: CommitID, message: String, author: GitIdentity) async throws -> CommitID {
        guard let record = record(id), let branch = record.branch, let lease = WorktreeLease.take(on: record.state) else {
            throw ManagedWorktreeError.unknown(id)
        }
        defer { withExtendedLifetime(lease) {} }
        try await verify(record)
        guard await currentBranch(of: record) == branch.name, let head = await head(of: record) else {
            throw ManagedWorktreeError.refused("This worktree isn’t on \(branch.name) any more. Switch back to it in a terminal first.")
        }
        let operation = try await GitBaselines.operation(at: record.path, git: git), merged = try await mergeHeads(in: record)
        if let operation, operation != "merge" {
            throw ManagedWorktreeError.refused("A \(operation) is in progress in this worktree. Finish or abort it in a terminal first.")
        }
        if let path = try await unresolvedFiles(in: record).first {
            throw ManagedWorktreeError.refused("\(path) still has a conflict. Resolve it, then commit. If it’s resolved, stage it with git add (or git rm) in a terminal there.")
        }
        guard !author.name.isEmpty, !author.email.isEmpty, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ManagedWorktreeError.refused("A commit needs a message, a name and an email address.")
        }
        let tree = try await GitBaselines.workingTree(at: record.path, head: head, untracked: .all, git: git)
        guard tree == revision.value else {
            throw ManagedWorktreeError.refused("Files in this worktree changed since you looked. Check them, then commit again.")
        }
        // Files shown as changed are committed as they are on disk. One that's only staged isn't shown.
        let shown = Set(try await GitBaselines.changedPaths(from: head.value, to: tree, in: record.path, git: git))
        // Git can't say what's staged until every conflict is.
        let hasUnmerged = try await !git.data(["ls-files", "--unmerged", "-z"], in: record.path).isEmpty
        if !hasUnmerged, let path = try await stagedOnly(in: record).subtracting(shown).sorted().first {
            throw ManagedWorktreeError.refused("\(path) has a staged version that differs from the file. Commit or unstage it in a terminal there first.")
        }
        // A merge can end with the files as they were.
        if merged.isEmpty, try await git.text(["rev-parse", head.value + "^{tree}"], in: record.path) == tree {
            throw ManagedWorktreeError.refused("There’s nothing to commit.")
        }
        let made = try CommitID(try await git.text(["commit-tree", tree] + ([head.value] + merged).flatMap { ["-p", $0] } + ["-F", "-"], in: record.path,
                                                   environment: author.environment, stdin: Data((message + "\n").utf8)))
        try await GitBaselines.retryingLock { [git] in _ = try await git.data(["read-tree", "--reset", tree], in: record.path) }
        _ = try await git.data(["update-ref", "-m", "commit", "refs/heads/" + branch.name, made.value, head.value], in: record.path)
        if !merged.isEmpty { _ = try await git.data(["merge", "--quit"], in: record.path) }
        _ = try? await git.data(["update-index", "-q", "--refresh"], in: record.path)
        return made
    }

    // MARK: Deleting

    /// What only this worktree has, in words, or nil when nothing would be missed.
    private func work(in record: RunWorktree, on branch: WorktreeBranch) async throws -> String? {
        var found: [String] = []
        if await currentBranch(of: record) != branch.name { found.append("another branch or commit checked out") }
        if let operation = try await GitBaselines.operation(at: record.path, git: git) { return "an unfinished \(operation)" }
        guard let changed = try? await uncommittedFiles(in: record), let staged = try? await stagedOnly(in: record).subtracting(changed) else {
            return "changes that can’t be read"
        }
        if !changed.isEmpty { found.append(changed.count == 1 ? "1 uncommitted file" : "\(changed.count) uncommitted files") }
        if !staged.isEmpty { found.append(staged.count == 1 ? "1 file with changes only staged" : "\(staged.count) files with changes only staged") }
        let commits = try await newCommits(in: record, on: branch)
        if commits > 0 { found.append(commits == 1 ? "1 commit made there" : "\(commits) commits made there") }
        if try await hasSavedState(in: record) { found.append("saved chats, tasks or settings") }
        guard let last = found.popLast() else { return nil }
        return found.isEmpty ? last : found.joined(separator: ", ") + " and " + last
    }

    /// Delete a worktree and its branch, keeping its folder idle unless there are enough. `endingWork` runs
    /// once nothing else can use it and before anything goes.
    public func delete(_ id: String, discardingWork: Bool, endingWork: @Sendable () async -> Void) async throws {
        // Reading its changes holds it for a moment.
        if let found = record(id) { _ = await isInUse(found) }
        let (record, lease) = try takeAlone(id)
        defer { withExtendedLifetime(lease) {} }
        guard let branch = record.branch else { throw ManagedWorktreeError.unknown(id) }
        try await verify(record)
        if !discardingWork, let work = try await work(in: record, on: branch) {
            throw ManagedWorktreeError.needsConfirmation("“\(branch.name)” has \(work). Deleting it can’t be undone.")
        }
        await endingWork()
        if records().filter(\.isIdle).count < Self.idleFoldersKept, (try? await makeIdle(record, on: branch)) != nil { return }
        try await deleteFolder(record)
        _ = try? await git.data(["branch", "-D", "--", branch.name], in: checkout)
    }

    /// Empty the folder of all but ignored files that may stay, and record it as idle.
    private func makeIdle(_ record: RunWorktree, on branch: WorktreeBranch) async throws {
        try await GitBaselines.abandonOperation(at: record.path, git: git)
        // The client's commit, as commits made here go with the branch.
        _ = try await git.data(["checkout", "--quiet", "--force", "--detach", branch.base.value, "--"], in: record.path)
        try await empty(record.path)
        try await GitBaselines.verify(record.baseline.snapshot, at: record.path, git: git)
        let id = UUID().uuidString.lowercased()
        let idle = RunWorktree(id: id, project: project, path: record.path, state: container + "/" + id, baseline: record.baseline,
                               created: Self.now(), label: record.label, isIdle: true)
        try add(idle)
        await dropBranch(branch.name, at: record.path)
        await forgetRecord(record)
    }

    private func dropBranch(_ name: String, at path: String) async {
        _ = try? await git.data(["checkout", "--quiet", "--force", "--detach", "--"], in: path)
        // Refused while another worktree has it checked out, which then keeps it.
        _ = try? await git.data(["branch", "-D", "--", name], in: checkout)
    }

    private func deleteFolder(_ record: RunWorktree) async throws {
        _ = try await git.data(["worktree", "remove", "--force", "--force", "--", record.path], in: checkout)
        guard !WorktreeFiles.exists(record.path) else { throw ManagedWorktreeError.refused("Git left files in \(record.path).") }
        await forget(record)
    }

    /// Drop a record whose folder has another one now.
    private func forgetRecord(_ record: RunWorktree) async {
        await dropResults(of: record.uses.map(\.run))
        unlink(record.state + ".json")
        unlink(record.state + ".lock")
    }

    public func removeIdleFolders() async throws {
        for idle in records() where idle.isIdle {
            let (record, lease) = try takeAlone(idle.id)
            defer { withExtendedLifetime(lease) {} }
            try await verify(record)
            try await deleteFolder(record)
        }
    }

    // MARK: Cleaning

    /// Delete ignored files, such as build caches, except in `.pre`.
    public func clean(_ id: String) async throws {
        let (record, lease) = try takeAlone(id)
        defer { withExtendedLifetime(lease) {} }
        guard record.branch != nil else { throw ManagedWorktreeError.unknown(id) }
        try await verify(record)
        let ignored = try await ignoredFiles(at: record.path)
        for path in ignored.files + ignored.folders where !GitBaselines.isPrivate(path) { try Self.delete(path, in: record.path) }
    }

    /// Leave only tracked files and ignored ones that may stay: no `.pre`, and nothing likely to be
    /// secret, except inside a folder that's ignored as a whole (`.venv` has a `cacert.pem`).
    private func empty(_ path: String) async throws {
        _ = try await git.data(["clean", "--quiet", "-ffd"], in: path)
        let ignored = try await ignoredFiles(at: path)
        for file in ignored.files + ignored.folders where GitBaselines.isPrivate(file) || WorktreeChanges.looksSecret(file) {
            try Self.delete(file, in: path)
        }
        // Folders that held only what just went.
        _ = try await git.data(["clean", "--quiet", "-ffd"], in: path)
    }

    /// Ignored files outside folders ignored as a whole, and those folders. Git also names folders
    /// that only happen to hold nothing but ignored files, so those are looked into.
    private func ignoredFiles(at path: String) async throws -> (files: [String], folders: [String]) {
        var waiting = try await git.data(["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"], in: path)
            .split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        var files: Set<String> = [], folders: Set<String> = [], seen: Set<String> = []
        while !waiting.isEmpty {
            let paths = waiting.filter { seen.insert($0).inserted }
            waiting = []
            guard !paths.isEmpty else { break }
            let matched = try await ignored(paths, at: path)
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
    private func ignored(_ paths: [String], at path: String) async throws -> Set<String> {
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
    private static func delete(_ relative: String, in path: String) throws {
        let full = path + "/" + (try RelativePath(relative).value)
        guard WorktreeFiles.exists(full) else { return }
        try FileManager.default.removeItem(atPath: full)
    }
}
