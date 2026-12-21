import Foundation
import Testing
@testable import EditorCore

/// Fetch, pull and push through `HostGitService` against a local bare remote shared by two clones.
@Suite struct GitRemoteTests {
    private static let environment = ["GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C", "GIT_EDITOR": "true",
                                      "GIT_CONFIG_GLOBAL": "/dev/null",
                                      "GIT_SSH_COMMAND": GitRemote.sshCommand(configured: nil),
                                      "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
                                      "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"]

    private func git(_ args: [String], in dir: URL) async -> ProcessOutput {
        let request = ProcessRequest(executable: "/usr/bin/git", arguments: ["--literal-pathspecs"] + args,
                                     workingDirectory: dir, environmentAdditions: Self.environment)
        return await ProcessRunner.shared.startBuffered(request).wait()
    }

    /// The service on `dir`. A command whose arguments start with `interrupt` (after the global
    /// options) runs, then reports a failure, like a reply lost after Git finished.
    private func service(_ dir: URL, interrupt: String? = nil) -> HostGitService {
        HostGitService(root: dir) { args, stdin, environment in
            let request = ProcessRequest(executable: "/usr/bin/git", arguments: args, workingDirectory: dir,
                                         environmentAdditions: Self.environment.merging(environment) { $1 }, stdin: stdin)
            let output = await ProcessRunner.shared.startBuffered(request).wait()
            guard let interrupt, args.dropFirst(2).first == interrupt else { return output }
            return ProcessOutput(runID: output.runID, stdout: Data(), stderr: Data("fatal: the remote end hung up unexpectedly\n".utf8),
                                 outcome: .exited(128))
        }
    }

    /// Git's message from a service call, or nil when it succeeded.
    private func failure(_ body: () async throws -> Void) async -> GitServiceError? {
        do { try await body(); return nil } catch { return error as? GitServiceError ?? .failed("\(error)") }
    }

    private func status(_ dir: URL) async -> GitStatus {
        GitStatus(porcelain: await git(["status", "--porcelain=v2", "-z", "--branch", "-uall"], in: dir).stdout)
    }

    private func remotes(_ dir: URL) async -> [String] {
        GitRemote.remotes(await git(["remote"], in: dir).stdoutText)
    }

    private func operation(_ dir: URL) async -> GitOperation? {
        let paths = await git(GitOperation.probeArguments, in: dir).stdoutText.split(separator: "\n").map(String.init)
        return GitOperation.inProgress(paths: paths) { FileManager.default.fileExists(atPath: dir.appending(path: $0).path) }
    }

    private func commitFile(_ text: String, _ name: String, _ message: String, in dir: URL) async throws {
        try text.write(to: dir.appending(path: name), atomically: true, encoding: .utf8)
        #expect(await git(["add", "--", name], in: dir).outcome.isSuccess)
        #expect(await git(["commit", "-q", "-m", message], in: dir).outcome.isSuccess)
    }

    /// A bare remote and two clones of it: `a` has pushed one commit on `main`, `b` cloned it.
    private func makeRemote() async throws -> (root: URL, a: URL, b: URL) {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "pre git remote \(UUID().uuidString)", directoryHint: .isDirectory)
        let bare = root.appending(path: "remote.git"), a = root.appending(path: "clone a"), b = root.appending(path: "clone b")
        for dir in [bare, a] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        _ = await git(["init", "-q", "--bare", "-b", "main"], in: bare)
        _ = await git(["init", "-q", "-b", "main"], in: a)
        _ = await git(["remote", "add", "origin", bare.path], in: a)
        try await commitFile("base\n", "f.txt", "base", in: a)

        // No upstream yet: Push publishes the branch to origin and starts tracking it.
        #expect(await status(a).upstream == "")
        #expect(GitRemote.pushArguments(status: await status(a), remotes: await remotes(a)) == ["push", "--set-upstream", "origin", "HEAD"])
        #expect(await failure { try await service(a).push(force: false) } == nil)
        #expect(await status(a).upstream == "origin/main")
        #expect(await status(a).ahead == 0)

        _ = await git(["clone", "-q", bare.path, b.path], in: root)
        return (root, a, b)
    }

    @Test func pushesAndPullsACommitFromAnotherClone() async throws {
        let (root, a, b) = try await makeRemote()
        defer { try? FileManager.default.removeItem(at: root) }

        try await commitFile("base\nfrom b\n", "f.txt", "from b", in: b)
        #expect(await status(b).ahead == 1)
        #expect(await failure { try await service(b).push(force: false) } == nil)
        #expect(await status(b).ahead == 0)

        // Fetch shows the new commit as behind; pull fast-forwards to it.
        #expect(await failure { try await service(a).fetch() } == nil)
        #expect(await status(a).behind == 1)
        #expect(await failure { try await service(a).pull() } == nil)
        #expect(await status(a).behind == 0)
        #expect(try String(contentsOf: a.appending(path: "f.txt"), encoding: .utf8) == "base\nfrom b\n")
    }

    @Test func rejectedPushThenConflictingPullConcludesWithAMergeCommit() async throws {
        let (root, a, b) = try await makeRemote()
        defer { try? FileManager.default.removeItem(at: root) }

        try await commitFile("from b\n", "f.txt", "b edit", in: b)
        #expect(await git(["push", "-q"], in: b).outcome.isSuccess)
        try await commitFile("from a\n", "f.txt", "a edit", in: a)

        let rejected = await failure { try await service(a).push(force: false) }
        guard case .pushRejected = rejected else { Issue.record("expected pushRejected, got \(String(describing: rejected))"); return }

        // Without pull.rebase or pull.ff set, Pre's pull merges, and the conflict stops it.
        #expect(await git(GitRemote.pullConfigArguments, in: a).stdoutText.isEmpty)
        let pull = await failure { try await service(a).pull() }
        #expect(pull?.message.contains("CONFLICT") == true, "\(String(describing: pull))")
        #expect(await operation(a) == .merge)
        let conflicted = await status(a)
        #expect(conflicted.changes.contains { $0.path == "f.txt" && $0.conflicted })
        let message = GitOperation.mergeMessage(try String(contentsOf: a.appending(path: ".git/MERGE_MSG"), encoding: .utf8))
        #expect(message.hasPrefix("Merge branch 'main' of "))
        #expect(!message.contains("#"))

        // Resolving to our side leaves nothing new staged; the commit still concludes the merge.
        _ = await git(["checkout", "--ours", "--", "f.txt"], in: a)
        _ = await git(["add", "--", "f.txt"], in: a)
        let resolved = await status(a)
        let head = CommitHead(shortHash: "x", pushed: false)
        let plan = GitCommit.plan(message: message, status: resolved, options: CommitOptions(), head: head, operation: .merge)
        #expect(plan.blocker == nil)
        #expect(plan.buttonTitle == "Commit Merge")
        #expect(plan.summary == "Concludes the merge")
        #expect(await failure { _ = try await service(a).commit(message, plan.request) } == nil)
        #expect(await operation(a) == nil)
        #expect(await git(["rev-list", "--count", "--merges", "HEAD"], in: a).stdoutText == "1\n")
        #expect(await git(["push", "-q"], in: a).outcome.isSuccess)
    }

    @Test func abortsAConflictedRebaseAndForcePushesAnAmend() async throws {
        let (root, a, b) = try await makeRemote()
        defer { try? FileManager.default.removeItem(at: root) }

        try await commitFile("from b\n", "f.txt", "b edit", in: b)
        #expect(await git(["push", "-q"], in: b).outcome.isSuccess)
        try await commitFile("from a\n", "f.txt", "a edit", in: a)

        // With pull.rebase set, Pre leaves the choice to Git; the rebase stops on the conflict.
        _ = await git(["config", "pull.rebase", "true"], in: a)
        #expect(!(await git(GitRemote.pullConfigArguments, in: a).stdoutText.isEmpty))
        #expect(await failure { try await service(a).pull() } != nil)
        #expect(await operation(a) == .rebase)
        let blocked = GitCommit.plan(message: "x", status: await status(a), options: CommitOptions(), head: nil, operation: .rebase)
        #expect(blocked.blocker != nil)
        let abortError = await failure { try await service(a).abortOperation() }
        #expect(abortError == nil, "\(String(describing: abortError))")
        #expect(await operation(a) == nil)
        #expect(await status(a).ahead == 1)
        #expect(await status(a).behind == 1)

        // Force push with lease replaces b's commit with a's.
        #expect(GitRemote.pushArguments(status: await status(a), remotes: await remotes(a), force: true) == ["push", "--force-with-lease"])
        #expect(await failure { try await service(a).push(force: true) } == nil)
        #expect(await git(["fetch", "-q"], in: b).outcome.isSuccess)
        #expect(await status(b).behind == 1)
        #expect(await status(b).ahead == 1)
    }

    @Test func unreachableRemoteFailsWithGitsMessage() async throws {
        let (root, a, _) = try await makeRemote()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = await git(["remote", "set-url", "origin", root.appending(path: "gone.git").path], in: a)
        try await commitFile("x\n", "f.txt", "x", in: a)
        let git = service(a)
        for error in [await failure { try await git.fetch() }, await failure { try await git.push(force: false) }] {
            #expect(error?.message.contains("does not appear to be a git repository") == true, "\(String(describing: error))")
        }
    }

    @Test func interruptedPushAndCommitAreNotOfferedAgain() async throws {
        let (root, a, b) = try await makeRemote()
        defer { try? FileManager.default.removeItem(at: root) }

        // The push reaches the remote but its reply is lost: the service finds HEAD there.
        try await commitFile("base\nmore\n", "f.txt", "more", in: a)
        #expect(await failure { try await service(a, interrupt: "push").push(force: false) } == nil)
        #expect(await status(a).ahead == 0)

        // Publishing a new branch the same way also sets the upstream the push would have set.
        _ = await git(["switch", "-q", "-c", "topic"], in: b)
        try await commitFile("topic\n", "t.txt", "topic", in: b)
        #expect(await failure { try await service(b, interrupt: "push").push(force: false) } == nil)
        #expect(await status(b).upstream == "origin/topic")

        // A failed push while a teammate's commit is on the remote reports the failure and leaves
        // origin/main where it was, so a later Force Push's lease still protects that commit.
        _ = await git(["switch", "-q", "main"], in: b)
        _ = await git(["pull", "-q", "--ff-only"], in: b)
        try await commitFile("teammate\n", "teammate.txt", "teammate", in: b)
        #expect(await git(["push", "-q", "origin", "main"], in: b).outcome.isSuccess)
        let tracked = await git(["rev-parse", "origin/main"], in: a).stdoutText
        try await commitFile("mine\n", "m.txt", "mine", in: a)
        #expect(await failure { try await service(a, interrupt: "push").push(force: false) } != nil)
        #expect(await git(["rev-parse", "origin/main"], in: a).stdoutText == tracked)

        // A push that really failed still reports Git's message.
        try await commitFile("again\n", "f.txt", "again", in: a)
        _ = await git(["remote", "set-url", "origin", root.appending(path: "gone.git").path], in: a)
        #expect(await failure { try await service(a, interrupt: "push").push(force: false) } != nil)

        // A commit whose reply is lost returns the commit Git made, so the message isn't committed twice.
        try "edit\n".write(to: a.appending(path: "f.txt"), atomically: true, encoding: .utf8)
        _ = await git(["add", "--", "f.txt"], in: a)
        let before = await git(["rev-parse", "HEAD"], in: a).stdoutText
        let made = try await service(a, interrupt: "commit").commit("edit", GitCommitRequest())
        #expect(made + "\n" == (await git(["rev-parse", "HEAD"], in: a).stdoutText))
        #expect(made + "\n" != before)
    }

    @Test func failedPushToAForkIsNotMistakenForTheUpstream() async throws {
        let (root, a, _) = try await makeRemote()
        defer { try? FileManager.default.removeItem(at: root) }
        // main tracks origin/main, which already has HEAD; pushes go to a fork that refuses them.
        _ = await git(["remote", "add", "fork", root.appending(path: "gone fork.git").path], in: a)
        _ = await git(["config", "remote.pushDefault", "fork"], in: a)
        #expect(await status(a).ahead == 0)
        let error = await failure { try await service(a).push(force: false) }
        #expect(error?.message.contains("does not appear to be a git repository") == true, "\(String(describing: error))")
    }

    @Test func choosesWhereToPush() {
        var status = GitStatus(porcelain: Data("# branch.oid abc\0# branch.head work\0".utf8))
        #expect(GitRemote.pushArguments(status: status, remotes: []) == nil)
        #expect(GitRemote.pushArguments(status: status, remotes: ["fork", "origin"]) == ["push", "--set-upstream", "origin", "HEAD"])
        #expect(GitRemote.pushArguments(status: status, remotes: ["fork"]) == ["push", "--set-upstream", "fork", "HEAD"])
        #expect(GitRemote.pushArguments(status: status, remotes: ["fork", "up"]) == nil)
        status = GitStatus(porcelain: Data("# branch.oid abc\0# branch.head work\0# branch.upstream fork/work\0# branch.ab +2 -3\0".utf8))
        #expect(status.upstream == "fork/work")
        #expect(status.ahead == 2)
        #expect(status.behind == 3)
        #expect(GitRemote.pushArguments(status: status, remotes: ["fork"]) == ["push"])
        status.branch = "(detached)"
        #expect(GitRemote.pushArguments(status: status, remotes: ["origin"]) == nil)

        #expect(GitRemote.sshCommand(configured: nil) == "ssh -o BatchMode=yes")
        #expect(GitRemote.sshCommand(configured: "ssh -i ~/.ssh/work\n") == "ssh -i ~/.ssh/work -o BatchMode=yes")
        #expect(GitRemote.remotes("origin\nfork\n") == ["origin", "fork"])
    }
}
