#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreCore

/// One `git commit` with the hooks active in a checkout, run as the account would in its own shell: its
/// login environment, its Git configuration and its tools. Nothing can prompt or open an editor. All other
/// Git commands Pre runs on a host keep hooks off.
public final class AccountCommit: @unchecked Sendable {
    private let lock = NSLock()
    private var run: ProcessRun?
    private var canceled = false

    /// The most of what's printed that is kept, from its end.
    static let maxOutput = 32 * 1024

    public init() {}

    /// End Git and the hook it runs. Before it started, it won't.
    public func cancel() {
        lock.withLock {
            canceled = true
            run?.cancel()
        }
    }

    var isCanceled: Bool { lock.withLock { canceled } }

    /// Commit what's staged at `path`. Returns what was printed. Only the branch says whether there's a commit:
    /// canceling can come too late, and a hook that runs afterwards can fail.
    func commit(at path: String, message: String, author: GitIdentity, signingOff: Bool = false, skippingHooks: Bool, environment: [String: String]) async throws -> String {
        try await GitBaselines.withScratch { [self] scratch in
            let printed = scratch + "/printed"
            // Printed to a file, so that something a hook leaves running doesn't hold up the commit.
            var arguments = ["-c", #"out=$1; shift; exec git "$@" >"$out" 2>&1"#, "sh", printed,
                             "-c", "maintenance.auto=false", "-c", "gc.auto=0",
                             "commit", "--quiet", "--no-gpg-sign", "--cleanup=whitespace", "-F", "-"]
            if signingOff { arguments.append("--signoff") }
            if skippingHooks { arguments.append("--no-verify") }
            let base = Self.cleaned(environment)
            let request = ProcessRequest(executable: "/bin/sh", arguments: arguments, workingDirectory: URL(fileURLWithPath: path),
                                         environment: base,
                                         environmentAdditions: author.environment.merging(["GIT_EDITOR": "true", "GIT_TERMINAL_PROMPT": "0"]) { $1 },
                                         stdin: Data((message + "\n").utf8))
            let started: ProcessRun? = lock.withLock {
                guard !canceled else { return nil }
                run = ProcessRunner.shared.startRaw(request, onData: { _, _ in }, onFinished: { _ in })
                return run
            }
            guard let started else { return "" }
            if case .failedToLaunch(let problem) = await started.wait() { return problem }
            return Self.end(of: printed)
        }
    }

    /// Without what would point Git or a hook at another repository.
    private static func cleaned(_ environment: [String: String]) -> [String: String] {
        var base = environment
        for name in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY", "GIT_PREFIX", "GIT_NAMESPACE"] { base[name] = nil }
        return base
    }

    /// Whether a commit at `path` runs a hook, with the account's configuration.
    public static func hasHooks(at path: String, environment: [String: String]) async -> Bool {
        let request = ProcessRequest(executable: "/bin/sh", arguments: ["-c", "exec git rev-parse --path-format=absolute --git-path hooks"],
                                     workingDirectory: URL(fileURLWithPath: path), environment: cleaned(environment))
        let output = await ProcessRunner.shared.run(request, timeout: 30)
        guard output.outcome.isSuccess else { return false }
        let folder = output.stdoutText.trimmingCharacters(in: .newlines)
        return ["pre-commit", "prepare-commit-msg", "commit-msg", "post-commit"].contains {
            access(folder + "/" + $0, X_OK) == 0 && !WorktreeFiles.isDirectory(folder + "/" + $0)
        }
    }

    private static func end(of file: String) -> String {
        guard let handle = FileHandle(forReadingAtPath: file) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > UInt64(maxOutput) ? size - UInt64(maxOutput) : 0)
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension GitBaselines {
    /// Commit `tree`, the files the person chose as they saw them, on top of `head` in `checkout`. Hooks may
    /// change those files. Any others they put in the commit are named in `additions`.
    ///
    /// Without a commit, everything is staged as it was before, apart from what the hooks staged.
    static func commit(tree: String, on head: CommitID, in checkout: String, message: String, author: GitIdentity, signingOff: Bool = false, skippingHooks: Bool,
                       environment: [String: String], run: AccountCommit, git: GitRunner) async throws -> HostCommitResult {
        let chosen = Set(try await changedPaths(from: head.value, to: tree, in: checkout, git: git))
        return try await withIndexCopy(of: checkout, git: git) { before in
            try await retryingLock { _ = try await git.data(["read-tree", "--reset", tree], in: checkout) }
            _ = try? await git.data(["update-index", "-q", "--refresh"], in: checkout)
            let printed: String
            do {
                printed = try await run.commit(at: checkout, message: message, author: author, signingOff: signingOff, skippingHooks: skippingHooks, environment: environment)
            } catch {
                try? await restoreStaged(before, committing: tree, in: checkout, git: git)
                throw error
            }
            let made = try CommitID(try await git.text(["rev-parse", "--verify", "HEAD^{commit}"], in: checkout))
            guard made != head else {
                try? await restoreStaged(before, committing: tree, in: checkout, git: git)
                return HostCommitResult(commit: nil, output: printed, isCanceled: run.isCanceled)
            }
            // Against where the branch was: a hook may have amended the commit or made another.
            let added = try await changedPaths(from: head.value, to: made.value, in: checkout, git: git).filter { !chosen.contains($0) }
            return HostCommitResult(commit: made, additions: added.isEmpty ? nil : HookAdditions(commit: made, parent: head, files: added))
        }
    }

    /// Put back the index copied in `before`, with what hooks staged since `tree` was.
    private static func restoreStaged(_ before: [String: String], committing tree: String, in checkout: String, git: GitRunner) async throws {
        guard let copy = before["GIT_INDEX_FILE"] else { return }
        let now = try await git.text(["write-tree"], in: checkout)
        try await stage(try await filePairs(from: tree, to: now, in: checkout, git: git).map { ($0.path, $0.modes[1], $0.hashes[1]) },
                        in: checkout, environment: before, git: git)
        let live = try await git.text(["rev-parse", "--path-format=absolute", "--git-path", "index"], in: checkout), lock = live + ".lock"
        try await retryingLock {
            guard !WorktreeFiles.exists(lock) else { throw GitBaselineError.refused("\(lock) exists.") }
            let modified = try FileManager.default.attributesOfItem(atPath: copy)[.modificationDate]
            try FileManager.default.copyItem(atPath: copy, toPath: lock)
            // Linux doesn't keep the date, which tells Git which files to read again.
            if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: lock) }
            guard rename(lock, live) == 0 else {
                unlink(lock)
                throw GitBaselineError.refused("Couldn’t restore what was staged.")
            }
        }
    }

    /// Stage exact versions. Mode 000000 removes a file from the index.
    static func stage(_ versions: [(path: String, mode: String, hash: String)], in checkout: String, environment: [String: String] = [:],
                      git: GitRunner) async throws {
        guard !versions.isEmpty else { return }
        let input = Data(versions.map { "\($0.mode) \($0.hash)\t\($0.path)\0" }.joined().utf8)
        _ = try await git.data(["update-index", "-z", "--index-info"], in: checkout, environment: environment, stdin: input)
    }
}

/// Committing in worktrees on their own branch.
extension ManagedWorktrees {
    /// Commit the files as `revision` has them, with the hooks active there and without signing.
    public func commit(_ id: String, revision: CommitID, message: String, author: GitIdentity, skippingHooks: Bool,
                       environment: [String: String], run: AccountCommit) async throws -> HostCommitResult {
        guard let record = record(id), let branch = record.branch, let lease = WorktreeLease.take(on: record.state) else {
            throw ManagedWorktreeError.unknown(id)
        }
        defer { withExtendedLifetime(lease) {} }
        try await verify(record)
        guard await currentBranch(of: record) == branch.name, let head = await head(of: record) else {
            throw ManagedWorktreeError.refused("This worktree isn’t on \(branch.name) any more. Switch back to it in a terminal first.")
        }
        guard branch.hookAdditions?.commit != head else {
            throw ManagedWorktreeError.refused("A hook added files to the last commit. Choose Undo Commit or Keep Commit first.")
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
        // Files shown as changed are committed as they are on disk. One that's only staged isn't.
        let shown = Set(try await GitBaselines.changedPaths(from: head.value, to: tree, in: record.path, git: git))
        // Git can't say what's staged until every conflict is.
        if try await !hasUnmerged(record), let path = try await stagedOnly(in: record).subtracting(shown).sorted().first {
            throw ManagedWorktreeError.refused("\(path) has a staged version that differs from the file. Commit or unstage it in a terminal there first.")
        }
        // A merge can end with the files as they were.
        if merged.isEmpty, shown.isEmpty { throw ManagedWorktreeError.refused("There’s nothing to commit.") }
        let result = try await GitBaselines.commit(tree: tree, on: head, in: record.path, message: message, author: author,
                                                   skippingHooks: skippingHooks, environment: environment, run: run, git: git)
        if result.commit != nil, result.additions != branch.hookAdditions { try update(id) { $0.branch?.hookAdditions = result.additions } }
        return result
    }

    func hasUnmerged(_ record: RunWorktree) async throws -> Bool {
        try await !git.data(["ls-files", "--unmerged", "-z"], in: record.path).isEmpty
    }

    /// Keep a commit hooks added files to, or take it off the branch. Undoing changes no file. What the commit had stays
    /// staged only where the file on disk differs, or a merge needs it, so that no version is lost.
    public func settleHookAdditions(_ id: String, commit: CommitID, undoing: Bool) async throws {
        guard let record = record(id), let branch = record.branch, let lease = WorktreeLease.take(on: record.state) else {
            throw ManagedWorktreeError.unknown(id)
        }
        defer { withExtendedLifetime(lease) {} }
        try await verify(record)
        guard let additions = branch.hookAdditions, additions.commit == commit, await currentBranch(of: record) == branch.name,
              await head(of: record) == commit else {
            throw ManagedWorktreeError.refused("This commit was already kept or undone, or there’s a newer one.")
        }
        guard undoing else {
            try update(id) { $0.branch?.hookAdditions = nil }
            return
        }
        if let operation = try await GitBaselines.operation(at: record.path, git: git) {
            throw ManagedWorktreeError.refused("A \(operation) is in progress in this worktree. Finish or abort it in a terminal first.")
        }
        try await undo(commit, to: additions.parent, added: Set(additions.files), moving: ["refs/heads/" + branch.name], in: record)
        try update(id) { $0.branch?.hookAdditions = nil }
    }

    /// Point `ref`, `update-ref`'s arguments that name one, from `commit` back at `parent` and keep every edit.
    func undo(_ commit: CommitID, to parent: CommitID, added: Set<String>, moving ref: [String], in record: RunWorktree) async throws {
        let parents = try await git.text(["rev-parse", commit.value + "^@"], in: record.path).split(separator: "\n").map(String.init)
        let merged = parents.first == parent.value ? Array(parents.dropFirst()) : []
        let mergeHead = try await git.text(["rev-parse", "--path-format=absolute", "--git-path", "MERGE_HEAD"], in: record.path)
        let mergeMode = try await git.text(["rev-parse", "--path-format=absolute", "--git-path", "MERGE_MODE"], in: record.path)
        // The merge is in progress again, so that the next commit still has both parents.
        // Without the mode, Git leaves out a parent the other one already has.
        if !merged.isEmpty {
            try Data("no-ff".utf8).write(to: URL(fileURLWithPath: mergeMode))
            try Data((merged.joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: mergeHead))
        }
        do {
            _ = try await git.data(["update-ref", "-m", "undo commit"] + ref + [parent.value, commit.value], in: record.path)
        } catch {
            if !merged.isEmpty {
                unlink(mergeHead)
                unlink(mergeMode)
            }
            throw error
        }
        let trees = try await GitBaselines.trees(at: record.path, head: parent, untracked: .all, git: git)
        let differs = Set(try await GitBaselines.changedPaths(from: trees.index, to: trees.working, in: record.path, git: git))
        let same = try await GitBaselines.filePairs(from: parent.value, to: trees.index, in: record.path, git: git)
            .filter { !differs.contains($0.path) && (merged.isEmpty || added.contains($0.path)) }.map { ($0.path, $0.modes[0], $0.hashes[0]) }
        try await GitBaselines.retryingLock { [git] in try await GitBaselines.stage(same, in: record.path, git: git) }
        _ = try? await git.data(["update-index", "-q", "--refresh"], in: record.path)
    }
}
