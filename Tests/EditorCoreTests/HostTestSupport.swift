import EditorCore
import Foundation
import PreCore
import PreHostClient
import PreHostUI

extension CommitID {
    static func zero(_ digit: String) -> CommitID { try! CommitID(String(repeating: digit, count: 40)) }
}

/// A small local repository for checks that send commits to a host.
enum TestRepository {
    @discardableResult static func git(_ args: String..., in folder: URL) async throws -> String {
        let output = await ProcessRunner.shared.run(ProcessRequest(
            executable: "/usr/bin/git", arguments: ["-c", "commit.gpgsign=false"] + args, workingDirectory: folder,
            environmentAdditions: ["GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@t"]))
        guard output.outcome.isSuccess else { throw GitSnapshot.Failure.git(output.stderrText) }
        return output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Makes `folder` a repository on `main` with these files committed.
    static func make(at folder: URL, _ files: [String: String]) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await git("init", "--quiet", "--initial-branch=main", in: folder)
        try await commit(files, in: folder)
    }

    /// Writes and commits files on the branch checked out in `folder`.
    static func commit(_ files: [String: String], in folder: URL) async throws {
        for (path, text) in files {
            let url = folder.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try await git("add", "-A", in: folder)
        try await git("commit", "--quiet", "-m", "Edit", in: folder)
    }
}

/// The worktree a run on the branch checked out here gets.
struct TestWorktree {
    let ensured: EnsuredBranchWorktree, worktree: Worktree, project: HostProject
    var path: String { ensured.status.path }
    var branch: String { ensured.status.branch }
}

extension HostConnection {
    /// Sends `repo`'s branch and gets its worktree in `~/<root>/app/<branch>`, as a run would.
    func worktree(for repo: URL, in workspace: Identity<Workspace>, host: UUID = UUID(), root: String = "work") async throws -> TestWorktree {
        let here = try await BranchTransferGit.system.checkout(repo)
        let sent = try await send(commit: here.head) { try await GitTransfer.bundle(commit: here.head, excluding: $0, root: repo) }
        try await setProjectFolder("~/\(root)/app")
        let ensured = try await ensureBranchWorktree(here.branch, at: here.head)
        guard let id = ensured.status.worktree else { throw HostConnectionError.unexpected("ensureBranchWorktree") }
        return TestWorktree(ensured: ensured, worktree: Worktree(id: id, workspace: workspace, host: Identity(host)), project: sent.project)
    }
}

extension HostProject {
    /// Shell that removes everything a live check made for this project on its host. `root` is the folder in the home folder it used.
    func cleanup(root: String) -> String {
        "rm -rf \"$HOME/\(root)\" '\((path as NSString).deletingLastPathComponent)'"
    }
}

/// Hosts reached over one local owner's socket.
@MainActor final class ScratchBackend: HostBackend {
    let line: SocketTransport
    init(_ line: SocketTransport) { self.line = line }
    func open(_ profile: ExecutionHostProfile, workspace: Identity<Workspace>, stopping: OwnerStatus?,
              progress: @escaping (HostConnection.Stage) -> Void) async throws -> HostConnection {
        try await line.open(workspace)
    }
    func reaches(_ profile: ExecutionHostProfile) async throws -> String { "scratch" }
    func knownFingerprints(_ profile: ExecutionHostProfile) async -> [String] { [] }
    func fetchHostKey(_ profile: ExecutionHostProfile) async throws -> HostKeyOffer { .init(lines: "", fingerprints: []) }
    func trust(_ offer: HostKeyOffer) throws {}
    func isTrustedInPre(_ profile: ExecutionHostProfile) async -> Bool { true }
    func forgetTrustedKey(_ profile: ExecutionHostProfile) async throws {}
    let hostKeyHint = ""
}
