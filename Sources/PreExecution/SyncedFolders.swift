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
/// what the host changed, then write only the files that differ. The last synced baseline's trees
/// hold the per-file hashes, and its HEAD and branch are the ones Pre left.
extension GitBaselines {
    /// A copy as it is on disk now.
    public struct FolderState: Sendable {
        let head: CommitID?
        /// The ref HEAD names, or nil when detached.
        let ref: String?
        let index: String
        let working: String
    }

    public static func folderState(at path: String, git: GitRunner) async throws -> FolderState {
        let head = try? CommitID(try await git.text(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: path))
        let ref = try? await git.text(["symbolic-ref", "--quiet", "HEAD"], in: path)
        let trees = try await trees(at: path, head: head, untracked: .all, git: git)
        return FolderState(head: head, ref: ref, index: trees.index, working: trees.working)
    }

    /// What was done in the folder that neither Pre wrote (`written`: the last synced baseline and
    /// one whose writing was cut short) nor the client's `target` already has. Nil when nothing was.
    public static func hostChanges(at path: String, state: FolderState, written: [GitBaseline], target: GitBaseline,
                                   unbornBranch: String, git: GitRunner) async throws -> HostChanges? {
        let known = written + [target]
        var files = Set(try await changedPaths(from: target.snapshot.value, to: state.working, in: path, git: git))
        for baseline in written where !files.isEmpty {
            files.formIntersection(try await changedPaths(from: baseline.snapshot.value, to: state.working, in: path, git: git))
        }

        // Ignored files never show up above, so look before the client's version lands on one.
        var ignored: [String] = []
        for pair in try await filePairs(from: state.working, to: target.snapshot.value, in: path, git: git) where pair.modes[0] == "000000" {
            guard let found = try await contents(of: path + "/" + pair.path, relative: pair.path, in: path, git: git),
                  found != pair.hashes[1] else { continue }
            files.insert(pair.path)
            ignored.append(pair.path + "=" + found)
        }

        // Staged content that's in no file and in nothing Pre or the client has would be lost.
        var staged = Set(try await filePairs(from: target.index.value, to: state.index, in: path, git: git)
            .filter { $0.modes[1] != "000000" }.map(\.path))
        for tree in [state.working] + known.flatMap({ [$0.index.value, $0.snapshot.value] }) where !staged.isEmpty {
            staged.formIntersection(try await changedPaths(from: tree, to: state.index, in: path, git: git))
        }
        files.formUnion(staged)

        var moved: String?
        let attached = state.ref != nil && state.ref != "refs/heads/" + unbornBranch
        if attached || (state.head != target.head && !written.contains { $0.head == state.head }) {
            let place = attached ? "Now on branch \(state.ref!.replacingOccurrences(of: "refs/heads/", with: ""))" : "HEAD moved"
            moved = place + (state.head.map { " at \($0.value.prefix(9))" } ?? "")
        }
        guard !files.isEmpty || moved != nil else { return nil }
        return HostChanges(files: Array(files), head: moved, revision: revision(state, ignored: ignored))
    }

    /// Names one exact state of the folder, including `ignored` files a sync would write over.
    public static func revision(_ state: FolderState, ignored: [String] = []) -> String {
        ([state.head?.value ?? "", state.ref ?? "", state.index, state.working] + ignored).joined(separator: " ")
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
    /// differ, so unchanged sources keep their dates and ignored build caches stay. Returns how
    /// many files were written or deleted.
    public static func update(_ path: String, from state: FolderState, to target: GitBaseline,
                              unbornBranch: String, git: GitRunner) async throws -> Int {
        // First, as it's what a Git command running in the folder refuses. Keeps known file dates.
        try await retryingLock { _ = try await git.data(["read-tree", "--reset", target.index.value + "^{tree}"], in: path) }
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

    /// Drop a merge, rebase, cherry-pick or revert in progress, with any unresolved conflicts, so
    /// the folder can be read and replaced. Files stay as they are.
    public static func abandonOperation(at path: String, git: GitRunner) async throws {
        for operation in ["merge", "rebase", "cherry-pick", "revert"] { _ = try? await git.data([operation, "--quit"], in: path) }
        let head = await git.succeeds(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: path)
        try await retryingLock { _ = try await git.data(["read-tree"] + (head ? ["--reset", "HEAD"] : ["--empty"]), in: path) }
    }

    /// Another Git command (a prompt's `git status`, say) can hold the index for a moment.
    private static func retryingLock(_ body: () async throws -> Void) async throws {
        for attempt in 0... {
            do { return try await body() } catch {
                guard error.localizedDescription.contains(".lock") else { throw error }
                guard attempt < 8 else {
                    throw GitBaselineError.refused("Another Git command is running in the synced folder. Try again when it’s done.")
                }
                try await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}

extension ManagedWorktrees {
    /// Runs a synced folder's record remembers. It lives on, so older ones and their results go.
    static let syncedRunsKept = 20

    public var syncedFolder: RunWorktree? { records().first { $0.sync != nil } }

    /// Forget all but the synced folder's latest runs.
    public func trimRuns(in id: String) async {
        guard let record = record(id), record.sync != nil, record.uses.count > Self.syncedRunsKept else { return }
        let old = record.uses.dropLast(Self.syncedRunsKept).filter { $0.ended != nil }.map(\.run)
        guard !old.isEmpty else { return }
        _ = try? update(id) { $0.uses.removeAll { old.contains($0.run) } }
        await dropResults(of: old)
    }
}
