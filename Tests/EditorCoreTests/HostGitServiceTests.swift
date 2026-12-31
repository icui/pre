import Foundation
import Testing
@testable import EditorCore

@Suite struct HostGitServiceTests {
    private func git(_ args: [String], in dir: URL, stdin: Data? = nil) async -> ProcessOutput {
        let request = ProcessRequest(executable: "/usr/bin/git", arguments: ["--literal-pathspecs"] + args,
                                     workingDirectory: dir,
                                     environmentAdditions: ["GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C",
                                                            "GIT_CONFIG_GLOBAL": "/dev/null",
                                                            "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
                                                            "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"], stdin: stdin)
        return await ProcessRunner.shared.startBuffered(request).wait()
    }

    private func service(_ dir: URL) -> HostGitService {
        HostGitService(root: dir) { args, stdin, _ in await git(Array(args.dropFirst()), in: dir, stdin: stdin) }
    }

    /// Runs a service write and returns Git's message when it fails.
    private func failure(_ body: () async throws -> Void) async -> String? {
        do { try await body(); return nil } catch { return "\(error)" }
    }

    private func status(_ dir: URL) async -> [String: String] {
        let output = await git(["status", "--porcelain=v2", "-z", "-uall"], in: dir)
        let status = GitStatus(porcelain: output.stdout)
        return Dictionary(uniqueKeysWithValues: status.changes.map { ($0.path, String([$0.index, $0.worktree])) })
    }

    private func change(_ path: String, in dir: URL) async -> GitChange {
        let output = await git(["status", "--porcelain=v2", "-z", "-uall"], in: dir)
        return GitStatus(porcelain: output.stdout).changes.first { $0.path == path }!
    }

    private func makeRepo() async throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "pre git index \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = await git(["init", "-q"], in: dir)
        return dir
    }

    private func write(_ text: String, _ name: String, in dir: URL) throws {
        try text.write(to: dir.appending(path: name), atomically: true, encoding: .utf8)
    }

    @Test func stagesAndUnstagesBothSidesOfAPartiallyStagedFile() async throws {
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("a\n", "-dual *.txt", in: dir)
        try write("x\n", "old.txt", in: dir)
        _ = await git(["add", "-A"], in: dir)
        _ = await git(["commit", "-qm", "init"], in: dir)

        try write("a\nb\n", "-dual *.txt", in: dir)
        _ = await git(["add", "--", "-dual *.txt"], in: dir)
        try write("a\nb\nc\n", "-dual *.txt", in: dir)
        _ = await git(["mv", "old.txt", "new.txt"], in: dir)
        try write("u\n", "-untracked", in: dir)
        #expect(await status(dir) == ["-dual *.txt": "MM", "new.txt": "R.", "-untracked": ".?"])

        // Unstaging the staged half keeps the worktree edit.
        let repo = service(dir)
        #expect(await failure { try await repo.unstage([await change("-dual *.txt", in: dir)]) } == nil)
        #expect(await status(dir)["-dual *.txt"] == ".M")
        #expect(try String(contentsOf: dir.appending(path: "-dual *.txt"), encoding: .utf8) == "a\nb\nc\n")

        #expect(await failure { try await repo.stage([await change("-dual *.txt", in: dir)]) } == nil)
        #expect(await status(dir)["-dual *.txt"] == "M.")

        // Unstaging a rename restores both paths in the index.
        #expect(await failure { try await repo.unstage([await change("new.txt", in: dir)]) } == nil)
        #expect(await status(dir)["old.txt"] == ".D")
        #expect(await status(dir)["new.txt"] == ".?")

        // Staging a deletion and an untracked file in one command.
        let changes = [await change("old.txt", in: dir), await change("new.txt", in: dir), await change("-untracked", in: dir)]
        #expect(await failure { try await repo.stage(changes) } == nil)
        let staged = await status(dir)
        #expect(staged["new.txt"] == "R." && staged["-untracked"] == "A.")
    }

    @Test func appliesOneHunkInEitherDirectionWithoutChangingWorktreeBytes() async throws {
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        let name = "-two hunks"
        let base = (1...40).map(String.init).joined(separator: "\r\n")
        try write(base, name, in: dir)
        _ = await git(["add", "--", name], in: dir)
        _ = await git(["commit", "-qm", "base"], in: dir)
        let edited = "first" + base + "last"
        try write(edited, name, in: dir)
        let diff = await git(["diff", "--", name], in: dir)
        let partial = try #require(GitHunkPatch(diff.stdout))
        try #require(partial.hunks.count == 2)
        let stage = await git(["apply", "--cached", "-"], in: dir, stdin: partial.patch(for: 1))
        #expect(stage.outcome.isSuccess)
        #expect(await status(dir)[name] == "MM")
        let index = await git(["show", ":" + name], in: dir)
        #expect(index.stdout == Data((base + "last").utf8))
        let cached = await git(["diff", "--cached", "--", name], in: dir)
        let staged = try #require(GitHunkPatch(cached.stdout))
        let undo = await git(["apply", "--cached", "-R", "-"], in: dir, stdin: staged.patch(for: 0))
        #expect(undo.outcome.isSuccess)
        #expect(await status(dir)[name] == ".M")
        #expect(try Data(contentsOf: dir.appending(path: name)) == Data(edited.utf8))
    }

    @Test func unstagesBeforeTheFirstCommit() async throws {
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("a\n", "first.txt", in: dir)
        _ = await git(["add", "--", "first.txt"], in: dir)
        #expect(await status(dir) == ["first.txt": "A."])
        let change = await change("first.txt", in: dir)
        #expect(await failure { try await service(dir).unstage([change]) } == nil)
        #expect(await status(dir) == ["first.txt": ".?"])
    }

    @Test func discardKeepsStagedHalfAndSkipsUntracked() async throws {
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        let name = "-mm *.txt"
        try write("a\n", name, in: dir)
        _ = await git(["add", "--", name], in: dir)
        _ = await git(["commit", "-qm", "init"], in: dir)
        try write("a\nstaged\n", name, in: dir)
        _ = await git(["add", "--", name], in: dir)
        try write("a\nstaged\nunstaged\n", name, in: dir)
        try write("u\n", "-new", in: dir)
        #expect(await status(dir) == [name: "MM", "-new": ".?"])

        let changes = [await change(name, in: dir), await change("-new", in: dir)]
        #expect(GitDiscard.untracked(changes) == ["-new"])
        #expect(await failure { try await service(dir).discard(changes) } == nil)
        #expect(await status(dir) == [name: "M.", "-new": ".?"])
        #expect(try String(contentsOf: dir.appending(path: name), encoding: .utf8) == "a\nstaged\n")
    }

    @Test func refusesWritesOnlyWhenAFilterProgramIsMissing() async throws {
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appending(path: "assets"), withIntermediateDirectories: true)
        try write("*.txt filter=passthrough\n", ".gitattributes", in: dir)
        try write("*.bin filter=missing\n", "assets/.gitattributes", in: dir)
        _ = await git(["config", "filter.passthrough.clean", "cat"], in: dir)
        _ = await git(["add", "--", ".gitattributes"], in: dir)
        try write("a\n", "a.txt", in: dir)
        let repo = service(dir)
        // An installed one-word program (`cat`, read with Git's trailing newline) doesn't block writes.
        #expect(await repo.limitations().isEmpty)
        #expect(await failure { try await repo.stage([await change("a.txt", in: dir)]) } == nil)

        // A filter named only in a tracked nested .gitattributes, with its program missing, does.
        _ = await git(["config", "filter.missing.clean", "pre-no-such-filter-program"], in: dir)
        _ = await git(["add", "--", "assets/.gitattributes"], in: dir)
        try write("raw\n", "assets/x.bin", in: dir)
        #expect(await repo.limitations() == ["Filter program not installed: missing (pre-no-such-filter-program)"])
        let refused = await failure { try await repo.stage([await change("assets/x.bin", in: dir)]) }
        #expect(refused?.contains("pre-no-such-filter-program") == true)
        #expect(await status(dir)["assets/x.bin"] == ".?")

        // Writes that only touch refs or worktree records don't depend on the filter.
        _ = await git(["commit", "-qm", "base"], in: dir)
        _ = await git(["branch", "spare"], in: dir)
        #expect(await failure { try await repo.deleteBranch("spare", force: false) } == nil)
        #expect(await failure { try await repo.pruneWorktrees() } == nil)
    }

    @Test func discardsOneUnstagedHunk() async throws {
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        let name = "two"
        let base = (1...40).map(String.init).joined(separator: "\n") + "\n"
        try write(base, name, in: dir)
        _ = await git(["add", "--", name], in: dir)
        _ = await git(["commit", "-qm", "base"], in: dir)
        try write("first\n" + base + "last\n", name, in: dir)
        let diff = await git(["diff", "--", name], in: dir)
        let hunks = try #require(GitHunkPatch(diff.stdout))
        try #require(hunks.hunks.count == 2)
        #expect(await failure { try await service(dir).discardHunk(hunks.patch(for: 0)) } == nil)
        #expect(try String(contentsOf: dir.appending(path: name), encoding: .utf8) == base + "last\n")
    }

    @Test func discardPromptDescribesWhatIsLost() {
        let mm = GitChange(path: "dir/a.txt", original: nil, index: "M", worktree: "M", conflicted: false)
        let new = GitChange(path: "b.txt", original: nil, index: "?", worktree: "?", conflicted: false)
        let staged = GitChange(path: "c.txt", original: nil, index: "M", worktree: ".", conflicted: false)
        #expect(GitDiscard.prompt(for: [mm])?.message == "Discard changes to “a.txt”?")
        #expect(GitDiscard.prompt(for: [mm])?.information.contains("Staged changes are kept") == true)
        #expect(GitDiscard.prompt(for: [new])?.confirmTitle == "Move to Trash")
        #expect(GitDiscard.prompt(for: [mm, new, staged])?.message == "Discard changes to 2 files?")
        #expect(GitDiscard.prompt(for: [staged]) == nil)
    }

    @Test func commitTakesOnlyStagedChangesAndKeepsTheMessageAsTyped() async throws {
        let dir = try await makeRepo()
        try write("a\n", "staged.txt", in: dir)
        try write("b\n", "unstaged.txt", in: dir)
        _ = await git(["add", "--", "staged.txt", "unstaged.txt"], in: dir)
        _ = await git(["commit", "-q", "-m", "base"], in: dir)
        try write("a2\n", "staged.txt", in: dir)
        try write("b2\n", "unstaged.txt", in: dir)
        _ = await git(["add", "--", "staged.txt"], in: dir)

        let statusOutput = await git(["status", "--porcelain=v2", "-z", "-uall"], in: dir)
        let parsed = GitStatus(porcelain: statusOutput.stdout)
        let message = "-n #12 Fix\n\nBody line\n"
        #expect(GitCommit.blocker(message: message, status: parsed) == nil)
        #expect(GitCommit.blocker(message: " \n ", status: parsed) == "Enter a commit message.")

        #expect(await failure { _ = try await service(dir).commit(message, GitCommitRequest()) } == nil)
        #expect(await status(dir) == ["unstaged.txt": ".M"])
        let files = await git(["show", "--name-only", "--format=", "HEAD"], in: dir)
        #expect(files.stdoutText == "staged.txt\n")
        let body = await git(["log", "-1", "--format=%B"], in: dir)
        #expect(body.stdoutText.trimmingCharacters(in: .newlines) == "-n #12 Fix\n\nBody line")
    }

    @Test func commitIsBlockedWithoutStagedChangesOrWithConflicts() {
        let unstaged = GitStatus(porcelain: Data("1 .M N... 100644 100644 100644 0 0 a.txt\0? b.txt\0".utf8))
        #expect(GitCommit.blocker(message: "x", status: unstaged) == "Stage changes to commit.")
        let conflict = GitStatus(porcelain: Data("u UU N... 100644 100644 100644 100644 0 0 0 c.txt\01 M. N... 100644 100644 100644 0 0 a.txt\0".utf8))
        #expect(GitCommit.blocker(message: "x", status: conflict) == "Resolve conflicts before committing.")
    }

    @Test func firstCommitWorks() async throws {
        let dir = try await makeRepo()
        try write("a\n", "a.txt", in: dir)
        _ = await git(["add", "--", "a.txt"], in: dir)
        #expect(await failure { _ = try await service(dir).commit("Initial", GitCommitRequest()) } == nil)
        #expect(await status(dir).isEmpty)
    }

    @Test func createsListsAndSwitchesBranches() async throws {
        let dir = try await makeRepo()
        try write("a\n", "a.txt", in: dir)
        _ = await git(["add", "--", "a.txt"], in: dir)
        _ = await git(["commit", "-q", "-m", "base"], in: dir)
        _ = await git(["branch", "-M", "main"], in: dir)

        let repo = service(dir)
        #expect(await failure { try await repo.createBranch(" feature/x ") } == nil)
        #expect(await git(["branch", "--show-current"], in: dir).stdoutText == "feature/x\n")
        #expect(GitBranch.names(await git(GitBranch.listArguments, in: dir).stdout) == ["feature/x", "main"])

        // A change that the other branch would overwrite blocks the switch with Git's message.
        try write("on feature\n", "a.txt", in: dir)
        _ = await git(["commit", "-q", "-am", "feature"], in: dir)
        try write("local\n", "a.txt", in: dir)
        #expect(await failure { try await repo.switchBranch("main") }?.contains("would be overwritten") == true)

        _ = await git(["checkout", "--", "a.txt"], in: dir)
        #expect(await failure { try await repo.switchBranch("main") } == nil)
        #expect(await git(["branch", "--show-current"], in: dir).stdoutText == "main\n")
    }

    @Test func aBranchGoesBackWhereItWasCreatedFrom() async throws {
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = await git(["commit", "-q", "--allow-empty", "-m", "init"], in: dir)
        _ = await git(["branch", "-M", "main"], in: dir)
        let repo = service(dir)
        func base() async throws -> String? {
            let status = try await repo.status()
            return GitWorkspace(root: dir, status: status, canTrashUntracked: false, commits: [], branches: try await repo.branches().map(\.name),
                                recordedBase: try await repo.branchBase(status.branch)).baseBranch(configuredDefault: nil)
        }
        #expect(try await base() == nil)
        try await repo.createBranch("develop")
        #expect(try await base() == "main")
        try await repo.createBranch("feature.x/1")
        #expect(try await base() == "develop")
        // From a commit, or once its base is gone, it's the default branch.
        try await repo.createBranch("fix", at: "HEAD")
        #expect(try await repo.branchBase("fix") == nil)
        #expect(try await base() == "main")
        try await repo.switchBranch("feature.x/1")
        try await repo.deleteBranch("develop", force: true)
        #expect(try await base() == "main")
        // Git forgets it with the branch, so a new one of that name starts over.
        try await repo.switchBranch("main")
        try await repo.deleteBranch("feature.x/1", force: true)
        #expect(try await repo.branchBase("feature.x/1") == nil)
        // A worktree's branch, from here and from a named branch.
        let trees = dir.path + "-trees"
        defer { try? FileManager.default.removeItem(atPath: trees) }
        try await repo.addWorktree(destination: trees + "/a", mode: .newBranch(name: "a"), lockReason: nil)
        try await repo.addWorktree(destination: trees + "/b", mode: .newBranch(name: "b", startPoint: "fix"), lockReason: nil)
        #expect(try await repo.branchBase("a") == "main")
        #expect(try await repo.branchBase("b") == "fix")
    }

    @Test func rejectsBranchNamesGitWouldReadAsOptions() async {
        // Refused before Git runs, so no repository is needed.
        let git = HostGitService(root: URL(fileURLWithPath: "/nonexistent")) { _, _, _ in
            Issue.record("Git ran")
            return ProcessOutput(runID: ProcessRunID(), stdout: Data(), stderr: Data(), outcome: .exited(1))
        }
        for name in ["  ", "-f"] { #expect(await failure { try await git.createBranch(name) } != nil) }
        #expect(await failure { try await git.createBranch("x", at: "--orphan") } != nil)
        #expect(await failure { try await git.merge("-bad") } != nil)
        #expect(await failure { try await git.cherryPick("-x") } != nil)
    }

    @Test func listsAndDeletesBranchesRefusingUnmergedUntilForced() async throws {
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = await git(["commit", "-q", "--allow-empty", "-m", "init"], in: dir)
        _ = await git(["branch", "-M", "main"], in: dir)
        _ = await git(["branch", "merged"], in: dir)
        _ = await git(["branch", "work"], in: dir)
        _ = await git(["tag", "work"], in: dir)   // short refname would be "heads/work"
        _ = await git(["checkout", "-q", "work"], in: dir)
        _ = await git(["commit", "-q", "--allow-empty", "-m", "only on work"], in: dir)
        _ = await git(["checkout", "-q", "main"], in: dir)

        #expect(GitBranch.names(await git(GitBranch.listArguments, in: dir).stdout) == ["main", "merged", "work"])

        let repo = service(dir)
        func deleting(_ name: String, force: Bool = false) async -> GitServiceError? {
            do { try await repo.deleteBranch(name, force: force); return nil } catch { return error as? GitServiceError }
        }
        #expect(await deleting("merged") == nil)
        let unmerged = await deleting("work")
        guard case .unmerged = unmerged else { Issue.record("expected unmerged, got \(String(describing: unmerged))"); return }
        #expect(await deleting("work", force: true) == nil)
        let current = await deleting("main")
        guard case .failed = current else { Issue.record("expected failed, got \(String(describing: current))"); return }
        #expect(GitBranch.names(await git(GitBranch.listArguments, in: dir).stdout) == ["main"])
    }

    private func commit(_ options: CommitOptions, _ message: String, in dir: URL, head: CommitHead? = nil) async throws -> CommitPlan {
        let output = await git(["status", "--porcelain=v2", "-z", "--branch", "-uall"], in: dir)
        let plan = GitCommit.plan(message: message, status: GitStatus(porcelain: output.stdout), options: options, head: head)
        try #require(plan.blocker == nil, "\(plan.blocker ?? "")")
        let error = await failure { _ = try await service(dir).commit(message, plan.request) }
        #expect(error == nil, "\(error ?? "")")
        return plan
    }

    private func committedFiles(_ dir: URL) async -> [String] {
        await git(["show", "--name-only", "--format=", "HEAD"], in: dir).stdoutText.split(separator: "\n").map(String.init)
    }

    @Test func commitScopesTakeInWhatTheySay() async throws {
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["s.txt", "u.txt"] { try write("0\n", name, in: dir) }
        _ = await git(["add", "-A"], in: dir)
        _ = await git(["commit", "-qm", "base"], in: dir)

        // Automatic with something staged commits only that.
        try write("1\n", "s.txt", in: dir)
        try write("1\n", "u.txt", in: dir)
        try write("new\n", "n.txt", in: dir)
        _ = await git(["add", "--", "s.txt"], in: dir)
        var plan = try await commit(CommitOptions(), "staged", in: dir)
        #expect(plan.scope == .staged && plan.buttonTitle == "Commit" && plan.summary == "1 staged file, other changes left out")
        #expect(await committedFiles(dir) == ["s.txt"])

        // Automatic with nothing staged commits every tracked change, but not new files.
        plan = try await commit(CommitOptions(), "tracked", in: dir)
        #expect(plan.scope == .tracked && plan.buttonTitle == "Commit All" && plan.summary == "1 changed file, new files left out")
        #expect(await committedFiles(dir) == ["u.txt"])
        #expect(await status(dir) == ["n.txt": ".?"])

        // Only new files left: automatic explains, All Including New Files commits them.
        let parsed = GitStatus(porcelain: await git(["status", "--porcelain=v2", "-z", "-uall"], in: dir).stdout)
        #expect(GitCommit.plan(message: "x", status: parsed, options: CommitOptions(), head: nil).blocker
                == "Only new files changed. Stage them, or include new files.")
        plan = try await commit(CommitOptions(scope: .all, signOff: true), "all", in: dir)
        #expect(plan.summary == "1 file, including 1 new")
        #expect(await committedFiles(dir) == ["n.txt"])
        #expect(await git(["log", "-1", "--format=%B"], in: dir).stdoutText.contains("Signed-off-by: t <t@t>"))
    }

    @Test func amendsRewordsAndUndoes() async throws {
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("0\n", "a.txt", in: dir)
        _ = await git(["add", "-A"], in: dir)
        _ = await git(["commit", "-qm", "base"], in: dir)
        let base = await git(["rev-parse", "HEAD"], in: dir).stdoutText.trimmingCharacters(in: .newlines)
        try write("1\n", "a.txt", in: dir)
        _ = await git(["add", "-A"], in: dir)
        _ = await git(["commit", "-qm", "tpyo"], in: dir)
        let head = CommitHead(shortHash: "abc1234", pushed: false)

        // Amend with an unstaged edit around: automatic only rewords, it doesn't sweep the edit in.
        try write("2\n", "a.txt", in: dir)
        var plan = try await commit(CommitOptions(amend: true), "typo fixed", in: dir, head: head)
        #expect(plan.buttonTitle == "Amend" && plan.summary == "Rewords abc1234" && plan.scope == .staged)
        #expect(await git(["log", "--format=%s"], in: dir).stdoutText == "typo fixed\nbase\n")
        #expect(await status(dir) == ["a.txt": ".M"])

        // Amend with a staged forgotten file.
        try write("f\n", "forgot.txt", in: dir)
        _ = await git(["add", "--", "forgot.txt"], in: dir)
        plan = try await commit(CommitOptions(amend: true), "typo fixed", in: dir, head: CommitHead(shortHash: "abc1234", pushed: true))
        #expect(plan.summary.hasPrefix("Adds 1 file to abc1234. Already pushed"))
        #expect(Set(await committedFiles(dir)) == ["a.txt", "forgot.txt"])

        // Undo goes back to base with the commit's changes staged and the worktree untouched.
        #expect(await failure { try await service(dir).undoCommit(previous: base) } == nil)
        #expect(await git(["log", "--format=%s"], in: dir).stdoutText == "base\n")
        #expect(await status(dir) == ["a.txt": "MM", "forgot.txt": "A."])
    }

    @Test func undoesTheFirstCommitAndReadsPushState() async throws {
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("0\n", "a.txt", in: dir)
        _ = try await commit(CommitOptions(scope: .all), "first", in: dir)
        #expect(await failure { try await service(dir).undoCommit(previous: nil) } == nil)
        #expect(await status(dir) == ["a.txt": "A."])

        var status = GitStatus(porcelain: Data())
        status.tracking = "+0 -3"
        #expect(status.headIsPushed)
        status.tracking = "+1 -0"
        #expect(!status.headIsPushed)
        status.tracking = ""
        #expect(!status.headIsPushed)
        let amendNothing = GitCommit.plan(message: "x", status: status, options: CommitOptions(amend: true), head: nil)
        #expect(amendNothing.blocker == "There is no commit to amend yet.")
    }
}
