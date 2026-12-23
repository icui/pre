#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreCore

/// Runs Git in a folder and returns its standard output. Each side supplies its own: the Mac its
/// process runner with the person's environment, Pre Server `GitProcess` with a fixed one.
/// Every runner disables hooks and passes `--literal-pathspecs`.
public struct GitRunner: Sendable {
    public typealias Body = @Sendable (_ directory: String, _ arguments: [String], _ environment: [String: String], _ stdin: Data?) async throws -> Data
    private let body: Body

    public init(_ body: @escaping Body) {
        self.body = body
    }

    public func data(_ arguments: [String], in directory: String, environment: [String: String] = [:], stdin: Data? = nil) async throws -> Data {
        try await body(directory, arguments, environment, stdin)
    }

    /// Standard output without the trailing newline.
    public func text(_ arguments: [String], in directory: String, environment: [String: String] = [:], stdin: Data? = nil) async throws -> String {
        var text = String(decoding: try await data(arguments, in: directory, environment: environment, stdin: stdin), as: UTF8.self)
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    /// Whether the command succeeds, for probes whose failure is an answer.
    public func succeeds(_ arguments: [String], in directory: String) async -> Bool {
        (try? await data(arguments, in: directory)) != nil
    }
}

public enum GitBaselineError: Error, LocalizedError, Equatable {
    case refused(String)

    public var errorDescription: String? {
        switch self { case .refused(let message): message }
    }
}

/// Capturing, rebuilding and verifying a `GitBaseline`, shared by local worktree runs (step 37),
/// the client side of a host transfer and Pre Server (step 31). Nothing here touches a
/// checkout's live index, HEAD or branches except the new worktree being built.
public enum GitBaselines {
    /// Which untracked (not ignored) files join the working tree.
    public enum Untracked: Equatable, Sendable {
        case none
        case all
        case paths([String])
    }

    /// A `.pre` folder (the repository's, or a workspace's inside it) and anything in it. Never
    /// offered or added as an untracked file or unsaved edit; the repository's `.pre/` is also
    /// kept as HEAD has it in both trees.
    public static func isPrivate(_ path: String) -> Bool {
        path.split(separator: "/").contains(".pre")
    }

    // MARK: Trees

    /// Both the staged tree and the working tree from a single copy of the index, sparing a
    /// second index copy and `.pre/` reset when both are needed together.
    public static func trees(at checkout: String, head: CommitID?, untracked: Untracked,
                             drafts: [String: Data] = [:], git: GitRunner) async throws -> (index: String, working: String) {
        try await withIndexCopy(of: checkout, git: git) { env in
            try await resetPrivate(checkout, head: head, env: env, git: git)
            let index = try await writeTree(checkout, env: env, git: git)
            switch untracked {
            case .none:
                _ = try await git.data(["add", "--update"], in: checkout, environment: env)
            case .all:
                _ = try await git.data(["add", "--all"], in: checkout, environment: env)
            case .paths(let paths):
                _ = try await git.data(["add", "--update"], in: checkout, environment: env)
                let chosen = try paths.filter { !isPrivate($0) }.map { try RelativePath($0).value }
                if !chosen.isEmpty {
                    let list = Data(chosen.joined(separator: "\0").utf8)
                    _ = try await git.data(["add", "--pathspec-from-file=-", "--pathspec-file-nul"], in: checkout,
                                           environment: env, stdin: list)
                }
            }
            for (path, data) in drafts.sorted(by: { $0.key < $1.key }) where !isPrivate(path) {
                let relative = try RelativePath(path).value
                let blob = try await git.text(["hash-object", "-w", "--stdin", "--path=\(relative)"], in: checkout, stdin: data)
                let staged = try await git.text(["ls-files", "--stage", "--", relative], in: checkout, environment: env)
                let mode = staged.hasPrefix("100755") ? "100755" : "100644"
                _ = try await git.data(["update-index", "--add", "--cacheinfo", "\(mode),\(blob),\(relative)"], in: checkout, environment: env)
            }
            try await resetPrivate(checkout, head: head, env: env, git: git)
            let working = try await writeTree(checkout, env: env, git: git)
            return (index, working)
        }
    }

    /// The staged state as a tree, from a copy of the index, with `.pre/` as HEAD has it.
    /// Refuses while files are unmerged.
    public static func indexTree(at checkout: String, head: CommitID?, git: GitRunner) async throws -> String {
        try await withIndexCopy(of: checkout, git: git) { env in
            try await resetPrivate(checkout, head: head, env: env, git: git)
            return try await writeTree(checkout, env: env, git: git)
        }
    }

    /// The working files as a tree, from a copy of the index: tracked files as they are on disk
    /// (deletions included), the chosen untracked files, then `drafts` (repository-relative path
    /// to unsaved bytes) on top, with `.pre/` as HEAD has it. The index's stat cache spares
    /// rehashing unchanged files.
    public static func workingTree(at checkout: String, head: CommitID?, untracked: Untracked,
                                   drafts: [String: Data] = [:], git: GitRunner) async throws -> String {
        // No pathspec: `.` fails in a new repository whose index is still empty.
        try await withIndexCopy(of: checkout, git: git) { env in
            switch untracked {
            case .none:
                _ = try await git.data(["add", "--update"], in: checkout, environment: env)
            case .all:
                _ = try await git.data(["add", "--all"], in: checkout, environment: env)
            case .paths(let paths):
                _ = try await git.data(["add", "--update"], in: checkout, environment: env)
                let chosen = try paths.filter { !isPrivate($0) }.map { try RelativePath($0).value }
                if !chosen.isEmpty {
                    let list = Data(chosen.joined(separator: "\0").utf8)
                    _ = try await git.data(["add", "--pathspec-from-file=-", "--pathspec-file-nul"], in: checkout,
                                           environment: env, stdin: list)
                }
            }
            for (path, data) in drafts.sorted(by: { $0.key < $1.key }) where !isPrivate(path) {
                let relative = try RelativePath(path).value
                let blob = try await git.text(["hash-object", "-w", "--stdin", "--path=\(relative)"], in: checkout, stdin: data)
                let staged = try await git.text(["ls-files", "--stage", "--", relative], in: checkout, environment: env)
                let mode = staged.hasPrefix("100755") ? "100755" : "100644"
                _ = try await git.data(["update-index", "--add", "--cacheinfo", "\(mode),\(blob),\(relative)"], in: checkout, environment: env)
            }
            try await resetPrivate(checkout, head: head, env: env, git: git)
            return try await writeTree(checkout, env: env, git: git)
        }
    }

    /// Record `index` and `working` as the two private commits of a baseline, made without
    /// hooks or anyone's identity.
    public static func commit(index: String, working: String, head: CommitID?, branch: String?,
                              in checkout: String, git: GitRunner) async throws -> GitBaseline {
        let indexCommit = try CommitID(try await git.text(["commit-tree", index] + (head.map { ["-p", $0.value] } ?? [])
                                                          + ["-m", "Pre index"], in: checkout, environment: identity))
        let snapshot = try CommitID(try await git.text(["commit-tree", working, "-p", indexCommit.value, "-m", "Pre snapshot"],
                                                       in: checkout, environment: identity))
        return GitBaseline(snapshot: snapshot, index: indexCommit, head: head, branch: branch)
    }

    /// Check that `snapshot` has a baseline's shape: one parent (the index commit), which has
    /// HEAD as its only parent or none.
    public static func read(_ snapshot: CommitID, in repository: String, git: GitRunner) async throws -> (index: CommitID, head: CommitID?) {
        let bad = GitBaselineError.refused("\(snapshot.value.prefix(9)) isn’t a Pre baseline.")
        guard (try? await git.text(["cat-file", "-t", snapshot.value], in: repository)) == "commit" else { throw bad }
        let parents = try await git.text(["rev-parse", snapshot.value + "^@"], in: repository).split(separator: "\n")
        guard parents.count == 1 else { throw bad }
        let index = try CommitID(String(parents[0]))
        let heads = try await git.text(["rev-parse", index.value + "^@"], in: repository).split(separator: "\n")
        guard heads.count <= 1 else { throw bad }
        return (index, try heads.first.map { try CommitID(String($0)) })
    }

    // MARK: Worktrees

    /// Build a new linked worktree of `repository` at `path` (which must not exist) holding the
    /// baseline exactly: HEAD detached at the original commit (or unborn on `unbornBranch`),
    /// the staged state in its index and the working files on disk. Locked against pruning.
    /// Verifies the result and removes the worktree again if anything differs.
    public static func checkOut(_ snapshot: CommitID, from repository: String, at path: String,
                                unbornBranch: String, lockReason: String, git: GitRunner) async throws {
        let (index, head) = try await read(snapshot, in: repository, git: git)
        _ = try await git.data(["worktree", "add", "--detach", "--no-checkout", "--lock", "--reason", lockReason,
                                "--", path, snapshot.value], in: repository)
        do {
            if let head {
                _ = try await git.data(["update-ref", "--no-deref", "HEAD", head.value], in: path)
            } else {
                _ = try await git.data(["symbolic-ref", "HEAD", "refs/heads/" + unbornBranch], in: path)
            }
            _ = try await git.data(["read-tree", index.value + "^{tree}"], in: path)
            try await withScratch { scratch in
                let env = ["GIT_INDEX_FILE": scratch + "/files"]
                _ = try await git.data(["read-tree", snapshot.value + "^{tree}"], in: path, environment: env)
                _ = try await git.data(["checkout-index", "--all", "--force"], in: path, environment: env)
            }
            // Fill the index's stat cache; it exits 1 while files differ from the index, which they may.
            _ = try? await git.data(["update-index", "-q", "--refresh"], in: path)
            try await verify(snapshot, at: path, git: git)
        } catch {
            _ = try? await git.data(["worktree", "unlock", "--", path], in: repository)
            _ = try? await git.data(["worktree", "remove", "--force", "--", path], in: repository)
            throw error
        }
    }

    /// Incrementally refresh an existing clean worktree from `previous` to `snapshot`, touching
    /// only files whose content or mode changed so unchanged source files keep their mtimes and
    /// ignored build caches (`.build/`, `target/`, `build/`, etc.) stay intact. Verifies the
    /// resulting HEAD, index and working tree against `snapshot`.
    public static func refresh(from previous: CommitID, to snapshot: CommitID, at path: String,
                               unbornBranch: String, git: GitRunner) async throws {
        let (index, head) = try await read(snapshot, in: path, git: git)
        if let head {
            _ = try await git.data(["update-ref", "--no-deref", "HEAD", head.value], in: path)
        } else {
            _ = try await git.data(["symbolic-ref", "HEAD", "refs/heads/" + unbornBranch], in: path)
        }
        _ = try await git.data(["read-tree", index.value + "^{tree}"], in: path)

        if previous != snapshot {
            let raw = try await git.data(["diff-tree", "-r", "-z", "--no-renames", "--raw",
                                          previous.value, snapshot.value], in: path)
            let fields = raw.split(separator: 0, omittingEmptySubsequences: false)
                .map { String(decoding: $0, as: UTF8.self) }
            var toDelete: [String] = []
            var toCheckout: [String] = []
            var cursor = 0
            while cursor + 1 < fields.count, fields[cursor].hasPrefix(":") {
                let parts = fields[cursor].dropFirst().split(separator: " ")
                let file = fields[cursor + 1]
                cursor += 2
                guard parts.count == 5 else { continue }
                let status = parts[4]
                if status == "D" {
                    toDelete.append(file)
                } else {
                    if status == "T" { toDelete.append(file) }
                    toCheckout.append(file)
                }
            }

            let root = path.hasSuffix("/") ? String(path.dropLast()) : path
            for rel in toDelete {
                let safe = try RelativePath(rel).value
                let full = root + "/" + safe
                unlink(full)
                // Remove empty parent directories created for deleted files, stopping at worktree root.
                var dir = (full as NSString).deletingLastPathComponent
                while dir.count > root.count && dir.hasPrefix(root + "/") {
                    if rmdir(dir) != 0 { break }
                    dir = (dir as NSString).deletingLastPathComponent
                }
            }

            if !toCheckout.isEmpty {
                let stdin = Data((toCheckout.joined(separator: "\0") + "\0").utf8)
                try await withScratch { scratch in
                    let env = ["GIT_INDEX_FILE": scratch + "/files"]
                    _ = try await git.data(["read-tree", snapshot.value + "^{tree}"], in: path, environment: env)
                    _ = try await git.data(["checkout-index", "--force", "--stdin", "-z"], in: path, environment: env, stdin: stdin)
                }
            }
        }

        _ = try? await git.data(["update-index", "-q", "--refresh"], in: path)
        try await verify(snapshot, at: path, git: git)
    }

    /// Refuse unless the checkout's HEAD, index and files are exactly the baseline's.
    public static func verify(_ snapshot: CommitID, at checkout: String, git: GitRunner) async throws {
        let (index, head) = try await read(snapshot, in: checkout, git: git)
        let current = try? await git.text(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: checkout)
        guard current == head?.value else { throw GitBaselineError.refused("The copy’s HEAD doesn’t match the baseline.") }
        guard try await indexTree(at: checkout, head: head, git: git) == git.text(["rev-parse", index.value + "^{tree}"], in: checkout) else {
            throw GitBaselineError.refused("The copy’s staged changes don’t match the baseline.")
        }
        guard try await workingTree(at: checkout, head: head, untracked: .all, git: git)
                == git.text(["rev-parse", snapshot.value + "^{tree}"], in: checkout) else {
            throw GitBaselineError.refused("The copy’s files don’t match the baseline.")
        }
    }

    /// Paths that differ between two trees or commits.
    public static func changedPaths(from: String, to: String, in checkout: String, git: GitRunner) async throws -> [String] {
        try await git.text(["diff-tree", "-r", "-z", "--no-renames", "--name-only", from, to], in: checkout)
            .split(separator: "\0").map(String.init)
    }

    // MARK: Helpers

    /// Baseline commits carry a fixed identity and date, so the same HEAD, staged state and
    /// files always give the same commits, and an unchanged repeat sends nothing new.
    public static let identity = [
        "GIT_AUTHOR_NAME": "Pre", "GIT_AUTHOR_EMAIL": "pre@localhost",
        "GIT_COMMITTER_NAME": "Pre", "GIT_COMMITTER_EMAIL": "pre@localhost",
        "GIT_AUTHOR_DATE": "@1000000000 +0000", "GIT_COMMITTER_DATE": "@1000000000 +0000"
    ]

    private static func writeTree(_ checkout: String, env: [String: String], git: GitRunner) async throws -> String {
        do {
            return try await git.text(["write-tree"], in: checkout, environment: env)
        } catch {
            if let unmerged = try? await git.text(["ls-files", "--unmerged", "-z"], in: checkout, environment: env), !unmerged.isEmpty {
                throw GitBaselineError.refused("Some files have unresolved conflicts. Resolve them first.")
            }
            throw error
        }
    }

    /// Put `.pre/` back to HEAD's version (or nothing) in the index copy.
    private static func resetPrivate(_ checkout: String, head: CommitID?, env: [String: String], git: GitRunner) async throws {
        _ = try await git.data(["rm", "--cached", "-r", "-q", "--ignore-unmatch", "--", ".pre"], in: checkout, environment: env)
        guard let head else { return }
        let entries = try await git.data(["ls-tree", "-r", "-z", "--full-tree", head.value, "--", ".pre"], in: checkout)
        if !entries.isEmpty {
            _ = try await git.data(["update-index", "-z", "--index-info"], in: checkout, environment: env, stdin: entries)
        }
    }

    /// Run `body` with `GIT_INDEX_FILE` set to a private copy of the checkout's index.
    private static func withIndexCopy<T: Sendable>(of checkout: String, git: GitRunner,
                                                   _ body: @Sendable ([String: String]) async throws -> T) async throws -> T {
        let live = try await git.text(["rev-parse", "--path-format=absolute", "--git-path", "index"], in: checkout)
        return try await withScratch { scratch in
            let copy = scratch + "/index"
            if FileManager.default.fileExists(atPath: live) {
                let modified = try FileManager.default.attributesOfItem(atPath: live)[.modificationDate] as? Date
                try FileManager.default.copyItem(atPath: live, toPath: copy)
                // Git rereads files written in the index's own second. A newer copy (Linux doesn't
                // keep the date) would hide a same-size edit made then.
                if let modified {
                    let second = Date(timeIntervalSince1970: modified.timeIntervalSince1970.rounded(.down))
                    try FileManager.default.setAttributes([.modificationDate: second], ofItemAtPath: copy)
                }
            }
            return try await body(["GIT_INDEX_FILE": copy])
        }
    }

    /// A new private folder, removed afterwards.
    private static func withScratch<T: Sendable>(_ body: @Sendable (String) async throws -> T) async throws -> T {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("pre-git-\(UUID().uuidString)").path
        guard mkdir(path, 0o700) == 0 else { throw GitBaselineError.refused("Couldn’t make a temporary folder at \(path).") }
        defer { try? FileManager.default.removeItem(atPath: path) }
        return try await body(path)
    }
}
