import CryptoKit
import Foundation

/// A working version of a repository captured as a Git tree without touching the live index,
/// HEAD, branches or the person's unsaved buffers. Shared by the localhost transfer proof
/// (step 38), local worktree runs (step 37) and the production transfer (step 31).
public enum GitSnapshot {
    /// What a snapshot holds beyond HEAD, by repository-relative path.
    public struct Inputs: Codable, Equatable, Hashable, Sendable {
        public var staged: [String]
        public var unstaged: [String]
        public var untracked: [String]
        /// Unsaved editor text the person approved for this snapshot.
        public var drafts: [String]

        public init(staged: [String] = [], unstaged: [String] = [], untracked: [String] = [], drafts: [String] = []) {
            self.staged = staged
            self.unstaged = unstaged
            self.untracked = untracked
            self.drafts = drafts
        }

        public var isEmpty: Bool { staged.isEmpty && unstaged.isEmpty && untracked.isEmpty && drafts.isEmpty }

        /// "2 staged, 1 unstaged, 1 unsaved" or "No local changes".
        public var summary: String {
            let parts = [(staged.count, "staged"), (unstaged.count, "unstaged"), (untracked.count, "untracked"), (drafts.count, "unsaved")]
                .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
            return parts.isEmpty ? "No local changes" : parts.joined(separator: ", ")
        }
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case git(String)
        case refused(String)

        public var errorDescription: String? {
            switch self {
            case .git(let message), .refused(let message): message
            }
        }
    }

    public static func head(_ root: URL) async throws -> CommitID {
        do {
            return try CommitID(try await git(["rev-parse", "--verify", "HEAD^{commit}"], in: root))
        } catch is Failure {
            throw Failure.refused("\(root.lastPathComponent) has no commits yet, so it can’t be copied into a worktree.")
        }
    }

    /// Staged, unstaged and untracked (not ignored) paths. `.pre/` is never part of a snapshot.
    public static func inputs(root: URL, drafts: [String] = []) async throws -> Inputs {
        func list(_ args: [String]) async throws -> [String] {
            try await git(args, in: root).split(separator: "\0").map(String.init).filter { !isPrivate($0) }
        }
        return Inputs(staged: try await list(["diff", "--cached", "--name-only", "-z", "--no-renames", "HEAD"]),
                      unstaged: try await list(["diff", "--name-only", "-z", "--no-renames"]),
                      untracked: try await list(["ls-files", "--others", "--exclude-standard", "-z"]),
                      drafts: drafts.filter { !isPrivate($0) })
    }

    /// The working files as a tree, built in a copy of the live index: staged and unstaged
    /// tracked files, untracked files when asked, then `drafts` (repository-relative path to the
    /// unsaved bytes) on top. `.pre/` is left out. The live index's stat cache spares rehashing
    /// unchanged files; the live index itself isn't touched.
    public static func workingTree(root: URL, includeUntracked: Bool, drafts: [String: Data] = [:]) async throws -> String {
        let live = URL(fileURLWithPath: try await git(["rev-parse", "--path-format=absolute", "--git-path", "index"], in: root)
            .trimmingCharacters(in: .newlines))
        let temporary = FileManager.default.temporaryDirectory.appending(path: "pre-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        if FileManager.default.fileExists(atPath: live.path) {
            try FileManager.default.copyItem(at: live, to: temporary)
        }
        let env = ["GIT_INDEX_FILE": temporary.path]
        _ = try await git(["add", includeUntracked ? "--all" : "--update", "--", "."], in: root, environment: env)
        _ = try await git(["rm", "--cached", "-r", "-q", "--ignore-unmatch", "--", ".pre"], in: root, environment: env)
        for (path, data) in drafts.sorted(by: { $0.key < $1.key }) where !isPrivate(path) {
            let relative = try RelativePath(path).value
            let blob = try await git(["hash-object", "-w", "--stdin", "--path=\(relative)"], in: root, stdin: data)
                .trimmingCharacters(in: .newlines)
            let staged = try await git(["ls-files", "--stage", "--", relative], in: root, environment: env)
            let mode = staged.hasPrefix("100755") ? "100755" : "100644"
            _ = try await git(["update-index", "--add", "--cacheinfo", "\(mode),\(blob),\(relative)"], in: root, environment: env)
        }
        return try await git(["write-tree"], in: root, environment: env).trimmingCharacters(in: .newlines)
    }

    /// A commit of `tree` on `parent`, made without hooks or the person's identity.
    public static func commit(tree: String, parent: CommitID, message: String, root: URL) async throws -> CommitID {
        try CommitID(try await git(["commit-tree", tree, "-p", parent.value, "-m", message], in: root, environment: identity))
    }

    /// Paths that differ between two trees or commits.
    public static func changedPaths(from: String, to: String, root: URL) async throws -> [String] {
        try await git(["diff-tree", "-r", "-z", "--no-renames", "--name-only", from, to], in: root)
            .split(separator: "\0").map(String.init)
    }

    /// `.pre/` and anything in it, which no snapshot includes.
    public static func isPrivate(_ path: String) -> Bool {
        path == ".pre" || path.hasPrefix(".pre/")
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static let identity = [
        "GIT_AUTHOR_NAME": "Pre", "GIT_AUTHOR_EMAIL": "pre@localhost",
        "GIT_COMMITTER_NAME": "Pre", "GIT_COMMITTER_EMAIL": "pre@localhost"
    ]

    static func git(_ args: [String], in root: URL, environment: [String: String] = [:], stdin: Data? = nil) async throws -> String {
        String(decoding: try await gitData(args, in: root, environment: environment, stdin: stdin), as: UTF8.self)
    }

    /// Git with hooks off, so no repository script runs while Pre prepares a copy.
    static func gitData(_ args: [String], in root: URL, environment: [String: String] = [:], stdin: Data? = nil) async throws -> Data {
        var request = ProcessRequest(executable: "git", arguments: ["-c", "core.hooksPath=/dev/null"] + GitRead.arguments(args),
                                     workingDirectory: root,
                                     environmentAdditions: GitRead.environment.merging(environment) { $1 })
        request.stdin = stdin
        let output = await ProcessRunner.shared.run(request, timeout: 300)
        guard output.outcome.isSuccess else {
            let message = output.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure.git("git \(args.first ?? ""): " + (message.isEmpty ? "\(output.outcome)" : message))
        }
        return output.stdout
    }
}
