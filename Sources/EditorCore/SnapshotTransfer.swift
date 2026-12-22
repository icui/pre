import Darwin
import Foundation

/// The Mac side of bringing a host run's result back and applying it (sending is
/// `GitTransfer`). Results arrive as objects under private `refs/pre/results/` refs; the live
/// index, HEAD, branches and remotes are left alone. Still step 38's narrow review path until
/// steps 29 and 36 replace it.
public enum SnapshotTransfer {

    /// The parts of a repository a transfer and apply must not change.
    public struct RepositoryState: Equatable, Sendable {
        public let head: String
        public let branch: String
        /// SHA-256 of the staged entries (`ls-files --stage`), so a stat-only index refresh doesn't count.
        public let index: String
        /// SHA-256 of local branches, tags, remote-tracking branches and remote configuration.
        public let refs: String
    }

    /// One file a result changes, with the blob each side holds (`nil` when absent).
    public struct FileEdit: Equatable, Sendable {
        public let path: String
        public let before: String?
        public let after: String?
        public let executable: Bool
    }

    public enum ApplyCheck: Equatable, Sendable {
        case ready([FileEdit])
        case alreadyApplied
        /// The local revision or files changed since the snapshot. Nothing is written.
        case changedBase([String])
    }

    public typealias Failure = GitSnapshot.Failure

    // MARK: Result

    /// Import a retrieved result's objects and keep it as `refs/pre/results/<run>`.
    public static func importResult(_ result: RunResult, run: ProcessRunID, root: URL) async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "pre-\(UUID().uuidString).bundle")
        defer { try? FileManager.default.removeItem(at: file) }
        try result.bundle.write(to: file)
        _ = try await git(["bundle", "verify", "--quiet", file.path], in: root)
        let tips = try await git(["bundle", "unbundle", file.path], in: root)
        guard tips.split(separator: "\n").contains(where: { $0.hasPrefix(result.result.value + " ") }),
              try await git(["rev-parse", "--verify", result.result.value + "^"], in: root)
                .hasPrefix(result.snapshot.value) else {
            throw Failure.refused("The result doesn't build on the snapshot that was sent.")
        }
        _ = try await git(["update-ref", resultRef(run), result.result.value], in: root)
    }

    public static func patch(_ result: RunResult, root: URL) async throws -> String {
        try await git(["diff", "--no-ext-diff", "--no-color", result.snapshot.value, result.result.value], in: root)
    }

    /// Compare the local revision and files with the baseline the run started from.
    public static func check(_ result: RunResult, baseline: GitBaseline, root: URL) async throws -> ApplyCheck {
        var reasons: [String] = []
        let current = try await GitSnapshot.head(root)
        let head = current?.value ?? "no commit"
        let original = baseline.head?.value ?? "no commit"
        let sameHead = current == baseline.head
        if !sameHead { reasons.append("HEAD moved from \(original.prefix(9)) to \(head.prefix(9)).") }
        let edits = try await fileEdits(result, root: root)
        var applied = true
        for edit in edits {
            let current = try await currentBlob(edit.path, root: root)
            if current != edit.after { applied = false }
            if current != edit.before { reasons.append("\(edit.path) changed locally since the snapshot.") }
        }
        if applied && !edits.isEmpty && sameHead { return .alreadyApplied }
        return reasons.isEmpty ? .ready(edits) : .changedBase(reasons)
    }

    /// Recheck, then write the result's version of each file. Refuses without writing anything
    /// unless every file still matches the snapshot.
    public static func apply(_ result: RunResult, baseline: GitBaseline, root: URL) async throws -> [String] {
        guard case .ready(let edits) = try await check(result, baseline: baseline, root: root) else {
            throw Failure.refused("The local revision or files changed. Nothing was applied.")
        }
        var contents: [String: Data] = [:]
        for edit in edits {
            if let blob = edit.after { contents[edit.path] = try await gitData(["cat-file", "blob", blob], in: root) }
        }
        for edit in edits {
            let url = try safeURL(edit.path, root: root)
            if let data = contents[edit.path] {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let temporary = url.deletingLastPathComponent().appending(path: ".pre-apply-\(UUID().uuidString)")
                try data.write(to: temporary)
                var info = stat()
                let mode: mode_t = lstat(url.path, &info) == 0 ? info.st_mode & 0o777 : 0o644
                chmod(temporary.path, edit.executable ? mode | 0o111 : mode & ~0o111)
                guard rename(temporary.path, url.path) == 0 else {
                    let code = errno
                    unlink(temporary.path)
                    throw Failure.refused("Couldn’t write \(edit.path): \(String(cString: strerror(code)))")
                }
            } else {
                try FileManager.default.removeItem(at: url)
            }
        }
        return edits.map(\.path)
    }

    /// Drop the local refs for a rejected result. The files are untouched.
    public static func release(run: ProcessRunID, baseline: GitBaseline, root: URL) async {
        _ = try? await git(["update-ref", "-d", resultRef(run)], in: root)
        await GitTransfer.release(baseline, root: root)
    }

    public static func state(_ root: URL) async throws -> RepositoryState {
        let head = (try? await git(["rev-parse", "--verify", "HEAD"], in: root)) ?? ""
        let branch = (try? await git(["symbolic-ref", "-q", "HEAD"], in: root)) ?? "(detached)"
        let staged = try await gitData(["ls-files", "--stage", "-z"], in: root)
        let refs = try await gitData(["for-each-ref", "--format=%(refname) %(objectname)",
                                      "refs/heads", "refs/tags", "refs/remotes"], in: root)
        let remotes = (try? await gitData(["config", "--get-regexp", "^(remote|branch)\\."], in: root)) ?? Data()
        return RepositoryState(head: head.trimmingCharacters(in: .newlines), branch: branch.trimmingCharacters(in: .newlines),
                               index: digest(staged), refs: digest(refs + remotes))
    }

    public static func resultRef(_ run: ProcessRunID) -> String { "refs/pre/results/\(run)" }

    // MARK: Helpers

    private static func fileEdits(_ result: RunResult, root: URL) async throws -> [FileEdit] {
        let raw = try await gitData(["diff-tree", "-r", "-z", "--no-renames", "--raw",
                                     result.snapshot.value, result.result.value], in: root)
        let fields = raw.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        let zero = String(repeating: "0", count: result.snapshot.value.count)
        var edits: [FileEdit] = []
        var index = 0
        while index + 1 < fields.count, fields[index].hasPrefix(":") {
            // :<old mode> <new mode> <old blob> <new blob> <status>
            let parts = fields[index].dropFirst().split(separator: " ")
            guard parts.count == 5 else { throw Failure.git("unreadable diff-tree output") }
            guard parts[1] != "120000", parts[1] != "160000", parts[0] != "120000", parts[0] != "160000" else {
                throw Failure.refused("\(fields[index + 1]) is a link or submodule, which this early path can’t apply.")
            }
            edits.append(FileEdit(path: fields[index + 1],
                                  before: parts[2] == zero ? nil : String(parts[2]),
                                  after: parts[3] == zero ? nil : String(parts[3]),
                                  executable: parts[1] == "100755"))
            index += 2
        }
        return edits
    }

    /// The blob Git would store for the file now, or `nil` when it's missing.
    private static func currentBlob(_ path: String, root: URL) async throws -> String? {
        let url = try safeURL(path, root: root)
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        guard info.st_mode & S_IFMT == S_IFREG else { return "not a regular file" }
        return try await git(["hash-object", "--", path], in: root).trimmingCharacters(in: .newlines)
    }

    /// A path inside `root` whose existing parent folders are real folders, not links.
    private static func safeURL(_ path: String, root: URL) throws -> URL {
        let relative = try RelativePath(path)
        guard !relative.value.split(separator: "/").contains(where: { $0 == ".git" || $0 == ".pre" }) else {
            throw Failure.refused("\(path) is private repository or Pre data.")
        }
        var url = root
        for component in relative.value.split(separator: "/").dropLast() {
            url = url.appending(path: String(component))
            var info = stat()
            if lstat(url.path, &info) == 0, info.st_mode & S_IFMT != S_IFDIR {
                throw Failure.refused("\(path) is inside a link or file, not a folder.")
            }
        }
        return root.appending(path: relative.value)
    }

    private static func digest(_ data: Data) -> String { GitSnapshot.digest(data) }

    private static func git(_ args: [String], in root: URL) async throws -> String {
        try await GitSnapshot.git(args, in: root)
    }

    private static func gitData(_ args: [String], in root: URL) async throws -> Data {
        try await GitSnapshot.gitData(args, in: root)
    }
}
