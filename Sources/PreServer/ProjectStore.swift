#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreExecution

/// Per-user, per-workspace Git storage on the host: a private bare repository holding the
/// snapshots clients send and the results runs leave, and one isolated checkout per worktree.
///
///     <home>/.pre/server/projects/<workspace>/repo.git      refs/pre/snapshots/<commit>, refs/pre/results/<run>
///     <home>/.pre/server/projects/<workspace>/checkouts/<worktree>
///     <home>/.pre/server/projects/<workspace>/incoming/<transfer>.bundle
///
/// Paths come from the account's home and server-generated identities only. Clients name
/// commits and transfers, never folders.
@MainActor
final class ProjectStore {
    let home: String
    let uid: uid_t
    /// Largest accepted bundle, so a client can't fill the disk through one transfer.
    static let maxTransfer = 2 * 1024 * 1024 * 1024

    init(home: String, uid: uid_t) {
        self.home = home
        self.uid = uid
    }

    private func directory(_ workspace: Identity<Workspace>, _ more: String...) throws -> String {
        let components = [".pre", "server", "projects", workspace.value.uuidString] + more
        try RuntimeDirectory.ensurePrivate(base: home, components: components, uid: uid, verifyBase: true)
        return ([home] + components).joined(separator: "/")
    }

    func repository(_ workspace: Identity<Workspace>) throws -> String {
        try directory(workspace) + "/repo.git"
    }

    private func incoming(_ workspace: Identity<Workspace>, _ transfer: UUID) throws -> String {
        try directory(workspace, "incoming") + "/" + transfer.uuidString + ".bundle"
    }

    func checkoutPath(_ worktree: Worktree) throws -> String {
        try directory(worktree.workspace, "checkouts") + "/" + worktree.id.value.uuidString
    }

    // MARK: Transfer

    func haves(_ workspace: Identity<Workspace>) async throws -> [CommitID] {
        let repo = try repository(workspace)
        guard FileManager.default.fileExists(atPath: repo) else { return [] }
        let output = try await git(["for-each-ref", "--format=%(objectname)", "refs/pre/"], gitDir: repo)
        return Array(Set(try output.split(separator: "\n").map { try CommitID(String($0)) }))
    }

    func append(_ chunk: Data, to transfer: UUID, in workspace: Identity<Workspace>) throws {
        guard chunk.count <= ServerProtocol.maxChunk else { throw ServerFailure.invalidRequest(message: "chunk too large") }
        let path = try incoming(workspace, transfer)
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RuntimeDirectoryError.system("open \(path)", errno: errno) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == uid,
              Int(info.st_size) + chunk.count <= Self.maxTransfer else {
            unlink(path)
            throw ServerFailure.invalidRequest(message: "transfer refused")
        }
        guard UnixSocket.writeAll(fd, chunk) else { throw RuntimeDirectoryError.system("write \(path)", errno: errno) }
    }

    /// Verify the bundle against what the repository already has, import its objects and keep
    /// `snapshot` under a private ref. The bundle file is removed either way.
    func importSnapshot(_ transfer: UUID, snapshot: CommitID, in workspace: Identity<Workspace>) async throws {
        let path = try incoming(workspace, transfer)
        defer { unlink(path) }
        guard FileManager.default.fileExists(atPath: path) else { throw ServerFailure.invalidRequest(message: "unknown transfer") }
        let repo = try repository(workspace)
        if !FileManager.default.fileExists(atPath: repo) {
            _ = try await git(["init", "--bare", "--quiet", repo], gitDir: nil)
        }
        _ = try await git(["bundle", "verify", "--quiet", path], gitDir: repo)
        let listed = try await git(["bundle", "unbundle", path], gitDir: repo)
        let tips = listed.split(separator: "\n").compactMap { $0.split(separator: " ").first.map(String.init) }
        guard tips.contains(snapshot.value) else { throw ServerFailure.git(message: "the bundle doesn't contain \(snapshot)") }
        guard try await git(["cat-file", "-t", snapshot.value], gitDir: repo).hasPrefix("commit") else {
            throw ServerFailure.git(message: "\(snapshot) is not a commit")
        }
        _ = try await git(["update-ref", "refs/pre/snapshots/\(snapshot)", snapshot.value], gitDir: repo)
    }

    // MARK: Checkouts and results

    /// A new detached checkout of an imported snapshot. An existing checkout is never reused or reset.
    func prepare(_ worktree: Worktree, snapshot: CommitID) async throws -> String {
        let repo = try repository(worktree.workspace)
        let path = try checkoutPath(worktree)
        var info = stat()
        guard lstat(path, &info) != 0 else { throw ServerFailure.worktreeInUse }
        _ = try await git(["rev-parse", "--verify", "--quiet", "refs/pre/snapshots/\(snapshot)^{commit}"], gitDir: repo)
        _ = try await git(["worktree", "add", "--quiet", "--detach", path, snapshot.value], gitDir: repo)
        return path
    }

    /// Record the checkout's files, including new and deleted ones but not ignored ones, as a
    /// commit on top of the snapshot.
    func capture(checkout: String, snapshot: CommitID, run: ProcessRunID, in workspace: Identity<Workspace>) async throws -> CommitID {
        let repo = try repository(workspace)
        _ = try await git(["add", "--all"], workTree: checkout)
        let tree = try await git(["write-tree"], workTree: checkout).trimmingCharacters(in: .whitespacesAndNewlines)
        let commit = try CommitID(try await git(["commit-tree", tree, "-p", snapshot.value, "-m", "Pre result \(run)"],
                                                workTree: checkout))
        _ = try await git(["update-ref", "refs/pre/results/\(run)", commit.value], gitDir: repo)
        return commit
    }

    func bundle(result: CommitID, run: ProcessRunID, snapshot: CommitID, in workspace: Identity<Workspace>) async throws -> Data {
        let repo = try repository(workspace)
        let path = try incoming(workspace, UUID())
        defer { unlink(path) }
        _ = try await git(["bundle", "create", "--quiet", path, "refs/pre/results/\(run)", "^" + snapshot.value], gitDir: repo)
        return try Data(contentsOf: URL(fileURLWithPath: path))
    }

    // MARK: Git

    private static let environment = [
        "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C", "GIT_OPTIONAL_LOCKS": "0",
        "GIT_AUTHOR_NAME": "Pre Server", "GIT_AUTHOR_EMAIL": "pre-server@localhost",
        "GIT_COMMITTER_NAME": "Pre Server", "GIT_COMMITTER_EMAIL": "pre-server@localhost"
    ]

    private func git(_ args: [String], gitDir: String?) async throws -> String {
        try await run(args, gitDir: gitDir, workTree: nil)
    }

    private func git(_ args: [String], workTree: String) async throws -> String {
        try await run(args, gitDir: nil, workTree: workTree)
    }

    private func run(_ args: [String], gitDir: String?, workTree: String?) async throws -> String {
        #if os(macOS)
        // Hooks never run: the repository and checkouts hold client content.
        var prefix = ["-c", "core.hooksPath=/dev/null", "--literal-pathspecs", "--no-pager"]
        if let gitDir { prefix += ["--git-dir", gitDir] }
        let request = ProcessRequest(executable: "git", arguments: prefix + args,
                                     workingDirectory: URL(fileURLWithPath: workTree ?? home, isDirectory: true),
                                     environmentAdditions: Self.environment)
        let output = await ProcessRunner.shared.run(request, timeout: 300)
        guard output.outcome.isSuccess else {
            let message = output.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ServerFailure.git(message: "git \(args.first ?? ""): " + (message.isEmpty ? "\(output.outcome)" : message))
        }
        return output.stdoutText
        #else
        throw ServerFailure.unsupported(kind: .task)
        #endif
    }
}
