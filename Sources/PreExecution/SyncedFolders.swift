#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreCore

/// Keeping a managed copy in step with a client's files while shells and tasks use it: first find
/// what the host changed, then write only the other files that differ. The record's baseline is what
/// both sides last agreed on: its trees hold the per-file hashes, and its HEAD is the one Pre left.
extension GitBaselines {
    /// A copy as it is on disk now.
    public struct FolderState: Sendable {
        public let head: CommitID?
        /// The ref HEAD names, or nil when detached.
        let ref: String?
        let index: String
        public let working: String
    }

    public static func folderState(at path: String, git: GitRunner) async throws -> FolderState {
        let head = try? CommitID(try await git.text(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: path))
        let ref = try? await git.text(["symbolic-ref", "--quiet", "HEAD"], in: path)
        let trees = try await trees(at: path, head: head, untracked: .all, git: git)
        return FolderState(head: head, ref: ref, index: trees.index, working: trees.working)
    }

    /// Names a folder's exact state.
    public static func revision(_ state: FolderState) -> String {
        [state.head?.value ?? "", state.ref ?? "", state.index, state.working].joined(separator: " ")
    }

    /// The host's own changes: what's reported, which lists only so many files, and every path.
    public struct HostEdits: Sendable {
        public let changes: HostChanges
        public let paths: Set<String>
        public let conflicts: Set<String>

        public init(changes: HostChanges, paths: Set<String> = [], conflicts: Set<String> = []) {
            self.changes = changes
            self.paths = paths
            self.conflicts = conflicts
        }
    }

    /// What the host's copy has that the client's `target` doesn't, one entry per file, leaving out
    /// what Pre wrote itself: the last agreed version (`agreed`) and one whose writing was cut
    /// short (`pending`). `accepted` versions may be written over, so they don't count. Nil when
    /// there's nothing to keep.
    public static func hostChanges(at path: String, state: FolderState, agreed: GitBaseline, pending: GitBaseline?, target: GitBaseline,
                                   accepted: [String: String], unbornBranch: String, git: GitRunner) async throws -> HostEdits? {
        let written = [agreed] + [pending].compactMap { $0 }
        var paths = Set(try await changedPaths(from: target.snapshot.value, to: state.working, in: path, git: git))
        for baseline in written where !paths.isEmpty {
            paths.formIntersection(try await changedPaths(from: baseline.snapshot.value, to: state.working, in: path, git: git))
        }
        let changedHere = Set(try await changedPaths(from: agreed.snapshot.value, to: target.snapshot.value, in: path, git: git))
        let pairs = try await filePairs(from: state.working, to: target.snapshot.value, in: path, git: git)
        var versions = Dictionary(uniqueKeysWithValues: pairs.map { ($0.path, $0.modes[0] + " " + $0.hashes[0]) })
        var problems: [String] = []

        // Ignored files never show up above, so look before the client's version lands on one.
        for pair in pairs where pair.modes[0] == "000000" {
            guard let found = try await contents(of: path + "/" + pair.path, relative: pair.path, in: path, git: git),
                  found != pair.hashes[1] else { continue }
            paths.insert(pair.path)
            versions[pair.path] = "ignored " + found
            if found == "folder" { problems.append("\(pair.path) is a folder on the host and a file here.") }
        }
        paths = paths.filter { accepted[$0] == nil || accepted[$0] != versions[$0] }

        // A path can't be a file on one side and a folder on the other.
        for file in pairs.map(\.path) where !paths.contains(file) {
            var folder = (file as NSString).deletingLastPathComponent
            while !folder.isEmpty {
                if paths.contains(folder) { problems.append("\(folder) is a file on the host and a folder here.") }
                folder = (folder as NSString).deletingLastPathComponent
            }
        }
        let sent = Set(pairs.filter { $0.modes[1] != "000000" }.map(\.path)).subtracting(paths)
        for file in paths {
            var folder = (file as NSString).deletingLastPathComponent
            while !folder.isEmpty {
                if sent.contains(folder) { problems.append("\(folder) is a folder on the host and a file here.") }
                folder = (folder as NSString).deletingLastPathComponent
            }
        }

        // Staged content that's in no file and in nothing Pre or the client has would be lost,
        // except in files left alone, which stay staged as they are.
        var staged = Set(try await filePairs(from: target.index.value, to: state.index, in: path, git: git)
            .filter { $0.modes[1] != "000000" }.map(\.path)).subtracting(paths)
        for tree in [state.working] + (written + [target]).flatMap({ [$0.index.value, $0.snapshot.value] }) where !staged.isEmpty {
            staged.formIntersection(try await changedPaths(from: tree, to: state.index, in: path, git: git))
        }
        if !staged.isEmpty {
            problems.append("\(staged.sorted().prefix(3).joined(separator: ", ")) \(staged.count == 1 ? "has" : "have") staged changes that aren’t in the files.")
        }
        if let name = try await operation(at: path, git: git) { problems.append("A \(name) is in progress on the host.") }

        var moved: String?
        let attached = state.ref != nil && state.ref != "refs/heads/" + unbornBranch
        if attached || (state.head != target.head && !written.contains { $0.head == state.head }) {
            let place = attached ? "Now on branch \(state.ref!.replacingOccurrences(of: "refs/heads/", with: ""))" : "HEAD moved"
            moved = place + (state.head.map { " at \($0.value.prefix(9))" } ?? "")
        }
        guard !paths.isEmpty || moved != nil || !problems.isEmpty else { return nil }

        let files = paths.map { HostFile(path: $0, version: versions[$0] ?? "unknown", isConflict: changedHere.contains($0) || versions[$0]?.hasPrefix("ignored") == true) }
        // Only what the person is shown: Pre's own writes elsewhere don't make it out of date.
        var described = files.map { $0.version + " " + $0.path }.sorted()
        if moved != nil { described.append("HEAD \(state.head?.value ?? "") \(state.ref ?? "")") }
        if !problems.isEmpty { described += ["index " + state.index] + problems }
        let revision = try await git.text(["hash-object", "--stdin"], in: path, stdin: Data(described.joined(separator: "\0").utf8))
        var summary = HostChanges(files: files, head: moved, problem: problems.isEmpty ? nil : problems.prefix(3).joined(separator: " "),
                                  revision: revision)
        if !paths.isEmpty {
            summary.retrievableCount = try await changes(from: agreed.snapshot.value, to: state.working, in: path,
                                                         git: git, limitingTo: paths).files.count
        }
        return HostEdits(changes: summary, paths: paths, conflicts: Set(files.filter(\.isConflict).map(\.path)))
    }

    /// `target`, except that `conflicts` keep the version both sides last had in common. The next
    /// sync still sees both changes, and Retrieve Changes merges from there.
    public static func agreed(_ target: GitBaseline, keeping conflicts: Set<String>, from last: GitBaseline,
                              in path: String, git: GitRunner) async throws -> GitBaseline {
        guard !conflicts.isEmpty else { return target }
        let entries = try await filePairs(from: target.snapshot.value, to: last.snapshot.value, in: path, git: git)
            .filter { conflicts.contains($0.path) }.map { "\($0.modes[1]) \($0.hashes[1])\t\($0.path)" }
        guard !entries.isEmpty else { return target }
        let tree = try await overlay(entries, on: target.snapshot, in: path, git: git)
        return try await commit(index: git.text(["rev-parse", target.index.value + "^{tree}"], in: path), working: tree,
                                head: target.head, branch: target.branch, in: path, git: git)
    }

    /// `agreed`, except that `files` have the last commit's version. The folder and `agreed` must both
    /// have exactly the versions `files` names, so what the folder has becomes the host's own change.
    public static func keepingOnHost(_ files: [String: String], agreed: GitBaseline, at path: String, git: GitRunner) async throws -> GitBaseline {
        func refuse(_ paths: [String], _ reason: String) -> GitBaselineError {
            .refused(paths.sorted().prefix(3).joined(separator: ", ") + (paths.count > 3 ? " and \(paths.count - 3) more" : "") + " " + reason)
        }
        let state = try await folderState(at: path, git: git)
        guard state.head == agreed.head else { throw GitBaselineError.refused("The commit checked out on the host changed.") }
        let empty = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
        let head = agreed.head.map { $0.value + "^{tree}" } ?? empty
        func changed(_ tree: String) async throws -> [String: FilePair] {
            Dictionary(uniqueKeysWithValues: try await filePairs(from: head, to: tree, in: path, git: git).map { ($0.path, $0) })
        }
        func differing(_ pairs: [String: FilePair]) -> [String] {
            files.filter { path, version in pairs[path].map { $0.modes[1] + " " + $0.hashes[1] } != version }.map(\.key)
        }
        let here = try await changed(state.working), last = try await changed(agreed.snapshot.value), staged = try await changed(agreed.index.value)
        let moved = Set(differing(here) + differing(last))
        guard moved.isEmpty else { throw refuse(Array(moved), "isn’t the same on the host. Sync, then try again.") }
        let inIndex = files.keys.filter { staged[$0] != nil }
        guard inIndex.isEmpty else { throw refuse(inIndex, "has staged changes. Unstage them first.") }

        let entries = files.keys.compactMap { path in here[path].map { "\($0.modes[0]) \($0.hashes[0])\t\(path)" } }
        let tree = try await overlay(entries, on: agreed.snapshot, in: path, git: git)
        let kept = try await commit(index: git.text(["rev-parse", agreed.index.value + "^{tree}"], in: path), working: tree,
                                    head: agreed.head, branch: agreed.branch, in: path, git: git)
        let paths = Set(files.keys)
        let back = try await changes(from: kept.snapshot.value, to: state.working, in: path, git: git, limitingTo: paths)
        let stuck = paths.subtracting(back.files.keys)
        guard stuck.isEmpty else { throw refuse(Array(stuck), "couldn’t be brought back from the host later.") }
        return kept
    }

    /// The commit's tree with `entries` ("mode hash\tpath", mode 0 to leave a path out) in place of its own.
    static func overlay(_ entries: [String], on commit: CommitID, in path: String, git: GitRunner) async throws -> String {
        try await withScratch { scratch in
            let env = ["GIT_INDEX_FILE": scratch + "/files"]
            _ = try await git.data(["read-tree", commit.value + "^{tree}"], in: path, environment: env)
            _ = try await git.data(["update-index", "-z", "--replace", "--index-info"], in: path, environment: env,
                                   stdin: Data((entries.joined(separator: "\0") + "\0").utf8))
            return try await git.text(["write-tree"], in: path, environment: env)
        }
    }

    /// The hash of what's at a path no tree lists, or nil when nothing worth keeping is there.
    private static func contents(of full: String, relative: String, in path: String, git: GitRunner) async throws -> String? {
        if WorktreeFiles.isDirectory(full) {
            return (try? FileManager.default.contentsOfDirectory(atPath: full).isEmpty) == true ? nil : "folder"
        }
        if WorktreeFiles.isRegular(full) { return try await git.text(["hash-object", "--", relative], in: path) }
        return WorktreeFiles.exists(full) ? "link" : nil
    }

    /// Bring the folder from `state` to `target`: HEAD, the staged state and only the files that
    /// differ, so unchanged sources keep their dates and ignored build caches stay. The host's
    /// versions of `kept` aren't touched, and what was staged there since Pre last `wrote` stays
    /// staged. Returns how many files were written or deleted.
    public static func update(_ path: String, from state: FolderState, to target: GitBaseline, keeping kept: Set<String>,
                              wrote: [GitBaseline], unbornBranch: String, git: GitRunner) async throws -> Int {
        var index = target.index.value + "^{tree}"
        if !kept.isEmpty {
            var staged = kept
            for baseline in wrote { staged.formIntersection(try await changedPaths(from: baseline.index.value, to: state.index, in: path, git: git)) }
            let entries = try await filePairs(from: target.index.value, to: state.index, in: path, git: git)
                .filter { staged.contains($0.path) }.map { "\($0.modes[1]) \($0.hashes[1])\t\($0.path)" }
            if !entries.isEmpty { index = try await overlay(entries, on: target.index, in: path, git: git) }
        }
        // First, as it's what a Git command running in the folder refuses. Keeps known file dates.
        try await retryingLock { _ = try await git.data(["read-tree", "--reset", index], in: path) }
        if let head = target.head {
            try await retryingLock { _ = try await git.data(["update-ref", "--no-deref", "HEAD", head.value], in: path) }
        } else {
            _ = try await git.data(["symbolic-ref", "HEAD", "refs/heads/" + unbornBranch], in: path)
            _ = try? await git.data(["update-ref", "-d", "refs/heads/" + unbornBranch], in: path)
        }

        let pairs = try await git.data(["diff-tree", "-r", "-z", "--no-renames", "--name-status",
                                        state.working, target.snapshot.value + "^{tree}"], in: path)
            .split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        var written: [String] = [], deleted: [String] = []
        for index in stride(from: 0, to: pairs.count - 1, by: 2) {
            if kept.contains(pairs[index + 1]) { continue }
            let file = try RelativePath(pairs[index + 1]).value
            if pairs[index] != "A", pairs[index] != "M" { deleted.append(file) }
            if pairs[index] != "D" { written.append(file) }
        }
        for file in deleted {
            unlink(path + "/" + file)
            // Folders left empty go too; `rmdir` refuses the others.
            var folder = (file as NSString).deletingLastPathComponent
            while !folder.isEmpty, rmdir(path + "/" + folder) == 0 { folder = (folder as NSString).deletingLastPathComponent }
        }
        if !written.isEmpty {
            let list = Data((written.joined(separator: "\0") + "\0").utf8)
            try await withScratch { scratch in
                let env = ["GIT_INDEX_FILE": scratch + "/files"]
                _ = try await git.data(["read-tree", target.snapshot.value + "^{tree}"], in: path, environment: env)
                _ = try await git.data(["checkout-index", "--force", "--stdin", "-z"], in: path, environment: env, stdin: list)
            }
        }
        // Exits 1 while files differ from the index, which they may.
        _ = try? await git.data(["update-index", "-q", "--refresh"], in: path)

        let touched = Set(written).union(deleted)
        if !touched.isEmpty {
            let now = try await workingTree(at: path, head: target.head, untracked: .all, git: git)
            let wrong = touched.intersection(try await changedPaths(from: target.snapshot.value, to: now, in: path, git: git))
            guard wrong.isEmpty else {
                throw GitBaselineError.refused("\(wrong.sorted().prefix(3).joined(separator: ", ")) didn’t arrive as sent, or changed on the host meanwhile. Sync again.")
            }
        }
        return touched.count
    }

    /// The merge, rebase, cherry-pick or revert in progress there, if any.
    static func operation(at path: String, git: GitRunner) async throws -> String? {
        for (marker, name) in [("MERGE_HEAD", "merge"), ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert"),
                               ("rebase-merge", "rebase"), ("rebase-apply", "rebase")] {
            let file = try await git.text(["rev-parse", "--path-format=absolute", "--git-path", marker], in: path)
            if WorktreeFiles.exists(file) { return name }
        }
        return nil
    }

    /// Drop a merge, rebase, cherry-pick or revert in progress, with any unresolved conflicts, so
    /// the folder can be read and replaced. Files stay as they are.
    public static func abandonOperation(at path: String, git: GitRunner) async throws {
        for operation in ["merge", "rebase", "cherry-pick", "revert"] { _ = try? await git.data([operation, "--quit"], in: path) }
        let head = await git.succeeds(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: path)
        try await retryingLock { _ = try await git.data(["read-tree"] + (head ? ["--reset", "HEAD"] : ["--empty"]), in: path) }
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
}

extension ManagedWorktrees {
    /// Runs a record remembers. Folders live on, so older ones and their results go.
    static let runsKept = 20

    public var syncedFolder: RunWorktree? { records().first { $0.sync != nil } }

    /// Forget all but the folder's latest runs.
    public func trimRuns(in id: String) async {
        guard let record = record(id), record.uses.count > Self.runsKept else { return }
        let old = record.uses.dropLast(Self.runsKept).filter { $0.ended != nil }.map(\.run)
        guard !old.isEmpty else { return }
        _ = try? update(id) { $0.uses.removeAll { old.contains($0.run) } }
        await dropResults(of: old)
    }
}
