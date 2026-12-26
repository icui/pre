import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

/// The managed worktrees a host keeps, reviewing what a run changed and retrieving files,
/// offline with real Git.
@MainActor
@Suite("Managed worktrees", .serialized)
struct ManagedWorktreeTests {
    private let scratch: URL
    private let repo: URL

    init() throws {
        scratch = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "pre managed worktrees \(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        repo = scratch.appending(path: "my project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    }

    private let project = UUID()
    private var records: String { FileNode.canonical(scratch).path + "/records" }
    private var manager: ManagedWorktrees { manager(of: project) }

    private func manager(of project: UUID) -> ManagedWorktrees {
        ManagedWorktrees(project: project, checkout: FileNode.canonical(repo).path, container: records, git: GitSnapshot.runner)
    }

    /// A copy of the repository as Pre Server makes one, with its record kept apart.
    private func prepare(_ label: String = "build") async throws -> RunWorktree {
        let id = UUID().uuidString.lowercased(), root = manager.checkout, git = GitSnapshot.runner
        let path = FileNode.canonical(scratch).path + "/copies/" + id
        for folder in [records, (path as NSString).deletingLastPathComponent] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        let head = try await GitSnapshot.head(repo)
        let index = try await GitBaselines.indexTree(at: root, head: head, git: git)
        let working = try await GitBaselines.workingTree(at: root, head: head, untracked: .all, git: git)
        let baseline = try await GitBaselines.commit(index: index, working: working, head: head, branch: nil, in: root, git: git)
        try await GitBaselines.checkOut(baseline.snapshot, from: root, at: path, unbornBranch: ManagedWorktrees.standInBranch(id),
                                        lockReason: "test", git: git)
        let record = RunWorktree(id: id, project: project, path: path, state: records + "/" + id, baseline: baseline,
                                 created: ManagedWorktrees.now(), label: label)
        try manager.add(record)
        return record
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

    @Test func runOnPreferenceIsKeptAndNewWorktreesStartWithIt() throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        let host = TaskHost.remote(id: UUID(), name: "Builder")
        let folder = scratch.appending(path: "main"), other = scratch.appending(path: "side")
        var store = RunDestinationStore()
        #expect(store.preference(for: folder) == RunDestinationPreference())
        store.set(RunDestinationPreference(host: host), for: folder)
        let file = scratch.appending(path: "RunDestinations.json")
        try store.save(to: file)
        #expect(RunDestinationStore.load(from: file).preference(for: folder).host == host)

        store.startWorktree(at: other, from: folder)
        #expect(store.preference(for: other).host == host)
        store.set(RunDestinationPreference(), for: other)
        #expect(store.preference(for: folder).host == host)
    }

    @Test func cleanupLeavesEverythingWorthKeeping() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let modified = try await prepare("modified")
        let committed = try await prepare("committed"), leased = try await prepare("leased"), idle = try await prepare("idle")
        try write("edit\n", "new file.txt", in: modified.folder)
        try await git("commit", "-q", "-am", "work", in: committed.folder)
        // A process outside the app holds this one, as a shell on a host does.
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        holder.arguments = ["-c", "import fcntl,sys; f=open(sys.argv[1],'a'); fcntl.flock(f,fcntl.LOCK_SH); print('held',flush=True); sys.stdin.read()", leased.state + ".lock"]
        let input = Pipe(), output = Pipe()
        holder.standardInput = input
        holder.standardOutput = output
        try holder.run()
        _ = output.fileHandleForReading.availableData

        for record in [modified, committed, leased] {
            #expect(await !cleanupRemoves(record), "\(record.label) should survive cleanup")
            #expect(record.exists && manager.record(record.id) != nil)
        }
        // Being in use stops even a confirmed removal.
        await #expect(throws: ManagedWorktreeError.inUse(leased.id)) { try await manager.remove(leased.id, discardingChanges: true) }
        #expect(await cleanupRemoves(idle))
        #expect(!idle.exists)
        // The lease goes with its holder, however it ends.
        holder.terminate()
        holder.waitUntilExit()
        #expect(await cleanupRemoves(leased))
        #expect(await manager.statuses().filter(\.isDisposable).isEmpty)
        try await manager.remove(modified.id, discardingChanges: true)
        #expect(!modified.exists)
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

    @Test func oneOfTwoAttachedRunsEndingLeavesTheOther() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let record = try await prepare()
        let first = ProcessRunID(), second = ProcessRunID()
        var leases = [first: try manager.begin(first, label: "build", in: record.id), second: try manager.begin(second, label: "test", in: record.id)]
        let running = Process()
        running.executableURL = URL(fileURLWithPath: "/bin/sh")
        running.arguments = ["-c", "read line; pwd -P > where.txt; cat staged.txt >> where.txt"]
        running.currentDirectoryURL = record.folder
        let input = Pipe()
        running.standardInput = input
        try running.run()

        manager.end(first, in: record.id)
        leases[first] = nil
        #expect(await !cleanupRemoves(record))
        let status = try #require(await manager.statuses().first)
        #expect(status.inUse && status.uses.map(\.run) == [first, second])
        #expect(status.uses[0].ended != nil && status.uses[1].ended == nil)
        input.fileHandleForWriting.write(Data("go\n".utf8))
        running.waitUntilExit()
        #expect(read("where.txt", in: record.folder) == "\(WorktreeFiles.canonical(record.path)!)\nstaged\n")
        manager.end(second, in: record.id)
        leases[second] = nil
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
        let stranger = manager(of: UUID())
        #expect(stranger.records().isEmpty)
        await #expect(throws: ManagedWorktreeError.unknown(record.id)) { try await stranger.remove(record.id, discardingChanges: true) }

        let file = URL(fileURLWithPath: record.state + ".json")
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

}

extension ManagedWorktreeTests {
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

extension ManagedWorktreeTests {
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

extension ManagedWorktreeTests {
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

extension ManagedWorktreeTests {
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

    @Test func savedRunKeepsExecutableChanges() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let record = try await prepare()
        let id = ProcessRunID()
        let lease = try manager.begin(id, label: "task", in: record.id)
        defer { withExtendedLifetime(lease) {} }
        let path = "scripts/deploy.sh"
        let script = record.folder.appending(path: path)
        let changed = record.folder.appending(path: "draft.txt")
        try write("echo done\n", path, in: record.folder)
        for file in [script, changed] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        try await manager.saveResult(id, in: record.id)
        manager.end(id, in: record.id)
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

extension ManagedWorktreeTests {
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

    @Test func retrievalBatchesHostEdits() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await git("init", "-q", "-b", "main")
        for i in 0..<100 { try write("before \(i)\n", "\(i).txt") }
        try await git("add", ".")
        let base = try await git("write-tree").trimmingCharacters(in: .whitespacesAndNewlines)
        for i in 0..<100 { try write("after \(i)\n", "\(i).txt") }
        try write(String(repeating: "x", count: 1_048_577), "large")
        try await git("add", ".")
        let tree = try await git("write-tree").trimmingCharacters(in: .whitespacesAndNewlines)
        actor Calls {
            var count = 0
            func record() { count += 1 }
        }
        let calls = Calls()
        let runner = GitRunner { directory, arguments, environment, stdin in
            if arguments.first == "cat-file" { await calls.record() }
            return try await GitSnapshot.runner.data(arguments, in: directory, environment: environment, stdin: stdin)
        }
        let result = try await GitBaselines.changes(from: base, to: tree, in: repo.path, git: runner)
        #expect(await calls.count == 2)
        #expect(result.files.count == 100)
        #expect(result.files["42.txt"]?.after == Data("after 42\n".utf8))
        #expect(result.omitted == [.init(path: "large", reason: .tooLarge)])
    }

    @Test func largeRetrievalsArriveInBatches() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let record = try await prepare()
        // Four 700 KB files need several batches; 17 more go past the total.
        for i in 10..<14 { try write(String(repeating: "\(i)", count: 350_000), "big-\(i)", in: record.folder) }
        try write("small\n", "z-last", in: record.folder)
        let first = try await manager.changesBatch(record.id, run: nil, after: nil)
        let cursor = try #require(first.next)
        #expect(first.files.count == 2)
        // An edit after the first batch doesn't reach the later ones.
        try write("edited\n", "z-last", in: record.folder)
        let second = try await manager.changesBatch(record.id, run: nil, after: cursor)
        #expect(second.revision == first.revision && second.files["z-last"]?.after == Data("small\n".utf8) && second.next == nil)

        for i in 14..<31 { try write(String(repeating: "\(i)", count: 500_000), "big-\(i)", in: record.folder) }
        let all = try await manager.changes(record.id, run: nil)
        #expect(all.next == nil && all.files["z-last"]?.after == Data("edited\n".utf8))
        #expect(all.files.values.reduce(0) { $0 + ($1.before?.count ?? 0) + ($1.after?.count ?? 0) } <= WorktreeChanges.maxTotalBytes)
        #expect(!all.omitted.isEmpty && all.omitted.allSatisfy { $0.reason == .overLimit })
        #expect(all.files.count + all.omitted.count == 22)
    }

    @Test func privateKeysAreCopiedOnlyWhenApproved() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let record = try await prepare()
        // Split so this file never reads as a key itself.
        let begin = "-----BEGIN PRIVATE " + "KEY-----", data = String(repeating: "MIIEvQIBADANBgkq", count: 4)
        let key = "\(begin)\n\(data)\n"
        try write(key, "notes.txt", in: record.folder)
        try write("{\"private_key\": \"\(begin)\\n\(data)\\n\"}", "service.json", in: record.folder)
        try write(key, "server.pem", in: record.folder)
        try write("if text.contains(\"\(begin)\") { return true }\n", "check.swift", in: record.folder)
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: record.path + "/.ssh"), withIntermediateDirectories: true)
        try write(key, ".ssh/other", in: record.folder)

        let held = try await manager.changes(record.id, run: nil)
        #expect(Set(held.files.keys) == ["check.swift"])
        #expect(Dictionary(uniqueKeysWithValues: held.omitted.map { ($0.path, $0.reason) })
            == [".ssh/other": .path, "notes.txt": .privateKey, "server.pem": .secretName, "service.json": .privateKey])

        let approved: Set = ["notes.txt", "server.pem", ".ssh/other"]
        let result = try await manager.changes(record.id, run: nil, approved: approved)
        #expect(Set(result.files.keys) == ["check.swift", "notes.txt", "server.pem"])
        #expect(Set(result.omitted.map(\.path)) == [".ssh/other", "service.json"])
        let review = try ChangeRetrieval(result: result, root: repo, drafts: [:], key: record.id, position: 0, approved: approved, storage: scratch)
        try review.apply(["notes.txt", "server.pem"], latest: result, drafts: [:])
        #expect(try Data(contentsOf: repo.appending(path: "notes.txt")) == Data(key.utf8))
        #expect(try Data(contentsOf: repo.appending(path: "server.pem")) == Data(key.utf8))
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
        #expect(result.omitted == [.init(path: "logo.png", reason: .lfs)] && result.files["logo.png"] == nil)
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

private extension RunWorktree {
    var folder: URL { URL(fileURLWithPath: path, isDirectory: true) }
}
