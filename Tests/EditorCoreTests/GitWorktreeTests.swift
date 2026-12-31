import Foundation
import Testing
@testable import EditorCore

@Suite struct GitWorktreeTests {
    private func git(_ args: [String], in dir: URL) async -> ProcessOutput {
        let request = ProcessRequest(
            executable: "/usr/bin/git",
            arguments: ["--literal-pathspecs", "--no-pager"] + args,
            workingDirectory: dir,
            environmentAdditions: [
                "GIT_TERMINAL_PROMPT": "0",
                "LC_ALL": "C",
                "GIT_EDITOR": "true",
                "GIT_CONFIG_GLOBAL": "/dev/null",
                "GIT_AUTHOR_NAME": "Test User",
                "GIT_AUTHOR_EMAIL": "test@example.com",
                "GIT_COMMITTER_NAME": "Test User",
                "GIT_COMMITTER_EMAIL": "test@example.com",
            ]
        )
        return await ProcessRunner.shared.startBuffered(request).wait()
    }

    /// The worktree service on `dir`, running Git with the same fixed environment.
    private func service(_ dir: URL) -> HostGitService {
        HostGitService(root: dir) { args, stdin, environment in
            await git(Array(args.dropFirst(2)), in: dir)
        }
    }

    private func failure(_ body: () async throws -> Void) async -> GitServiceError? {
        do { try await body(); return nil } catch { return error as? GitServiceError ?? .failed("\(error)") }
    }

    /// Must agree with Git's own refusal, as a host's copy is deleted on its word.
    @Test func findsBranchesGitWontDelete() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pre-in-use-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appending(path: "r"), linked = folder.appending(path: "w"), file = "f"
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        func run(_ args: String..., at dir: URL? = nil) async { _ = await git(args, in: dir ?? root) }
        await run("init", "-q", "-b", "main")
        try "1".write(to: root.appending(path: file), atomically: true, encoding: .utf8)
        await run("add", file); await run("commit", "-qm", "1")
        await run("branch", "free")
        await run("worktree", "add", "-q", "-b", "side/x", linked.path)
        try "x".write(to: linked.appending(path: file), atomically: true, encoding: .utf8)
        await run("commit", "-qam", "x", at: linked)
        try "m".write(to: root.appending(path: file), atomically: true, encoding: .utf8)
        await run("commit", "-qam", "m")

        func expectInUse(_ state: String) async {
            #expect(GitWorktree.isBranchInUse("side/x", root: root), "\(state)")
            #expect(GitWorktree.isBranchInUse("side/x", root: linked), "\(state), from the linked checkout")
            #expect(await !git(["branch", "-D", "--", "side/x"], in: root).outcome.isSuccess, "\(state): Git refuses too")
        }
        await expectInUse("checked out")
        #expect(GitWorktree.isBranchInUse("main", root: linked))
        #expect(!GitWorktree.isBranchInUse("free", root: root))
        #expect(!GitWorktree.isBranchInUse("x", root: root))

        await run("rebase", "main", at: linked)
        #expect(await !git(["symbolic-ref", "-q", "HEAD"], in: linked).outcome.isSuccess, "stopped with a detached HEAD")
        await expectInUse("rebasing")
        await run("rebase", "--abort", at: linked)

        await run("bisect", "start", at: linked)
        await run("checkout", "-q", "--detach", at: linked)
        await expectInUse("bisecting")
        await run("bisect", "reset", at: linked)

        await run("checkout", "-q", "--detach", at: linked)
        #expect(!GitWorktree.isBranchInUse("side/x", root: root))
        #expect(await git(["branch", "-D", "--", "side/x"], in: root).outcome.isSuccess)
    }

    @Test func parsesPorcelainZAndNewlineFormats() {
        let porcelain = """
        worktree /tmp/my repo
        HEAD 1111111111111111111111111111111111111111
        branch refs/heads/main

        worktree /tmp/my repo-feat
        HEAD 2222222222222222222222222222222222222222
        branch refs/heads/feature/auth
        locked Pre agent run 42

        worktree /tmp/my repo-detached
        HEAD 3333333333333333333333333333333333333333
        detached
        locked

        worktree /tmp/my repo-gone
        HEAD 4444444444444444444444444444444444444444
        detached
        prunable gitdir file points to non-existent location

        """
        let fromText = GitWorktree.parse(porcelain: porcelain)
        let nulData = Data(porcelain.replacingOccurrences(of: "\n", with: "\0").utf8)
        let fromZ = GitWorktree.parse(porcelainZ: nulData)

        #expect(fromText == fromZ)
        #expect(fromText.count == 4)

        #expect(fromText[0].path == "/tmp/my repo")
        #expect(fromText[0].isMain)
        #expect(fromText[0].branch == "main")
        #expect(fromText[0].displayRef == "main")
        #expect(!fromText[0].isLocked)
        #expect(!fromText[0].isPrunable)

        #expect(!fromText[1].isMain)
        #expect(fromText[1].branch == "feature/auth")
        #expect(fromText[1].isLocked)
        #expect(fromText[1].lockedReason == "Pre agent run 42")

        #expect(fromText[2].isDetached)
        #expect(fromText[2].branch == nil)
        #expect(fromText[2].displayRef == "detached (3333333)")
        #expect(fromText[2].isLocked)
        #expect(fromText[2].lockedReason == "")

        #expect(fromText[3].isPrunable)
        #expect(fromText[3].prunableReason == "gitdir file points to non-existent location")

        #expect(GitWorktree.checkedOutBranches(in: fromText) == ["main", "feature/auth"])
        #expect(GitWorktree.mainWorktree(in: fromText) == fromText[0])
        #expect(GitWorktree.mainCheckout(for: URL(filePath: "/tmp/my repo"), in: fromText) == nil)
        #expect(GitWorktree.mainCheckout(for: URL(filePath: "/tmp/my repo-feat"), in: fromText) == fromText[0])
    }

    @Test func bareRepositoryHasNoMainCheckoutLink() {
        let porcelain = """
        worktree /tmp/repo.git
        bare

        worktree /tmp/repo-main
        HEAD 1111111111111111111111111111111111111111
        branch refs/heads/main

        """
        let trees = GitWorktree.parse(porcelain: porcelain)
        #expect(trees.count == 2)
        #expect(trees[0].isMain && trees[0].isBare)
        #expect(trees[0].displayRef == "bare")
        #expect(GitWorktree.mainWorktree(in: trees) == nil)
        #expect(GitWorktree.mainCheckout(for: URL(filePath: "/tmp/repo-main"), in: trees) == nil)
    }

    @Test func defaultPathSanitizesAndAvoidsCollisions() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "pre-wt-path-\(UUID().uuidString)", directoryHint: .isDirectory)
        let repo = root.appending(path: "My App", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(GitWorktree.sanitizeFolderComponent("feature/login:v2") == "feature-login-v2")
        #expect(GitWorktree.sanitizeFolderComponent("  ///  ") == "worktree")

        let first = GitWorktree.defaultPath(forBranch: "feature/login", mainCheckout: repo)
        #expect(first.deletingLastPathComponent().lastPathComponent == "My App-worktrees")
        #expect(first.lastPathComponent == "feature-login")

        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        let second = GitWorktree.defaultPath(forBranch: "feature/login", mainCheckout: repo)
        #expect(second.deletingLastPathComponent().lastPathComponent == "My App-worktrees")
        #expect(second.lastPathComponent == "feature-login-2")
    }

    @Test func removesEmptyDefaultWorktreesDirectoryOnly() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "pre-wt-cleanup-\(UUID().uuidString)", directoryHint: .isDirectory)
        let repo = root.appending(path: "My App", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let container = GitWorktree.defaultWorktreesDirectory(for: repo)
        let wtA = container.appending(path: "feat-a", directoryHint: .isDirectory)
        let wtB = container.appending(path: "feat-b", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: wtB, withIntermediateDirectories: true)

        // Non-empty container (another worktree still present) is preserved.
        #expect(!GitWorktree.removeEmptyWorktreesDirectoryIfNeeded(forRemovedWorktree: wtA, mainCheckout: repo))
        #expect(FileManager.default.fileExists(atPath: container.path))

        // Removing the last worktree (even with a leftover .DS_Store) removes the empty container.
        try FileManager.default.removeItem(at: wtB)
        try Data().write(to: container.appending(path: ".DS_Store"))
        #expect(GitWorktree.removeEmptyWorktreesDirectoryIfNeeded(forRemovedWorktree: wtB, mainCheckout: repo))
        #expect(!FileManager.default.fileExists(atPath: container.path))

        // Unrelated custom parent folder is never removed, even when empty.
        let customParent = root.appending(path: "custom-folder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: customParent, withIntermediateDirectories: true)
        let customWT = customParent.appending(path: "feat-c", directoryHint: .isDirectory)
        #expect(!GitWorktree.removeEmptyWorktreesDirectoryIfNeeded(forRemovedWorktree: customWT, mainCheckout: repo))
        #expect(FileManager.default.fileExists(atPath: customParent.path))
    }

    @Test func formatsLinkedWorktreeWindowTitle() {
        #expect(GitWorktree.windowTitle(folderName: "pre", mainCheckoutName: nil) == "pre")
        #expect(GitWorktree.windowTitle(folderName: "fix-auth", mainCheckoutName: "pre") == "pre — fix-auth")
        #expect(GitWorktree.windowTitle(folderName: "pre-fix-auth", mainCheckoutName: "pre") == "pre-fix-auth")
        #expect(GitWorktree.windowTitle(folderName: "pre", mainCheckoutName: "pre") == "pre")
    }

    @Test func commandArgumentsAndErrorDetectors() {
        #expect(
            GitWorktree.addArguments(destination: "/tmp/wt", mode: .newBranch(name: "feat", startPoint: nil))
                == ["worktree", "add", "-b", "feat", "--", "/tmp/wt"]
        )
        #expect(
            GitWorktree.addArguments(destination: "/tmp/wt", mode: .newBranch(name: "feat", startPoint: "main"), lockReason: "agent")
                == ["worktree", "add", "--lock", "--reason", "agent", "-b", "feat", "--", "/tmp/wt", "main"]
        )
        #expect(
            GitWorktree.addArguments(destination: "/tmp/wt", mode: .existingBranch(name: "release"))
                == ["worktree", "add", "--", "/tmp/wt", "release"]
        )
        #expect(
            GitWorktree.addArguments(destination: "/tmp/wt", mode: .detached(startPoint: "HEAD~1"))
                == ["worktree", "add", "--detach", "--", "/tmp/wt", "HEAD~1"]
        )
        #expect(GitWorktree.addArguments(destination: "", mode: .newBranch(name: "feat")) == nil)
        #expect(GitWorktree.addArguments(destination: "/tmp/wt", mode: .newBranch(name: "-bad")) == nil)
        #expect(GitWorktree.addArguments(destination: "/tmp/wt", mode: .existingBranch(name: "-bad")) == nil)

        #expect(GitWorktree.removeArguments(path: "/tmp/wt") == ["worktree", "remove", "--", "/tmp/wt"])
        #expect(GitWorktree.removeArguments(path: "/tmp/wt", force: true) == ["worktree", "remove", "--force", "--", "/tmp/wt"])
        #expect(GitWorktree.lockArguments(path: "/tmp/wt", reason: "busy") == ["worktree", "lock", "--reason", "busy", "--", "/tmp/wt"])
        #expect(GitWorktree.unlockArguments(path: "/tmp/wt") == ["worktree", "unlock", "--", "/tmp/wt"])

        #expect(GitWorktree.failedAsDirty("fatal: '/tmp/wt' contains modified or untracked files, use --force to delete it"))
        #expect(!GitWorktree.failedAsDirty("fatal: '/tmp/wt' is not a working tree"))
        #expect(GitWorktree.failedAsLocked("fatal: cannot remove a locked working tree, lock reason: agent run"))
    }

    @Test func copiesPersonalDotPreFilesSelectively() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "pre-wt-copy-\(UUID().uuidString)", directoryHint: .isDirectory)
        let source = root.appending(path: "main", directoryHint: .isDirectory)
        let dest = root.appending(path: "linked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(GitWorktreeDotPreCopy.available(in: source).isEmpty)
        let copiedNone = try GitWorktreeDotPreCopy.copyPersonalFiles(from: source, to: dest, options: .all)
        #expect(copiedNone.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: PreFolder.url(main: dest).path))

        try PreFolder.prepare(main: source, keepOutOfGit: true)
        try "{\"editor.tabWidth\": 2}\n".write(
            to: PreFolder.url(main: source).appending(path: "settings.json"),
            atomically: true, encoding: .utf8
        )
        try "{\"tasks\": []}\n".write(
            to: PreFolder.url(main: source).appending(path: "tasks.json"),
            atomically: true, encoding: .utf8
        )
        try "{\"version\": 1}\n".write(
            to: PreFolder.url(main: source).appending(path: "main-area.json"),
            atomically: true, encoding: .utf8
        )

        let available = GitWorktreeDotPreCopy.available(in: source)
        #expect(available.hasSettings && available.hasTasks && !available.isEmpty)

        let copied = try GitWorktreeDotPreCopy.copyPersonalFiles(
            from: source,
            to: dest,
            options: .init(copySettings: true, copyTasks: false),
            keepOutOfGit: true
        )
        #expect(copied == ["settings.json"])
        #expect(FileManager.default.fileExists(atPath: PreFolder.url(main: dest).appending(path: "settings.json").path))
        #expect(FileManager.default.fileExists(atPath: PreFolder.url(main: dest).appending(path: ".gitignore").path))
        #expect(!FileManager.default.fileExists(atPath: PreFolder.url(main: dest).appending(path: "tasks.json").path))
        #expect(!FileManager.default.fileExists(atPath: PreFolder.url(main: dest).appending(path: "main-area.json").path))

        // Running again with `.all` copies tasks.json without overwriting existing settings.json.
        try "{\"editor.tabWidth\": 8}\n".write(
            to: PreFolder.url(main: dest).appending(path: "settings.json"),
            atomically: true, encoding: .utf8
        )
        let copiedSecond = try GitWorktreeDotPreCopy.copyPersonalFiles(from: source, to: dest, options: .all)
        #expect(copiedSecond == ["tasks.json"])
        let keptSettings = try String(contentsOf: PreFolder.url(main: dest).appending(path: "settings.json"), encoding: .utf8)
        #expect(keptSettings.contains("8"))
    }

    @Test func mergeCherryPickAndWorktreeCommands() {
        #expect(GitOperation.inProgress(paths: ["m", "rm", "ra", "cp"]) { $0 == "cp" } == .cherryPick)
        #expect(GitOperation.inProgress(paths: ["m", "rm", "ra"]) { $0 == "m" } == .merge)
        #expect(GitOperation.cherryPick.abortArguments == ["cherry-pick", "--abort"])
        #expect(GitOperation.cherryPick.continueArguments == ["cherry-pick", "--continue"])

        let plan = GitCommit.plan(
            message: "msg",
            status: GitStatus(porcelain: Data()),
            options: CommitOptions(),
            head: CommitHead(shortHash: "1234567", pushed: false),
            operation: .cherryPick
        )
        #expect(plan.blocker == "Continue or abort the cherry-pick.")

        let mainCtx = GitCommandContext(status: GitStatus(porcelain: Data()), hasRemotes: false, canPush: false, remoteBusy: false, isLinkedWorktree: false)
        #expect(mainCtx.allows(.newWorktree))
        #expect(!mainCtx.allows(.openMainCheckout))

        let linkedCtx = GitCommandContext(status: GitStatus(porcelain: Data()), hasRemotes: false, canPush: false, remoteBusy: false, isLinkedWorktree: true)
        #expect(linkedCtx.allows(.newWorktree))
        #expect(linkedCtx.allows(.openMainCheckout))

        #expect(SmartEntry.worktrees(count: 1).badge == nil)
        #expect(SmartEntry.worktrees(count: 2).badge == .count(2))
        #expect(SmartEntry.worktrees(count: 2).isPersistent)
    }

    @Test func endToEndWorktreeLifecycleWithRealGit() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "pre worktree e2e \(UUID().uuidString)", directoryHint: .isDirectory)
        let mainRepo = root.appending(path: "main checkout", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mainRepo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(await git(["init", "-q", "-b", "main"], in: mainRepo).outcome.isSuccess)
        try "base\n".write(to: mainRepo.appending(path: "README.md"), atomically: true, encoding: .utf8)
        #expect(await git(["add", "README.md"], in: mainRepo).outcome.isSuccess)
        #expect(await git(["commit", "-q", "-m", "initial"], in: mainRepo).outcome.isSuccess)

        try PreFolder.prepare(main: mainRepo, keepOutOfGit: true)
        try "{\"tasks\": []}\n".write(
            to: PreFolder.url(main: mainRepo).appending(path: "tasks.json"),
            atomically: true, encoding: .utf8
        )

        // 1. Create linked worktree on a new branch and copy personal .pre/ files.
        let linkedURL = GitWorktree.defaultPath(forBranch: "feature/wt", mainCheckout: mainRepo)
        let addArgs = try #require(GitWorktree.addArguments(destination: linkedURL.path, mode: .newBranch(name: "feature/wt")))
        let added = await git(addArgs, in: mainRepo)
        #expect(added.outcome.isSuccess, "\(added.stderrText)")
        let copied = try GitWorktreeDotPreCopy.copyPersonalFiles(from: mainRepo, to: linkedURL, options: .all)
        #expect(copied == ["tasks.json"])

        let listed = await git(GitWorktree.listArguments, in: mainRepo)
        #expect(listed.outcome.isSuccess)
        let trees = GitWorktree.parse(porcelainZ: listed.stdout)
        #expect(trees.count == 2)
        #expect(GitWorktree.mainCheckout(for: linkedURL, in: trees)?.matches(folder: mainRepo) == true)
        #expect(GitWorktree.mainCheckout(for: mainRepo, in: trees) == nil)

        // 2. Commit in the linked worktree and merge the branch back into main.
        try "from worktree\n".write(to: linkedURL.appending(path: "feature.txt"), atomically: true, encoding: .utf8)
        #expect(await git(["add", "feature.txt"], in: linkedURL).outcome.isSuccess)
        #expect(await git(["commit", "-q", "-m", "add feature"], in: linkedURL).outcome.isSuccess)

        let merged = await git(["merge", "--no-edit", "feature/wt"], in: mainRepo)
        #expect(merged.outcome.isSuccess, "\(merged.stderrText)")
        let mergedContent = try String(contentsOf: mainRepo.appending(path: "feature.txt"), encoding: .utf8)
        #expect(mergedContent == "from worktree\n")

        // 3. Clean removal (with .pre/ present) succeeds without --force and cleans up empty container.
        let cleanRemove = await git(GitWorktree.removeArguments(path: linkedURL.path), in: mainRepo)
        #expect(cleanRemove.outcome.isSuccess, "\(cleanRemove.stderrText)")
        #expect(GitWorktree.removeEmptyWorktreesDirectoryIfNeeded(forRemovedWorktree: linkedURL, mainCheckout: mainRepo))
        #expect(!FileManager.default.fileExists(atPath: GitWorktree.defaultWorktreesDirectory(for: mainRepo).path))

        // 4. Dirty worktree refuses non-force removal, then succeeds with --force.
        let dirtyURL = GitWorktree.defaultPath(forBranch: "feature/dirty", mainCheckout: mainRepo)
        let addDirty = try #require(GitWorktree.addArguments(destination: dirtyURL.path, mode: .newBranch(name: "feature/dirty")))
        #expect(await git(addDirty, in: mainRepo).outcome.isSuccess)
        try "unsaved\n".write(to: dirtyURL.appending(path: "scratch.txt"), atomically: true, encoding: .utf8)

        let worktrees = service(mainRepo)
        let refused = await failure { try await worktrees.removeWorktree(path: dirtyURL.path, force: false) }
        guard case .dirty = refused else { Issue.record("expected dirty, got \(String(describing: refused))"); return }
        #expect(await failure { try await worktrees.removeWorktree(path: dirtyURL.path, force: true) } == nil)
    }
}
