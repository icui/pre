import Foundation
import Testing
@testable import EditorCore

/// Fetch, pull and push against a local bare remote shared by two clones.
@Suite struct GitRemoteTests {
    private func git(_ args: [String], in dir: URL) async -> ProcessOutput {
        let request = ProcessRequest(executable: "/usr/bin/git", arguments: ["--literal-pathspecs"] + args,
                                     workingDirectory: dir,
                                     environmentAdditions: ["GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C", "GIT_EDITOR": "true",
                                                            "GIT_CONFIG_GLOBAL": "/dev/null",
                                                            "GIT_SSH_COMMAND": GitRemote.sshCommand(configured: nil),
                                                            "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
                                                            "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"])
        return await ProcessRunner.shared.startBuffered(request).wait()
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
        let publish = try #require(GitRemote.pushArguments(status: await status(a), remotes: await remotes(a)))
        #expect(publish == ["push", "--set-upstream", "origin", "HEAD"])
        let pushed = await git(publish, in: a)
        #expect(pushed.outcome.isSuccess, "\(pushed.stderrText)")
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
        #expect(await git(try #require(GitRemote.pushArguments(status: await status(b), remotes: await remotes(b))), in: b).outcome.isSuccess)
        #expect(await status(b).ahead == 0)

        // Fetch shows the new commit as behind; pull fast-forwards to it.
        #expect(await git(GitRemote.fetchArguments, in: a).outcome.isSuccess)
        #expect(await status(a).behind == 1)
        #expect(await git(GitRemote.pullArguments(reconcileConfigured: false), in: a).outcome.isSuccess)
        #expect(await status(a).behind == 0)
        #expect(try String(contentsOf: a.appending(path: "f.txt"), encoding: .utf8) == "base\nfrom b\n")
    }

    @Test func rejectedPushThenConflictingPullConcludesWithAMergeCommit() async throws {
        let (root, a, b) = try await makeRemote()
        defer { try? FileManager.default.removeItem(at: root) }

        try await commitFile("from b\n", "f.txt", "b edit", in: b)
        #expect(await git(["push", "-q"], in: b).outcome.isSuccess)
        try await commitFile("from a\n", "f.txt", "a edit", in: a)

        let rejected = await git(try #require(GitRemote.pushArguments(status: await status(a), remotes: await remotes(a))), in: a)
        #expect(!rejected.outcome.isSuccess)
        #expect(GitRemote.rejectedAsBehind(rejected.stderrText), "\(rejected.stderrText)")

        // Without pull.rebase or pull.ff set, Pre's pull merges, and the conflict stops it.
        #expect(await git(GitRemote.pullConfigArguments, in: a).stdoutText.isEmpty)
        let pull = await git(GitRemote.pullArguments(reconcileConfigured: false), in: a)
        #expect(!pull.outcome.isSuccess)
        #expect(pull.stdoutText.contains("CONFLICT"), "\(pull.stdoutText)")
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
        let commit = await git(plan.request.arguments.dropLast(2) + ["-m", message], in: a)
        #expect(commit.outcome.isSuccess, "\(commit.stderrText)")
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
        #expect(!(await git(GitRemote.pullArguments(reconcileConfigured: true), in: a).outcome.isSuccess))
        #expect(await operation(a) == .rebase)
        let blocked = GitCommit.plan(message: "x", status: await status(a), options: CommitOptions(), head: nil, operation: .rebase)
        #expect(blocked.blocker != nil)
        #expect(await git(GitOperation.rebase.abortArguments, in: a).outcome.isSuccess)
        #expect(await operation(a) == nil)
        #expect(await status(a).ahead == 1)
        #expect(await status(a).behind == 1)

        // Force push with lease replaces b's commit with a's.
        let force = try #require(GitRemote.pushArguments(status: await status(a), remotes: await remotes(a), force: true))
        #expect(force == ["push", "--force-with-lease"])
        #expect(await git(force, in: a).outcome.isSuccess)
        #expect(await git(["fetch", "-q"], in: b).outcome.isSuccess)
        #expect(await status(b).behind == 1)
        #expect(await status(b).ahead == 1)
    }

    @Test func unreachableRemoteFailsWithGitsMessage() async throws {
        let (root, a, _) = try await makeRemote()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = await git(["remote", "set-url", "origin", root.appending(path: "gone.git").path], in: a)
        try await commitFile("x\n", "f.txt", "x", in: a)
        for args in [GitRemote.fetchArguments, ["push"]] {
            let output = await git(args, in: a)
            #expect(!output.outcome.isSuccess)
            #expect(output.stderrText.contains("does not appear to be a git repository"), "\(output.stderrText)")
        }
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
