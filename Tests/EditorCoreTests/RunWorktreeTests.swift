import Foundation
import Testing
@testable import EditorCore

/// Step 37: running in the current folder or an isolated worktree, offline with real Git.
@MainActor
@Suite("Run worktrees", .serialized)
struct RunWorktreeTests {
    private let scratch: URL
    private let repo: URL

    init() throws {
        scratch = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "pre run worktrees \(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        repo = scratch.appending(path: "my project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    }

    private let project = UUID()
    private var manager: ManagedWorktrees { RunWorktrees.manager(project: project, mainCheckout: repo) }
    private var container: String { manager.containers[0] }

    private func prepare(_ label: String = "build") async throws -> RunWorktree {
        try await RunWorktrees.prepare(IsolatedWorktreeRequest(manager: manager), label: label)
    }

    /// Whether cleanup would delete it. Cleanup is the same call on anything.
    private func cleanupRemoves(_ record: RunWorktree) async -> Bool {
        (try? await manager.remove(record.id, discardingChanges: false)) != nil
    }

    @discardableResult
    private func git(_ args: String..., in folder: URL? = nil) async throws -> String {
        let output = await ProcessRunner.shared.run(ProcessRequest(
            executable: "/usr/bin/git", arguments: args, workingDirectory: folder ?? repo,
            environmentAdditions: ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@example.com",
                                   "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@example.com"]), timeout: 60)
        guard output.outcome.isSuccess else { throw GitSnapshot.Failure.git(output.stderrText) }
        return output.stdoutText
    }

    private func write(_ text: String, _ path: String, in folder: URL? = nil) throws {
        let url = (folder ?? repo).appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    /// A repository with a staged, an unstaged and an untracked change, and a private `.pre/`.
    private func makeRepository() async throws {
        try await git("init", "-q", "-b", "main")
        for name in ["staged.txt", "unstaged.txt", "draft.txt"] { try write("base\n", name) }
        try await git("add", ".")
        try await git("commit", "-q", "-m", "initial")
        try write("staged\n", "staged.txt")
        try await git("add", "staged.txt")
        try write("unstaged\n", "unstaged.txt")
        try write("new\n", "untracked.txt")
        try write("{}\n", ".pre/settings.json")
        try write("*\n", ".pre/.gitignore")
    }

    @Test func destinationsNeverFallBack() throws {
        let local = RunDestination(host: .thisMac, folder: .current)
        #expect(local.check(workspaceName: "notes", isGitRepository: false, hostProblem: nil) == .ready("This Mac · notes"))
        let worktree = RunDestination(host: .thisMac, folder: .newWorktree)
        #expect(worktree.check(workspaceName: "notes", isGitRepository: false, hostProblem: nil).problem != nil)
        let host = TaskHost.remote(id: UUID(), name: "Builder")
        #expect(RunDestination(host: host, folder: .current).check(workspaceName: "p", isGitRepository: true, hostProblem: nil)
                == .ready("Builder · Synced folder"))
        #expect(RunDestination(host: host, folder: .newWorktree).check(workspaceName: "p", isGitRepository: true, hostProblem: "Offline.")
                == .unavailable("Offline."))

        var store = RunDestinationStore()
        let folder = scratch.appending(path: "w")
        #expect(store.preference(for: folder) == RunDestinationPreference())
        store.set(RunDestinationPreference(host: host), for: folder)
        let file = scratch.appending(path: "RunDestinations.json")
        try store.save(to: file)
        #expect(RunDestinationStore.load(from: file).preference(for: folder).host == host)
    }

    @Test func theHostFolderBelongsToItsHostAndMainCheckout() throws {
        let id = UUID(), folder = scratch.appending(path: "main"), other = scratch.appending(path: "side")
        let host = TaskHost.remote(id: id, name: "Builder"), key = FileNode.canonical(folder).path
        var store = RunDestinationStore()
        store.set(RunDestinationPreference(host: host), for: folder)
        store.setRemoteFolder(RemoteWorkspaceFolder(hostID: id, path: "/srv/app"), for: key)
        #expect(store.chosenHostFolder(for: key, on: id) == nil)
        store.setRemoteFolder(RemoteWorkspaceFolder(hostID: id, path: "/srv/app", isChosen: true), for: key)
        let chosen = try #require(store.chosenHostFolder(for: key, on: id))
        #expect(store.chosenHostFolder(for: key, on: UUID()) == nil)
        let preference = store.preference(for: folder)
        #expect(preference.destination(hostFolder: chosen).folder == .hostFolder(path: "/srv/app"))
        let isolated = try #require(TasksLayer.parse(
            raw: JSONC.parseObject(from: Data(#"{"tasks": [{"label": "Test", "command": "make", "worktree": true}]}"#.utf8)),
            source: .workspace, sourceURL: nil, fileExists: true).tasks.first)
        #expect(preference.destination(for: isolated, hostFolder: chosen).folder == .newWorktree)
        #expect(String(decoding: try TasksFile.encode([isolated]), as: UTF8.self).contains(#""worktree" : true"#))

        store.startWorktree(at: other, from: folder)
        #expect(store.preference(for: other).host == host && store.remoteFolder(for: FileNode.canonical(other).path) == nil)
        store.set(RunDestinationPreference(), for: other)
        #expect(store.preference(for: folder).host == host)
    }

    @Test func worktreeHoldsApprovedInputsAndLeavesTheCheckoutAlone() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let before = try await SnapshotTransfer.state(repo)
        let liveStatus = try await git("status", "--porcelain=v1", "-uall")

        let request = IsolatedWorktreeRequest(manager: manager)
        #expect(request.destination.path.hasSuffix("/my project-worktrees/.pre/\(request.worktreeID)"))
        #expect(!request.copiesDotPre)
        let record = try await RunWorktrees.prepare(request, label: "build", drafts: ["draft.txt": Data("unsaved draft\n".utf8)])

        // Staged, unstaged, untracked and the approved draft are all in the copy; `.pre/` isn't.
        #expect(read("staged.txt", in: record.folder) == "staged\n")
        #expect(read("unstaged.txt", in: record.folder) == "unstaged\n")
        #expect(read("untracked.txt", in: record.folder) == "new\n")
        #expect(read("draft.txt", in: record.folder) == "unsaved draft\n")
        #expect(!FileManager.default.fileExists(atPath: record.folder.appending(path: ".pre").path))
        #expect(record.inputs == GitSnapshot.Inputs(staged: ["staged.txt"], unstaged: ["unstaged.txt"],
                                                     untracked: ["untracked.txt"], drafts: ["draft.txt"]))

        // The live index, HEAD, branches and files are untouched, and the draft stays unsaved.
        #expect(try await SnapshotTransfer.state(repo) == before)
        #expect(try await git("status", "--porcelain=v1", "-uall") == liveStatus)
        #expect(read("draft.txt", in: repo) == "base\n")
        // The copy has the workspace's HEAD (detached), staged state and working files.
        #expect(try await git("rev-parse", "--abbrev-ref", "HEAD", in: record.folder) == "HEAD\n")
        #expect(try await git("rev-parse", "HEAD", in: record.folder) == git("rev-parse", "HEAD"))
        #expect(Set(try await git("status", "--porcelain=v1", "-uall", in: record.folder).split(separator: "\n"))
                == ["M  staged.txt", " M unstaged.txt", " M draft.txt", "?? untracked.txt"])
        #expect(try await git("worktree", "list", "--porcelain").contains("locked Pre run worktree \(record.id)"))
        #expect(manager.records() == [record])

        // Edits in the worktree are found for review; the checkout still sees none of them.
        try write("built\n", "staged.txt", in: record.folder)
        try write("out\n", "result.txt", in: record.folder)
        #expect(try await manager.changedFiles(in: record) == ["result.txt", "staged.txt"])
        #expect(read("staged.txt", in: repo) == "staged\n")

        // Changed inputs since the baseline: a later workspace edit isn't in the worktree.
        try write("later\n", "unstaged.txt")
        #expect(try await RunWorktrees.changedInputs(since: record, mainCheckout: repo) == ["draft.txt", "unstaged.txt"])
        #expect(read("unstaged.txt", in: record.folder) == "unstaged\n")
    }

    @Test func independentRunsGetSeparateFilesAndIndexes() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        async let first = RunWorktrees.prepare(IsolatedWorktreeRequest(manager: manager), label: "build")
        async let second = RunWorktrees.prepare(IsolatedWorktreeRequest(manager: manager), label: "test")
        let (a, b) = try await (first, second)
        #expect(a.folder != b.folder)
        let indexA = try await git("rev-parse", "--path-format=absolute", "--git-path", "index", in: a.folder)
        let indexB = try await git("rev-parse", "--path-format=absolute", "--git-path", "index", in: b.folder)
        let live = try await git("rev-parse", "--path-format=absolute", "--git-path", "index")
        #expect(Set([indexA, indexB, live]).count == 3)

        // Each copy starts with the workspace's staged state; staging in one leaves the other's alone.
        let stagedB = try await git("diff", "--cached", in: b.folder)
        #expect(try await git("diff", "--cached", "--name-only", in: b.folder) == "staged.txt\n")
        try write("only a\n", "staged.txt", in: a.folder)
        try await git("add", "staged.txt", in: a.folder)
        #expect(read("staged.txt", in: b.folder) == "staged\n")
        #expect(try await git("diff", "--cached", in: b.folder) == stagedB)
    }

    @Test func joiningSharesWithoutRefreshAndInUseWorktreesStay() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let leases = RunWorktreeLeases()
        let record = try await RunWorktrees.prepare(IsolatedWorktreeRequest(manager: manager), label: "agent")
        let agent = ProcessRunID()
        try leases.acquire(record, manager: manager, runID: agent, label: "agent")
        try write("agent edit\n", "staged.txt", in: record.folder)

        // A related run may join; the same task twice may not.
        #expect(RunWorktrees.joinProblem(record, label: "build", leases: leases) == nil)
        #expect(RunWorktrees.joinProblem(record, label: "agent", leases: leases) != nil)

        // Joining after a workspace edit keeps the worktree as it is.
        try write("workspace edit\n", "unstaged.txt")
        #expect(read("staged.txt", in: record.folder) == "agent edit\n")
        #expect(read("unstaged.txt", in: record.folder) == "unstaged\n")

        // No removal while in use, and Git's own remove and prune refuse the locked worktree.
        await #expect(throws: ManagedWorktreeError.inUse(record.id)) { try await manager.remove(record.id, discardingChanges: true) }
        await #expect(throws: GitSnapshot.Failure.self) { try await git("worktree", "remove", "--force", record.path) }
        try await git("worktree", "prune")
        #expect(record.exists)

        // Awaiting review: kept across relaunch (the record), removed only by an explicit discard.
        leases.release(agent)
        try manager.update(record.id) { $0.awaitingReview = true }
        #expect(manager.record(run: agent)?.id == record.id)
        #expect(manager.records().first?.awaitingReview == true)
        #expect(await !cleanupRemoves(record))
        try await manager.remove(record.id, discardingChanges: true)
        #expect(!record.exists)
        #expect(manager.records().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: container))
        #expect(RunDestination(host: .thisMac, folder: .join(record))
            .check(workspaceName: "p", isGitRepository: true, hostProblem: nil).problem != nil)
    }

    @Test func nonGitFolderHasNoWorktree() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try write("plain\n", "notes.txt")
        await #expect(throws: GitSnapshot.Failure.self) {
            _ = try await RunWorktrees.prepare(IsolatedWorktreeRequest(manager: manager), label: "build")
        }
        #expect(!FileManager.default.fileExists(atPath: container))
    }

    @Test func cleanupLeavesEverythingWorthKeeping() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let kept = try await prepare("kept"), opened = try await prepare("opened"), modified = try await prepare("modified")
        let committed = try await prepare("committed"), leased = try await prepare("leased"), idle = try await prepare("idle")
        try manager.update(kept.id) { $0.kept = true }
        try manager.update(opened.id) { $0.openedOutside = true }
        try write("edit\n", "new file.txt", in: modified.folder)
        try await git("commit", "-q", "-am", "work", in: committed.folder)
        // A process outside the app holds this one, as a shell on a host does.
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        holder.arguments = ["-c", "import fcntl,sys; f=open(sys.argv[1],'a'); fcntl.flock(f,fcntl.LOCK_SH); print('held',flush=True); sys.stdin.read()", leased.path + ".lock"]
        let input = Pipe(), output = Pipe()
        holder.standardInput = input
        holder.standardOutput = output
        try holder.run()
        _ = output.fileHandleForReading.availableData

        for record in [kept, opened, modified, committed, leased] {
            #expect(await !cleanupRemoves(record), "\(record.label) should survive cleanup")
            #expect(record.exists && manager.record(record.id) != nil)
        }
        // Being in use or open elsewhere stops even a confirmed removal; so does promotion.
        await #expect(throws: ManagedWorktreeError.held(opened.id)) { try await manager.remove(opened.id, discardingChanges: true) }
        await #expect(throws: ManagedWorktreeError.inUse(leased.id)) { try await manager.remove(leased.id, discardingChanges: true) }
        await #expect(throws: ManagedWorktreeError.inUse(leased.id)) {
            _ = try await manager.promote(leased.id, branch: "leased", base: leased.baseline.head)
        }
        #expect(await cleanupRemoves(idle))
        #expect(!idle.exists)
        // The lease goes with its holder, however it ends.
        holder.terminate()
        holder.waitUntilExit()
        #expect(await cleanupRemoves(leased))
        #expect(await manager.statuses().filter(\.isDisposable).isEmpty)
    }

    @Test func cleanupLeavesStagedWorkAndSavedChats() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        try write("app\n", "app/main.txt")
        try await git("add", "-f", ".pre/settings.json", "app/main.txt")
        try await git("commit", "-q", "-m", "settings", "--", ".pre/settings.json", "app/main.txt")
        let staged = try await prepare("staged"), chat = try await prepare("chat"), nested = try await prepare("nested")
        let settings = try await prepare("settings"), viewed = try await prepare("viewed")
        // Staged, then the file on disk put back.
        try write("only staged\n", "unstaged.txt", in: staged.folder)
        try await git("add", "unstaged.txt", in: staged.folder)
        try write("unstaged\n", "unstaged.txt", in: staged.folder)
        #expect(try await manager.changedFiles(in: staged) == ["unstaged.txt"])
        try write("*\n", ".pre/.gitignore", in: chat.folder)
        try write("{}\n", ".pre/chats/a.json", in: chat.folder)
        try write("*\n", "app/.pre/.gitignore", in: nested.folder)
        try write("{}\n", "app/.pre/chats/a.json", in: nested.folder)
        try write("{\"a\": 1}\n", ".pre/settings.json", in: settings.folder)
        for record in [staged, chat, nested, settings] {
            #expect(await !manager.status(of: record).isDisposable, "\(record.label)")
            #expect(await !cleanupRemoves(record), "\(record.label) should survive cleanup")
        }
        #expect(await manager.status(of: chat).summary == "Saved chats or settings")
        // Opening and closing a window leaves only what Pre writes by itself.
        try write("*\n", ".pre/.gitignore", in: viewed.folder)
        try write("{}\n", ".pre/main-area.json", in: viewed.folder)
        #expect(await manager.status(of: viewed).isDisposable)
        #expect(await cleanupRemoves(viewed))
        try await manager.remove(chat.id, discardingChanges: true)
        #expect(!chat.exists)
    }

    @Test func promotionKeepsABranchThePersonMade() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let record = try await prepare()
        try await git("switch", "-q", "-c", "pre/experiment", in: record.folder)
        try await git("commit", "-q", "-am", "work", in: record.folder)
        let base = await manager.status(of: record).head
        _ = try await manager.promote(record.id, branch: "kept", base: base)
        #expect(try await git("for-each-ref", "--format=%(refname:lstrip=2)", "refs/heads") == "kept\nmain\npre/experiment\n")
    }

    @Test func oneOfTwoAttachedRunsEndingLeavesTheOther() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let leases = RunWorktreeLeases(), record = try await prepare()
        let first = ProcessRunID(), second = ProcessRunID()
        try leases.acquire(record, manager: manager, runID: first, label: "build")
        try leases.acquire(record, manager: manager, runID: second, label: "test")
        let running = Process()
        running.executableURL = URL(fileURLWithPath: "/bin/sh")
        running.arguments = ["-c", "read line; pwd -P > where.txt; cat staged.txt >> where.txt"]
        running.currentDirectoryURL = record.folder
        let input = Pipe()
        running.standardInput = input
        try running.run()

        leases.release(first)
        #expect(await !cleanupRemoves(record))
        let status = try #require(await manager.statuses().first)
        #expect(status.inUse && status.uses.map(\.run) == [first, second])
        #expect(status.uses[0].ended != nil && status.uses[1].ended == nil)
        input.fileHandleForWriting.write(Data("go\n".utf8))
        running.waitUntilExit()
        #expect(read("where.txt", in: record.folder) == "\(WorktreeFiles.canonical(record.path)!)\nstaged\n")
        leases.release(second)
        #expect(await manager.statuses().first?.inUse == false)
    }

    @Test func removalStaysInsideTheWorktree() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let precious = scratch.appending(path: "precious", directoryHint: .isDirectory)
        try write("keep\n", "file.txt", in: precious)
        try await git("worktree", "add", "-q", "-b", "mine", scratch.appending(path: "my project-worktrees/mine").path)
        let record = try await prepare(), other = try await prepare()
        try FileManager.default.createSymbolicLink(at: record.folder.appending(path: "out"), withDestinationURL: precious)
        try await manager.remove(record.id, discardingChanges: true)
        #expect(!record.exists && other.exists && read("file.txt", in: precious) == "keep\n")

        // A copy swapped for a link, or for a repository of its own, isn't Pre's any more.
        let moved = scratch.appending(path: "moved")
        try FileManager.default.moveItem(at: other.folder, to: moved)
        try FileManager.default.createSymbolicLink(at: other.folder, withDestinationURL: precious)
        await #expect(throws: ManagedWorktreeError.unknown(other.id)) { try await manager.remove(other.id, discardingChanges: true) }
        try FileManager.default.removeItem(at: URL(fileURLWithPath: other.path))
        try FileManager.default.createDirectory(at: other.folder, withIntermediateDirectories: false)
        try await git("init", "-q", in: other.folder)
        await #expect(throws: ManagedWorktreeError.self) { try await manager.remove(other.id, discardingChanges: true) }
        #expect(other.exists && read("file.txt", in: precious) == "keep\n")
        #expect(read("staged.txt", in: scratch.appending(path: "my project-worktrees/mine")) == "base\n")
    }

    @Test func missingMetadataNeverAllowsDeletion() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let record = try await prepare()
        // Another project's manager over the same folders sees nothing of this one's.
        let stranger = RunWorktrees.manager(project: UUID(), mainCheckout: repo)
        #expect(stranger.records().isEmpty)
        await #expect(throws: ManagedWorktreeError.unknown(record.id)) { try await stranger.remove(record.id, discardingChanges: true) }

        let file = URL(fileURLWithPath: record.path + ".json")
        let saved = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        await #expect(throws: ManagedWorktreeError.unknown(record.id)) { try await manager.remove(record.id, discardingChanges: true) }
        try Data("{".utf8).write(to: file)
        #expect(manager.neededSnapshots() == nil && manager.records().isEmpty)
        try saved.write(to: file)

        // The main checkout's Git data is gone: the copy is only reported.
        try FileManager.default.moveItem(at: repo.appending(path: ".git"), to: scratch.appending(path: "git away"))
        await #expect(throws: ManagedWorktreeError.self) { try await manager.remove(record.id, discardingChanges: true) }
        #expect(await manager.statuses().first?.problem != nil)
        #expect(read("untracked.txt", in: record.folder) == "new\n")
        try FileManager.default.moveItem(at: scratch.appending(path: "git away"), to: repo.appending(path: ".git"))
        #expect(await cleanupRemoves(record))
    }

    @Test func promotionKeepsEditsOnAnOrdinaryBranch() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        try write("*.o\n", ".git/info/exclude")
        let record = try await prepare(), other = try await prepare()
        try write("edited\n", "unstaged.txt", in: record.folder)
        try write("object\n", "out.o", in: record.folder)
        let head = try await git("rev-parse", "HEAD")
        let status = try await git("status", "--porcelain=v2", "-uall", in: record.folder)
        let state = await manager.status(of: record)
        #expect(state.head == record.baseline.head && state.headSubject == "initial")

        for bad in ["main", "-x", "a..b", ""] {
            await #expect(throws: ManagedWorktreeError.self) { _ = try await manager.promote(record.id, branch: bad, base: state.head) }
        }
        await #expect(throws: ManagedWorktreeError.self) { _ = try await manager.promote(record.id, branch: "feature/kept", base: record.baseline.index) }
        #expect(record.exists && manager.record(record.id) != nil)
        #expect(try await git("worktree", "list", "--porcelain").contains("locked Pre run worktree \(record.id)"))

        let path = URL(fileURLWithPath: try await manager.promote(record.id, branch: "feature/kept", base: state.head))
        #expect(path.path == scratch.path + "/my project-worktrees/feature-kept")
        #expect(try await git("symbolic-ref", "HEAD", in: path) == "refs/heads/feature/kept\n")
        #expect(try await git("rev-parse", "HEAD", in: path) == head)
        #expect(try await git("status", "--porcelain=v2", "-uall", in: path) == status)
        #expect(read("out.o", in: path) == "object\n")
        // Nothing private is reachable from the branch, and Pre no longer manages the copy.
        #expect(try await git("log", "--format=%s", "feature/kept") == "initial\n")
        #expect(try await git("for-each-ref", "--format=%(refname)", "refs/pre") == "refs/pre/worktrees/\(other.id)\n")
        #expect(manager.records() == [other] && !record.exists)
        #expect(!(try await git("worktree", "list", "--porcelain")).contains("locked Pre run worktree \(record.id)"))
        #expect(await cleanupRemoves(other))
        #expect(read("unstaged.txt", in: path) == "edited\n" && read("unstaged.txt", in: repo) == "unstaged\n")

        // A branch at Pre's own snapshot would publish it, so that's refused.
        let private_ = try await prepare()
        try await git("reset", "-q", "--soft", private_.baseline.snapshot.value, in: private_.folder)
        await #expect(throws: ManagedWorktreeError.self) {
            _ = try await manager.promote(private_.id, branch: "leak", base: private_.baseline.snapshot)
        }
        #expect(private_.exists)
    }

    @Test func promotingACopyWithoutCommitsAndInAChosenFolder() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await git("init", "-q", "-b", "main")
        try write("x\n", "x.txt")
        try await git("add", "x.txt")
        let parent = scratch.appending(path: "elsewhere", directoryHint: .isDirectory)
        try write("mine\n", "notes.txt", in: parent)
        let beside = try await prepare()
        var store = RunDestinationStore()
        store.setWorktreeParent(parent, for: repo)
        let chosen = RunWorktrees.manager(project: project, mainCheckout: repo, parents: store.worktreeParents(for: repo))
        let record = try await RunWorktrees.prepare(IsolatedWorktreeRequest(manager: chosen), label: "build")
        #expect(record.path == parent.path + "/my project-worktrees/.pre/\(record.id)")
        #expect(Set(chosen.records().map(\.id)) == [record.id, beside.id])

        // A commit made in it moves from the stand-in branch to the chosen one.
        try await git("commit", "-q", "-m", "first", in: record.folder)
        let base = await chosen.status(of: record).head
        let path = try await chosen.promote(record.id, branch: "start", base: base)
        #expect(path == parent.path + "/my project-worktrees/start")
        #expect(try await git("for-each-ref", "--format=%(refname)", "refs/heads") == "refs/heads/start\n")
        // Still unborn: only the branch it will be born on changes.
        let unborn = try await chosen.promote(beside.id, branch: "later", base: nil)
        #expect(try await git("symbolic-ref", "HEAD", in: URL(fileURLWithPath: unborn)) == "refs/heads/later\n")
        #expect(try await git("status", "--porcelain", in: URL(fileURLWithPath: unborn)) == "A  x.txt\n")
        #expect(read("notes.txt", in: parent) == "mine\n")
    }
}

extension RunWorktreeTests {
    @Test func retrieveSubsetAndResume() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let record = try await prepare()
        let run = ProcessRunID()
        let lease = try manager.begin(run, label: "build", in: record.id)
        defer { withExtendedLifetime(lease) {} }
        try write("first\n", "staged.txt", in: record.folder)
        try write("added", "created", in: record.folder)
        try write("secret", ".env", in: record.folder)
        try await manager.saveResult(run, in: record.id)
        manager.end(run, in: record.id)
        let first = try await manager.changes(record.id, run: run)
        #expect(first.files[".env"] == nil)
        let review = try ChangeRetrieval(result: first, root: repo, drafts: [:], key: record.id, position: 0, storage: scratch)
        try review.apply(["staged.txt"], latest: first, drafts: [:])
        #expect(read("staged.txt", in: repo) == "first\n")
        #expect(read("created", in: repo) == nil)
        #expect(try await git("show", ":staged.txt") == "staged\n")
        try write("local\n", "staged.txt")
        try write("second\n", "created", in: record.folder)
        let next = try await manager.changes(record.id, run: nil)
        #expect(try await manager.changes(record.id, run: run) == first)
        let remaining = try ChangeRetrieval(result: next, root: repo, drafts: [:], key: record.id, position: 1, storage: scratch)
        #expect(remaining.items.map(\.id) == ["created"])
        #expect(throws: (any Error).self) { try remaining.apply(["created"], latest: first, drafts: [:]) }
        #expect(throws: (any Error).self) { try remaining.apply(["created"], latest: next, drafts: ["created": Data()]) }
        try remaining.apply(["created"], latest: next, drafts: [:])
        #expect(read("created", in: repo) == "second\n")
        #expect(read("staged.txt", in: repo) == "local\n")
    }
}

extension RunWorktreeTests {
    @Test func directAndIsolatedVersions() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        try write("1\n2\n3\n", "draft.txt")
        let start = await DirectComparison.begin(root: repo)
        let record = try await prepare()
        for folder in [record.folder, repo] {
            try write("first\n2\n3\n", "draft.txt", in: folder)
            try FileManager.default.moveItem(at: folder.appending(path: "staged.txt"), to: folder.appending(path: "renamed"))
        }
        let direct = await start.review()
        let result = try await manager.changes(record.id, run: nil)
        #expect(Set(direct.changes.map(\.path)) == Set(result.files.keys))
        let change = try #require(direct.changes.first { $0.path == "draft.txt" })
        try write("first\n2\nlast\n", "draft.txt")
        try RunRevertPlan.make(for: change, root: repo).apply(root: repo)
        #expect(read("draft.txt", in: repo) == "1\n2\nlast\n")
        let review = try ChangeRetrieval(result: result, root: repo, drafts: [:], key: record.id, position: 0, storage: scratch)
        try review.apply(["draft.txt"], latest: result, drafts: [:])
        #expect(read("draft.txt", in: repo) == "first\n2\nlast\n")
    }
}

extension RunWorktreeTests {
    @Test func retrievalRefusesOverlapsEscapesAndStaleFiles() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let record = try await prepare()
        try write("remote\n", "draft.txt", in: record.folder)
        try write("other\n", "staged.txt", in: record.folder)
        try write("extra\n", "nested/file", in: record.folder)
        try write("local\n", "draft.txt")
        try FileManager.default.createSymbolicLink(at: repo.appending(path: "nested"), withDestinationURL: scratch)
        let result = try await manager.changes(record.id, run: nil)
        let review = try ChangeRetrieval(result: result, root: repo, drafts: [:], key: record.id, position: 0, storage: scratch)
        #expect(review.items.filter { $0.warning != nil }.map(\.id) == ["draft.txt", "nested/file"])
        #expect(throws: (any Error).self) { try review.apply(["nested/file"], latest: result, drafts: [:]) }
        #expect(read("file", in: scratch) == nil)
        try write("after preview\n", "staged.txt")
        #expect(throws: (any Error).self) { try review.apply(["staged.txt"], latest: result, drafts: [:]) }
        #expect(read("staged.txt", in: repo) == "after preview\n")
        #expect(read("draft.txt", in: repo) == "local\n")
        try await manager.remove(record.id, discardingChanges: true)
        await #expect(throws: ManagedWorktreeError.unknown(record.id)) { try await manager.changes(record.id, run: nil) }
    }
}

extension RunWorktreeTests {
    @Test func directReviewKeepsLocalPathsAndUnavailableVersions() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        for gitFolder in [false, true] {
            if gitFolder { try await makeRepository() }
            let start = await DirectComparison.begin(root: repo)
            let mark = gitFolder ? "git" : "plain"
            try write(mark, ".env.example")
            try write(mark, ".config/settings")
            try write(mark, "Credentials/sample")
            try write(String(repeating: mark, count: gitFolder ? 210_000 : 120_000), "app.lock")
            try write(mark + "\0", "image.png")
            try write(String(repeating: mark, count: 400_000), "large")
            let review = await start.review(reported: ["image.png"])
            #expect(!review.isTruncated)
            let files = Dictionary(uniqueKeysWithValues: review.changes.map { ($0.path, $0) })
            for path in [".env.example", ".config/settings", "Credentials/sample", "app.lock"] {
                #expect(files[path]?.hasDiff == true)
            }
            #expect(files["image.png"]?.isReported == true)
            #expect(files["image.png"]?.after == .unavailable)
            #expect(files["large"]?.after == .unavailable)
        }
    }

    @Test func savedRunWaitsForShutdownAndKeepsExecutableChanges() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let record = try await prepare()
        let leases = RunWorktreeLeases()
        let id = ProcessRunID()
        try leases.acquire(record, manager: manager, runID: id, label: "task")
        let path = "scripts/deploy.sh"
        let script = record.folder.appending(path: path)
        let changed = record.folder.appending(path: "draft.txt")
        let shutdown = Task {
            do {
                try write("echo done\n", path, in: record.folder)
                for file in [script, changed] {
                    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
                }
            } catch { Issue.record(error) }
        }
        leases.release(id, capture: true, after: shutdown)
        #expect(leases.pendingCaptures(in: record.folder).count == 1)
        await leases.waitForCaptures()
        #expect(!leases.hasPendingCaptures)
        #expect(try await manager.statuses().first?.savedResults == [id])
        try write("rerun", path, in: record.folder)
        let snapshot = try await manager.changes(record.id, run: id)
        let result = try JSONDecoder().decode(WorktreeChanges.self, from: JSONEncoder().encode(snapshot))
        let review = try ChangeRetrieval(result: result, root: repo, drafts: [:], key: record.id, position: 1, storage: scratch)
        #expect(review.items.filter { $0.modeChange != nil }.count == 2)
        try review.apply([path, "draft.txt"], latest: result, drafts: [:])
        #expect(read(path, in: repo) == "echo done\n")
        for name in [path, "draft.txt"] {
            #expect(FileManager.default.isExecutableFile(atPath: repo.appending(path: name).path))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: changed.path)
        let later = try await manager.changes(record.id, run: nil)
        let update = try ChangeRetrieval(result: later, root: repo, drafts: [:], key: record.id, position: 1, storage: scratch)
        try update.apply(["draft.txt"], latest: later, drafts: [:])
        #expect(!FileManager.default.isExecutableFile(atPath: repo.appending(path: "draft.txt").path))
    }
}

extension RunWorktreeTests {
    @Test func directNestedRepositoryReview() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let child = repo.appending(path: "nested")
        try await git("init", "-q", "nested")
        try write("before\n", "nested/file")
        try await git("add", "file", in: child)
        try await git("commit", "-qm", "nested", in: child)
        try await git("add", "nested")
        let start = await DirectComparison.begin(root: repo)
        try write("after\n", "nested/file")
        let review = await start.review(reported: ["nested/file"])
        let change = try #require(review.changes.first)
        #expect(change.path == "nested/file" && change.isReported)
        #expect(change.before == .text("before\n"))
        #expect(change.after == .text("after\n"))
        try RunRevertPlan.make(for: change, root: repo).apply(root: repo)
        #expect(read("nested/file", in: repo) == "before\n")
    }

    @Test func failedFinalComparisonLeavesReviewCard() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let start = await DirectComparison.begin(root: repo)
        try await git("init", "-q", "new")
        try write("new", "new/file")
        let review = await start.review()
        #expect(review.changesUnavailable && !review.isTruncated)
        var chat = ChatSession(id: "chat:1", title: "test", provider: .claude)
        chat.send(ChatDraft(text: "edit"))
        chat.apply(.turnCompleted(summary: nil, usage: nil))
        chat.addReview(changes: review.changes, changesUnavailable: review.changesUnavailable)
        #expect(chat.reviews.first?.changesUnavailable == true)
        #expect(chat.run.badge == .review)
    }

    @Test func lfsPointersNeverRestoredOrRetrieved() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let pointer = "version https://git-lfs.github.com/spec/v1\noid sha256:" + String(repeating: "a", count: 64) + "\nsize 5000\n"
        try write(pointer, "logo.png")
        let start = await DirectComparison.begin(root: repo)
        try FileManager.default.removeItem(at: repo.appending(path: "logo.png"))
        let review = await start.review()
        let change = try #require(review.changes.first)
        #expect(change.path == "logo.png" && change.before == .unavailable)
        #expect(RunRevertPlan.make(for: change, root: repo).action() == nil)
        let record = try await prepare()
        try write(pointer, "logo.png", in: record.folder)
        let result = try await manager.changes(record.id, run: nil)
        #expect(result.skipped == 1 && result.files["logo.png"] == nil)
    }

    @Test func directBatchManyFiles() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        for i in 0..<2_000 { try write("old \(i)\n", "file-\(i)") }
        let start = await DirectComparison.begin(root: repo)
        for i in 0..<2_000 { try write("new \(i)\n", "file-\(i)") }
        try write("", "empty")
        try write("no newline", "no-newline")
        try write("a\0b\nc", "binary")
        let clock = ContinuousClock()
        let began = clock.now
        let review = await start.review()
        print("2,000 modified files and three additions reviewed in \(began.duration(to: clock.now))")
        #expect(review.changes.count == 2_003)
        let files = Dictionary(uniqueKeysWithValues: review.changes.map { ($0.path, $0) })
        #expect(files["empty"]?.after == .text(""))
        #expect(files["no-newline"]?.after == .text("no newline"))
        #expect(files["binary"]?.after == .unavailable)
        #expect((0..<2_000).allSatisfy { i in
            let file = files["file-\(i)"]
            return file?.before == .text("old \(i)\n") && file?.after == .text("new \(i)\n")
        })
    }
}
