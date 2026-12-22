import CryptoKit
import Foundation

/// The Mac's side of capturing a working version of a repository without touching the live
/// index, HEAD, branches or the person's unsaved buffers. The capture, rebuild and verification
/// themselves are `GitBaselines`, shared with Pre Server; this runs them with the Mac's Git.
/// Used by local worktree runs (step 37) and host transfers (`GitTransfer`, step 31).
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

    /// The Mac's Git for `GitBaselines`.
    public static let runner = GitRunner { directory, arguments, environment, stdin in
        try await gitData(arguments, in: URL(fileURLWithPath: directory, isDirectory: true), environment: environment, stdin: stdin)
    }

    /// HEAD's commit, or nil before the first commit. Throws when `root` isn't in a repository.
    public static func head(_ root: URL) async throws -> CommitID? {
        do {
            _ = try await git(["rev-parse", "--git-dir"], in: root)
        } catch {
            throw Failure.refused("\(root.lastPathComponent) isn’t a Git repository.")
        }
        guard let head = try? await git(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: root) else { return nil }
        return try CommitID(head)
    }

    /// The branch HEAD names, even before its first commit, or nil when detached.
    public static func branch(_ root: URL) async -> String? {
        guard let ref = try? await git(["symbolic-ref", "--quiet", "HEAD"], in: root).trimmingCharacters(in: .newlines),
              ref.hasPrefix("refs/heads/") else { return nil }
        return String(ref.dropFirst("refs/heads/".count))
    }

    /// HEAD's commit, or the empty tree before the first commit, for diffs against it.
    static func headOrEmptyTree(_ head: CommitID?, root: URL) async throws -> String {
        if let head { return head.value }
        return try await git(["hash-object", "-t", "tree", "--stdin"], in: root, stdin: Data()).trimmingCharacters(in: .newlines)
    }

    /// Staged, unstaged and untracked (not ignored) paths. `.pre/` is never part of a snapshot.
    public static func inputs(root: URL, drafts: [String] = []) async throws -> Inputs {
        let base = try await headOrEmptyTree(try await head(root), root: root)
        func list(_ args: [String]) async throws -> [String] {
            try await git(args, in: root).split(separator: "\0").map(String.init).filter { !isPrivate($0) }
        }
        return Inputs(staged: try await list(["diff", "--cached", "--name-only", "-z", "--no-renames", base]),
                      unstaged: try await list(["diff", "--name-only", "-z", "--no-renames"]),
                      untracked: try await list(["ls-files", "--others", "--exclude-standard", "-z"]),
                      drafts: drafts.filter { !isPrivate($0) })
    }

    /// The drafts a snapshot can hold: unsaved edits to tracked files or to untracked files Git
    /// doesn't ignore. Ignored files are never sent, unsaved or not.
    public static func sendableDrafts(_ paths: [String], root: URL) async -> [String] {
        let candidates = paths.filter { !isPrivate($0) }
        guard !candidates.isEmpty else { return [] }
        // Untracked files Git ignores, among these. (`check-ignore` refuses `--literal-pathspecs`.)
        let ignored = (try? await git(["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--"] + candidates, in: root))
            .map { Set($0.split(separator: "\0").map(String.init)) } ?? []
        return candidates.filter { !ignored.contains($0) }
    }

    /// `.pre/` and anything in it, which no snapshot includes.
    public static func isPrivate(_ path: String) -> Bool {
        GitBaselines.isPrivate(path)
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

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
