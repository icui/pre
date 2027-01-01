import Combine
import EditorCore
import Foundation
import PreCore
import PreHostClient
@testable import PreHostUI
@testable import PreServer
import Testing

/// What a window does with branches' worktrees on a host, against a real `ServerOwner` in a scratch home.
@MainActor @Suite struct HostBranchSyncTests {
    typealias Answer = HostBranchReview.Answer

    @MainActor final class Setup {
        let home: String, repo: URL, owner: ServerOwner, hosts: HostsModel, sync: HostBranchSync, changes = HostBranchChanges()
        let host = ExecutionHostProfile(name: "Scratch", address: .manual(user: "u", host: "h", port: 22, identityFile: "/k"))
        var drafts: Set<String> = []
        /// Whether the workspace has the host chosen.
        var choosesHost = false
        /// What was offered, in order, and how to answer. Anything unexpected is declined.
        var offered: [[Answer]] = [], questions: [String] = []
        var answers: [(HostBranchReview) -> Answer?] = [], replies: [HostBranchQuestion.Answer] = []
        var notices: [String] = [], chats: [(place: HostBranchPlace, prompt: String)] = []
        private var watching: Set<AnyCancellable> = []

        init() async throws {
            home = try #require(WorktreeFiles.canonical(FileManager.default.temporaryDirectory.path)) + "/bs-" + UUID().uuidString.prefix(8)
            repo = URL(fileURLWithPath: home + "/app")
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            let runtime = try RuntimeDirectory.prepare(home: home), line = SocketTransport(path: runtime.socketPath)
            owner = try #require(try ServerOwner.start(runtime: runtime, home: home, release: line.artifact.release))
            let folder = URL(fileURLWithPath: home + "/support")
            hosts = HostsModel(listURL: folder.appending(path: "hosts.json"), backend: ScratchBackend(line), localTarget: nil)
            hosts.add(host)
            sync = HostBranchSync(hosts: hosts, git: .system, projects: folder.appending(path: "projects.json"))
            sync.openChat = { [unowned self] in chats.append(($0, $1)) }
            // Delivered after the change, as a view would see it.
            sync.$review.compactMap { $0 }.receive(on: DispatchQueue.main).sink { [unowned self] review in
                MainActor.assumeIsolated {
                    offered.append(review.offers)
                    let answer = answers.isEmpty ? nil : answers.removeFirst()(review)
                    if let answer { #expect(review.offers.contains(answer) && review.canChoose(answer)) }
                    review.finish(answer)
                }
            }.store(in: &watching)
            sync.$question.compactMap { $0 }.receive(on: DispatchQueue.main).sink { [unowned self] question in
                MainActor.assumeIsolated {
                    questions.append(question.title + "\n" + question.message)
                    question.finish(replies.isEmpty ? .declined : replies.removeFirst())
                }
            }.store(in: &watching)
            sync.$notice.compactMap { $0 }.sink { [unowned self] notice in MainActor.assumeIsolated { notices.append(notice.title + "\n" + notice.message) } }.store(in: &watching)
            try await git("init", "--quiet", "--initial-branch=main")
            try await git("config", "user.name", "Person")
            try await git("config", "user.email", "person@example.com")
            try await git("config", "commit.gpgsign", "false")
            for (path, text) in [".gitignore": "*.log\n", "a.txt": "a\n", "b.txt": "b\n"] { try write(text, path) }
            try await git("add", "-A")
            try await git("commit", "--quiet", "-m", "Initial")
        }

        var context: HostBranchContext { context(at: repo) }

        func context(at repo: URL, isBusy: Bool = false, holder: @escaping (String) -> HostBranchContext? = { _ in nil }) -> HostBranchContext {
            let service = HostGitService(root: repo) { [repo] arguments, stdin, environment in
                await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/git", arguments: arguments, workingDirectory: repo, environmentAdditions: environment, stdin: stdin))
            }
            return HostBranchContext(root: repo, service: service, defaultBranch: "main", gitHost: choosesHost ? host.id : nil, drafts: { [unowned self] in drafts },
                                     isBusy: { isBusy }, holder: holder)
        }

        func end() {
            watching = []
            owner.shutdown()
            try? FileManager.default.removeItem(atPath: home)
        }

        @discardableResult func git(_ args: String..., at folder: String? = nil) async throws -> String {
            let output = await ProcessRunner.shared.run(ProcessRequest(
                executable: "/usr/bin/git", arguments: Array(args), workingDirectory: folder.map { URL(fileURLWithPath: $0) } ?? repo,
                environmentAdditions: ["GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@t"]))
            guard output.outcome.isSuccess else { throw ServerFailure.git(message: output.stderrText) }
            return output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func head(_ rev: String = "HEAD", at folder: String? = nil) async throws -> String { try await git("rev-parse", rev, at: folder) }

        func write(_ text: String, _ path: String, at folder: String? = nil) throws {
            let url = (folder.map { URL(fileURLWithPath: $0) } ?? repo).appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        func read(_ path: String, at folder: String? = nil) -> String? { try? String(contentsOfFile: (folder ?? repo.path) + "/" + path, encoding: .utf8) }

        func commit(_ text: String, _ path: String, at folder: String? = nil) async throws {
            try write(text, path, at: folder)
            try await git("add", "-f", "--", path, at: folder)
            try await git("commit", "--quiet", "-m", "Edit " + path, at: folder)
        }

        /// A run's worktree, or nil when it waits or was declined. The connection isn't kept.
        func prepare(_ answers: (HostBranchReview) -> Answer?...) async throws -> HostBranchSync.Ready? {
            offered = []
            self.answers = answers
            do {
                let ready = try await sync.prepare(on: host, for: .task("Build"), context)
                ready.connection.close()
                #expect(self.answers.isEmpty)
                return ready
            } catch is CancellationError { return nil }
        }

        /// Approved and run once. Returns the worktree of the branch checked out here.
        func start() async throws -> String { try #require(try await prepare({ _ in .approve })).path }

        func status(_ branch: String = "main") -> BranchWorktreeStatus? { sync.status(of: branch, root: repo, host: host.id) }
        func standing(_ branch: String = "main") -> HostBranchStanding? { sync.standing(of: branch, root: repo, host: host.id) }
    }

    private func message(_ body: () async throws -> Void) async -> String {
        do { try await body() } catch { return error.localizedDescription }
        return ""
    }

    /// Another device with a clone in a folder of another name, and its own approvals. `answer` is for the approval.
    private func other(_ s: Setup, _ name: String, _ answer: @escaping (HostBranchReview) -> Void) async throws -> HostBranchSync.Ready {
        let clone = URL(fileURLWithPath: s.home + "/" + name)
        try await s.git("clone", "--quiet", s.repo.path, clone.path)
        let device = HostBranchSync(hosts: s.hosts, git: .system, projects: URL(fileURLWithPath: s.home + "/\(name)-support/projects.json"))
        #expect(try device.approvedHosts(root: clone).isEmpty)
        var asked = 0
        let watcher = device.$review.compactMap { $0 }.receive(on: DispatchQueue.main).sink { review in
            MainActor.assumeIsolated {
                asked += 1
                answer(review)
                review.finish(asked < 4 ? .approve : nil)
            }
        }
        defer { watcher.cancel() }
        let ready = try await device.prepare(on: s.host, for: .task("Test"), s.context(at: clone))
        ready.connection.close()
        return ready
    }

    @Test func devicesShareAProjectOrKeepItSeparate() async throws {
        let s = try await Setup()
        defer { s.end() }
        // First parents lead to the same commit whatever was merged in.
        try await s.git("switch", "--quiet", "--orphan", "docs")
        try await s.commit("docs", "docs.txt")
        try await s.git("switch", "--quiet", "main")
        try await s.git("merge", "--quiet", "--allow-unrelated-histories", "-m", "Merge docs", "docs")
        let first = try #require(try await s.prepare({ #expect($0.options?.matches == []); return .approve }))
        #expect(first.path == s.home + "/worktrees/app/main")
        try await s.commit("from host", "b.txt", at: first.path)

        let shared = try await other(s, "tablet") {
            #expect($0.project == first.worktree.workspace && $0.folder == "~/worktrees/app" && $0.isFolderFixed)
        }
        #expect(shared.path == first.path && shared.worktree == first.worktree)
        let hostHead = try await s.head(at: first.path)
        #expect(try await s.head(at: s.home + "/tablet") == hostHead)

        // Its own folder, even when it first asks for the one in use.
        var problems: [String?] = []
        let fork = try await other(s, "fork") {
            problems.append($0.problem)
            $0.project = nil
            #expect($0.folder == (problems.count == 1 ? "~/worktrees/fork" : "~/worktrees/app"))
            $0.folder = problems.count == 1 ? "~/worktrees/app" : "~/worktrees/fork"
        }
        #expect(problems.count == 2 && problems[1]?.contains("Another project") == true)
        #expect(fork.path == s.home + "/worktrees/fork/main" && fork.worktree.workspace != first.worktree.workspace)
    }

    @Test func foldersForWorktreesCanBeChanged() async throws {
        let s = try await Setup()
        defer { s.end() }
        let device = try await s.hosts.backend.open(s.host, workspace: s.hosts.list.device) { _ in }
        defer { device.close() }
        #expect(await message { try await device.setWorktreeLocation(s.repo.path) }.contains("inside the Git repository"))
        #expect(try await device.setWorktreeLocation(s.home + "/big/").location == "~/big")
        let main = try #require(try await s.prepare({ #expect($0.folder == "~/big/app"); return .approve }))

        await s.sync.manage(s.context)
        let management = try #require(s.sync.management)
        await s.sync.load(management)
        #expect(management.sections.first?.folder == "~/big/app")
        await s.sync.changeFolder("~/else", management, on: s.host)
        #expect(management.sections.first?.folder == "~/else" && s.notices.isEmpty)
        // What's there stays and is still used. Only a new one goes to the new folder.
        #expect(try await s.prepare()?.path == main.path)
        try await s.git("switch", "--quiet", "-c", "topic")
        #expect(try await s.prepare()?.path == s.home + "/else/topic")
        await s.sync.load(management)
        #expect(management.sections.first?.entries?.map(\.id) == ["main", "topic"])
    }

    @Test func decliningAnotherFolderKeepsTheProject() async throws {
        let s = try await Setup()
        defer { s.end() }
        // The original comes first by folder, and this is a fork kept apart from it.
        _ = try await other(s, "app-original") { $0.folder = "~/a/app" }
        let main = try #require(try await s.prepare({ $0.project = nil; $0.folder = "~/b/app"; return .approve }))
        try await s.git("init", "--quiet", s.home + "/b")
        try await s.git("switch", "--quiet", "-c", "topic")

        var problem: String?
        let declined = try await s.prepare({
            problem = $0.problem
            #expect($0.project == main.worktree.workspace && $0.folder == "~/b/app" && !$0.isFolderFixed)
            return nil
        })
        #expect(declined == nil && problem?.contains("inside the Git repository") == true)
        await s.sync.manage(s.context)
        let management = try #require(s.sync.management)
        await s.sync.load(management)
        #expect(management.sections.first?.folder == "~/b/app" && management.sections.first?.entries?.map(\.id) == ["main"])

        let topic = try #require(try await s.prepare({ $0.folder = "~/c/app"; return .approve }))
        #expect(topic.path == s.home + "/c/app/topic" && topic.worktree.workspace == main.worktree.workspace)
    }

    @Test func nothingIsSentBeforeItsApproved() async throws {
        let s = try await Setup()
        defer { s.end() }
        #expect(try await s.prepare() == nil)
        #expect(s.offered == [[.approve]])
        #expect(!FileManager.default.fileExists(atPath: s.home + "/.pre/projects") || s.status() == nil)
        // A folder the host can't use is asked about again, with why.
        try s.write("", "taken", at: s.home)
        var problem: String?
        let made1 = try await s.prepare({
            let offered = $0.folder
            #expect(offered == "~/worktrees/app")
            $0.folder = "worktrees"
            let isAccepted = $0.canChoose(.approve)
            #expect(!isAccepted)
            $0.folder = "~/taken"
            return .approve
        }, {
            problem = $0.problem
            $0.folder = "~/work/app"
            return .approve
        })
        let ready = try #require(made1)
        #expect(problem?.isEmpty == false && ready.path == s.home + "/work/app/main" && ready.notice == nil && ready.branch == "main")
        #expect(try await s.prepare() != nil && s.offered.isEmpty)
    }

    @Test func beforeARunLocalEditsAreCommittedOrLeftOut() async throws {
        let s = try await Setup()
        defer { s.end() }
        let path = try await s.start()
        try s.write("edit\n", "a.txt")
        try s.write("new\n", "new.txt")
        #expect(try await s.prepare() == nil)
        #expect(s.offered == [[.commitAndRun, .runCommitted]])
        let without = try #require(try await s.prepare({ _ in .runCommitted }))
        #expect(without.notice == "Uncommitted edits on this device aren’t included." && s.read("a.txt", at: path) == "a\n")
        let made2 = try await s.prepare({
            #expect(!$0.canChoose(.commitAndRun))
            $0.message = "Here"
            return .commitAndRun
        })
        _ = try #require(made2)
        #expect(s.read("a.txt", at: path) == "edit\n" && s.read("new.txt", at: path) == "new\n")
        #expect(try await s.head() == s.head(at: path))
        #expect(try await s.git("log", "-1", "--format=%s") == "Here")

        // Uncommitted there with nothing new here: it runs as it is, whatever is edited here.
        try s.write("there\n", "b.txt", at: path)
        #expect(try await s.prepare()?.notice == nil)
        try s.write("again\n", "a.txt")
        let ready = try #require(try await s.prepare())
        #expect(s.offered.isEmpty && ready.notice?.contains("“main” on Scratch has uncommitted edits") == true)
    }

    @Test func uncommittedFilesMoveToTheChosenHost() async throws {
        let s = try await Setup()
        defer { s.end() }
        s.choosesHost = true
        let path = try await s.start(), head = try await s.head()
        func changes() async throws -> [GitChange] { try await s.context.service.status().changes }
        try s.write("edit\n", "a.txt")
        try s.write("new\n", "deep/er/new.txt")
        try s.write("staged\n", "staged.txt")
        try await s.git("add", "staged.txt")
        try await s.git("rm", "--quiet", "b.txt")
        // Another edit there stays.
        try s.write("there\n", "own.txt", at: path)
        await s.sync.moveEdits(try await changes(), to: s.host, s.context)
        #expect(s.notices.isEmpty)
        #expect(try await s.git("status", "--porcelain") == "")
        #expect(try await s.head() == head)
        #expect(try await s.head(at: path) == head)
        #expect(s.read("a.txt") == "a\n" && s.read("b.txt") == "b\n" && !FileManager.default.fileExists(atPath: s.repo.path + "/deep"))
        #expect(s.read("a.txt", at: path) == "edit\n" && s.read("deep/er/new.txt", at: path) == "new\n" && s.read("staged.txt", at: path) == "staged\n")
        #expect(s.read("b.txt", at: path) == nil && s.read("own.txt", at: path) == "there\n" && s.status()?.changedFiles == 5)

        // The host's own version, also an ignored one, is never written over, and then nothing moves.
        try s.write("ignored\n", "x.log", at: path)
        try s.write("mine\n", "a.txt")
        try s.write("mine\n", "fine.txt")
        await s.sync.moveEdits(try await changes(), to: s.host, s.context)
        #expect(s.notices.count == 1 && s.notices.last?.contains("a.txt") == true && s.notices.last?.contains("Nothing was moved") == true)
        #expect(s.read("a.txt") == "mine\n" && s.read("a.txt", at: path) == "edit\n" && s.read("fine.txt", at: path) == nil)
        // Only one of them, and unsaved edits wait.
        s.drafts = ["fine.txt"]
        await s.sync.moveEdits(try await changes().filter { $0.path == "fine.txt" }, to: s.host, s.context)
        #expect(s.notices.count == 2 && s.notices.last?.contains("unsaved") == true)
        s.drafts = []
        await s.sync.moveEdits(try await changes().filter { $0.path == "fine.txt" }, to: s.host, s.context)
        #expect(s.notices.count == 2 && s.read("fine.txt") == nil && s.read("fine.txt", at: path) == "mine\n" && s.read("a.txt") == "mine\n")

        // The same file on both sides, as after a lost reply, only goes from here.
        try s.write("edit\n", "a.txt")
        await s.sync.moveEdits(try await changes(), to: s.host, s.context)
        #expect(s.notices.count == 2 && s.read("a.txt") == "a\n" && s.read("a.txt", at: path) == "edit\n")

        // The disk has the last commit's version again, so the edit is only staged.
        try s.write("staged\n", "b.txt")
        try await s.git("add", "b.txt")
        try s.write("b\n", "b.txt")
        await s.sync.moveEdits(try await changes(), to: s.host, s.context)
        #expect(s.notices.count == 3 && s.notices.last?.contains("only staged: b.txt") == true)
        #expect(try await s.git("show", ":b.txt") == "staged")
    }

    @Test func beforeARunEditsMoveToTheChosenHost() async throws {
        let s = try await Setup()
        defer { s.end() }
        s.choosesHost = true
        let path = try await s.start(), head = try await s.head()
        try s.write("edit\n", "a.txt")
        #expect(try await s.prepare({ _ in .moveAndRun })?.hostFiles == ["a.txt"])
        #expect(s.offered == [[.moveAndRun, .runCommitted]])
        #expect(s.read("a.txt") == "a\n" && s.read("a.txt", at: path) == "edit\n")
        #expect(try await s.head() == head)
        #expect(try await s.head(at: path) == head)
        // Commits on both sides are only combined there.
        try await s.git("commit", "--quiet", "-am", "There", at: path)
        try await s.commit("here\n", "b.txt")
        #expect(try await s.prepare() == nil)
        #expect(s.offered == [[.mergeLocalIntoHost, .resetHost]])
    }

    @Test func beforeARunTheHostsCommitsComeFirst() async throws {
        let s = try await Setup()
        defer { s.end() }
        let path = try await s.start()
        // Ahead there with edits on both sides. Its commits come here, and only then is anything asked. Nothing is, as it has edits.
        try await s.commit("there\n", "a.txt", at: path)
        try s.write("dirty\n", "b.txt", at: path)
        try s.write("mine\n", "mine.txt")
        #expect(try await s.prepare() != nil)
        #expect(s.offered.isEmpty)
        #expect(try await s.head() == s.head(at: path))
        #expect(s.read("a.txt") == "there\n" && s.read("mine.txt") == "mine\n")

        // Files in the way are named, unsaved ones too, and Commit & Run isn't offered.
        try await s.commit("there 2\n", "a.txt", at: path)
        let before = try await s.head()
        s.drafts = ["a.txt"]
        let unsaved = await message { _ = try await s.prepare() }
        #expect(unsaved.contains("a.txt") && unsaved.contains("Nothing was changed"))
        s.drafts = []
        try s.write("mine\n", "a.txt")
        #expect(await message { _ = try await s.prepare() }.contains("a.txt"))
        #expect(s.offered.isEmpty && s.read("a.txt") == "mine\n" && s.standing()?.blocking == ["a.txt"])
        #expect(try await s.head() == before)
        // Clean there now: brought first, then the edits here are asked about.
        try s.write("there\n", "a.txt")
        try await s.git("checkout", "--", "b.txt", at: path)
        #expect(try await s.prepare({ _ in .runCommitted }) != nil)
        #expect(s.offered == [[.commitAndRun, .runCommitted]] && s.read("a.txt") == "there 2\n")
    }

    @Test func hostEditsAndLocalCommitsDivergeAndTheRunWaits() async throws {
        let s = try await Setup()
        defer { s.end() }
        let path = try await s.start(), before = try await s.head()
        try s.write("there\n", "a.txt", at: path)
        try await s.commit("here\n", "b.txt")
        try s.write("uncommitted\n", "mine.txt")
        let local = try await s.head()

        let made3 = try await s.prepare({
            guard case .localCommits(let commits, .uncommittedEdits, let changes) = $0.kind else { return nil }
            #expect(commits == ["Edit b.txt"] && changes?.entries.map(\.path) == ["a.txt"])
            return .runAsItIs
        })
        let asItIs = try #require(made3)
        #expect(s.offered == [[.commitOnHost, .runAsItIs]] && asItIs.notice == "Your latest commit isn’t included: Edit b.txt")
        #expect(try await s.head(at: path) == before)

        // Committed there, both tips stay, and the run waits for one of three choices.
        let waited4 = try await s.prepare({
            $0.message = "There"
            return .commitOnHost
        }, { _ in nil })
        #expect(waited4 == nil)
        #expect(s.offered == [[.commitOnHost, .runAsItIs], [.mergeHostIntoLocal, .mergeLocalIntoHost, .resetHost]])
        let there = try await s.head(at: path)
        #expect(try await s.head() == local && there != before)
        #expect(try await s.git("log", "-1", "--format=%an %s", at: path) == "Person There")
        #expect(s.standing()?.relation == .diverged && s.standing()?.localCommits == ["Edit b.txt"] && s.standing()?.hostCommits == ["There"])
        #expect(try await s.prepare({ _ in nil }) == nil)
        #expect(s.offered == [[.mergeHostIntoLocal, .mergeLocalIntoHost, .resetHost]])

        // Then the merge is made there, comes here, and the run goes on.
        let ready = try #require(try await s.prepare({ _ in .mergeLocalIntoHost }, { _ in .runCommitted }))
        #expect(ready.path == path && s.standing()?.relation == .equal)
        #expect(try await s.git("log", "-1", "--format=%P") == "\(there) \(local)")
        #expect(s.read("a.txt") == "there\n" && s.read("b.txt", at: path) == "here\n" && s.read("mine.txt") == "uncommitted\n")
    }

    @Test func aFailedCommitOnTheHostIsAskedAboutAgain() async throws {
        let s = try await Setup()
        defer { s.end() }
        let path = try await s.start()
        try s.write("there\n", "a.txt", at: path)
        try await s.commit("here\n", "b.txt")
        try s.write("#!/bin/sh\necho not today; exit 1\n", "hooks/pre-commit", at: s.home)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.home + "/hooks/pre-commit")
        try await s.git("config", "core.hooksPath", s.home + "/hooks", at: path)
        var output: String?
        let waited5 = try await s.prepare({
            $0.message = "There"
            return .commitOnHost
        }, {
            output = $0.output
            #expect($0.message == "There" && $0.problem != nil)
            $0.skipsHooks = true
            return .commitOnHost
        }, { _ in nil })
        #expect(waited5 == nil)
        #expect(output?.contains("not today") == true && s.offered.last == [.mergeHostIntoLocal, .mergeLocalIntoHost, .resetHost])
    }

    @Test func divergenceIsMergedHereOrDiscarded() async throws {
        let s = try await Setup()
        defer { s.end() }
        let path = try await s.start()
        try await s.commit("there\n", "a.txt", at: path)
        try await s.commit("here\n", "b.txt")
        let there = try await s.head(at: path), here = try await s.head()
        #expect(try await s.prepare({ _ in .mergeHostIntoLocal }) != nil)
        #expect(try await s.git("log", "-1", "--format=%P") == "\(here) \(there)")
        #expect(try await s.head() == s.head(at: path))

        // Reset says what's lost and changes nothing until it's confirmed.
        try await s.commit("there 2\n", "a.txt", at: path)
        try s.write("dirty\n", "b.txt", at: path)
        try await s.commit("here 2\n", "b.txt")
        let kept = try await s.head(at: path), local = try await s.head()
        await s.sync.resolve(.resetHost, "main", s.context, on: s.host)
        #expect(s.questions.count == 1 && s.questions[0].contains("1 commit") && s.questions[0].contains("Edit a.txt") && s.questions[0].contains("1 uncommitted file"))
        #expect(try await s.head(at: path) == kept && s.read("b.txt", at: path) == "dirty\n")
        s.replies = [.accepted]
        await s.sync.resolve(.resetHost, "main", s.context, on: s.host)
        #expect(try await s.head(at: path) == local && s.read("b.txt", at: path) == "here 2\n")
        #expect(s.status()?.isClean == true && s.standing()?.relation == .equal && s.notices.isEmpty)
    }

    @Test func diffsLoadWhenAskedForAndACommitComesHere() async throws {
        let s = try await Setup()
        defer { s.end() }
        let path = try await s.start(), place = HostBranchPlace(host: s.host.id, branch: "main")
        try s.write("there\n", "a.txt", at: path)
        try s.write("mine\n", "mine.txt")
        await s.sync.noteWorkEnded(s.context, on: s.host)
        #expect(s.status()?.changedFiles == 1 && s.sync.workEnded[s.host.id] == 1 && s.changes.lists.isEmpty)
        await s.changes.refresh("main", sync: s.sync, root: s.repo, host: s.host)
        #expect(s.changes.lists[place]?.entries.map(\.path) == ["a.txt"] && s.changes.change("a.txt", in: place) == nil)
        await s.changes.load("a.txt", in: "main", sync: s.sync, root: s.repo, host: s.host)
        let change = try #require(s.changes.change("a.txt", in: place))
        #expect(change.before == .text("a\n") && change.after == .text("there\n"))

        // Equal tips: the branch here follows at once.
        s.changes.signsOff = [place]
        await s.changes.commit("main", message: "There", sync: s.sync, context: s.context, host: s.host)
        #expect(s.changes.failures.isEmpty && s.changes.lists[place]?.entries.isEmpty == true)
        #expect(try await s.head() == s.head(at: path))
        #expect(try await s.git("log", "-1", "--format=%B").contains("Signed-off-by: Person"))
        #expect(s.read("a.txt") == "there\n" && s.read("mine.txt") == "mine\n" && s.standing()?.relation == .equal)

        // With a file here in the way, nothing moves and it's named.
        try s.write("there 2\n", "a.txt", at: path)
        try s.write("mine\n", "a.txt")
        await s.changes.refresh("main", sync: s.sync, root: s.repo, host: s.host)
        await s.changes.commit("main", message: "There 2", sync: s.sync, context: s.context, host: s.host)
        #expect(s.standing()?.relation == .remoteAhead && s.standing()?.blocking == ["a.txt"] && s.read("a.txt") == "mine\n")

        // With a commit here too, both tips stay.
        try await s.commit("mine\n", "a.txt")
        try s.write("there\n", "b.txt", at: path)
        let local = try await s.head()
        await s.changes.refresh("main", sync: s.sync, root: s.repo, host: s.host)
        await s.changes.commit("main", message: "There 3", sync: s.sync, context: s.context, host: s.host)
        #expect(try await s.head() == local && s.standing()?.relation == .diverged && s.notices.isEmpty)

        // Another branch here leaves those edits named only.
        try s.write("more\n", "b.txt", at: path)
        try await s.git("switch", "--quiet", "-c", "other")
        await s.sync.refresh(s.context, on: s.host)
        #expect(s.sync.otherEditedBranches(besides: "other", root: s.repo, host: s.host.id).map(\.branch) == ["main"])
    }

    @Test func aDivergedConflictIsResolvedWithAChat() async throws {
        let s = try await Setup()
        defer { s.end() }
        let path = try await s.start()
        try await s.commit("there\n", "a.txt", at: path)
        try await s.commit("here\n", "a.txt")
        let there = try await s.head(at: path), local = try await s.head()
        s.replies = [.accepted]
        #expect(try await s.prepare({ _ in .mergeLocalIntoHost }) == nil)
        #expect(s.chats.count == 1 && s.chats[0].place == HostBranchPlace(host: s.host.id, branch: "main") && s.chats[0].prompt.contains("- a.txt"))
        #expect(s.status()?.conflicts == ["a.txt"])
        #expect(try await s.head() == local)
        // The chat gets in while the merge is in progress.
        #expect(try await s.prepare()?.notice == "A merge is in progress in “main” on Scratch.")
        #expect(s.offered.isEmpty)
        try s.write("both\n", "a.txt", at: path)
        // So does a task that checks the resolution before anything is staged.
        let ready = try await s.sync.prepare(on: s.host, for: .task("Build"), s.context)
        let run = try await ready.connection.startTask(ready.worktree, task: RemoteTaskSpec(argv: ["true"]))
        var hasFinished = false
        ready.connection.onEvent = { if $0 == run.run.id, case .finished = $1 { hasFinished = true } }
        _ = try await ready.connection.call(.attach(run: run.run.id, after: 0))
        for _ in 0..<200 where !hasFinished { try await Task.sleep(for: .milliseconds(25)) }
        #expect(hasFinished)
        _ = try await ready.connection.call(.stop(run: run.run.id))
        ready.connection.close()
        await s.changes.refresh("main", sync: s.sync, root: s.repo, host: s.host)
        await s.changes.commit("main", message: "Merge", sync: s.sync, context: s.context, host: s.host)
        #expect(s.read("a.txt") == "both\n" && s.standing()?.relation == .equal)
        #expect(try await s.git("log", "-1", "--format=%P") == "\(there) \(local)")
    }

    @Test func mergeOffersDeletionAfterCommitButNotAbortOrUndo() {
        func snapshot(_ head: String, operation: GitOperation? = nil) -> GitWorkspace {
            GitWorkspace(root: URL(fileURLWithPath: "/repo"), status: GitStatus(branch: "main", oid: head),
                         canTrashUntracked: false, commits: [], branches: ["main", "feature"], operation: operation)
        }
        var merge = BranchMerge(source: "feature", target: "main")
        merge.phase = .needsCommit
        let pending = snapshot("before", operation: .merge)
        let before = snapshot("before"), after = snapshot("after")
        #expect(merge.refreshed(from: pending, to: before) == nil)
        let finished = merge.refreshed(from: pending, to: after)
        #expect(finished?.phase == .finished(head: "after", alreadyUpToDate: false))
        #expect(finished?.refreshed(from: after, to: before) == nil)
    }

    @Test func mergeReportsAStoppedCommitWithoutConflicts() async throws {
        let s = try await Setup()
        defer { s.end() }
        try await s.git("switch", "--quiet", "-c", "feature")
        try await s.commit("feature\n", "a.txt")
        try await s.git("switch", "--quiet", "main")
        try await s.commit("main\n", "b.txt")
        try s.write("#!/bin/sh\necho 'merge check failed' >&2\nexit 1\n", "hooks/pre-merge-commit", at: s.home)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.home + "/hooks/pre-merge-commit")
        try await s.git("config", "core.hooksPath", s.home + "/hooks")
        let phase = await s.sync.merge("feature", on: nil, s.context)
        #expect(phase == .needsCommit)
        #expect(s.notices.first?.contains("merge check failed") == true)
    }

    @Test func aMergeHappensOnTheChosenHost() async throws {
        let s = try await Setup()
        defer { s.end() }
        let main = try await s.start()
        try await s.git("switch", "--quiet", "-c", "feature")
        let feature = try #require(try await s.prepare()).path
        try s.write("feature\n", "new.txt", at: feature)
        try await s.git("switch", "--quiet", "main")
        let before = try await s.head()

        // Only uncommitted files there: nothing merges, and they're shown to commit.
        s.replies = [.accepted]
        #expect(await s.sync.merge("feature", on: s.host, s.context) == nil)
        #expect(s.questions.count == 1 && s.questions[0].contains("1 file there isn’t committed") && s.notices.isEmpty)
        #expect(s.sync.shown == HostBranchPlace(host: s.host.id, branch: "feature"))
        await s.changes.refresh("feature", sync: s.sync, root: s.repo, host: s.host)
        await s.changes.commit("feature", message: "Feature", sync: s.sync, context: s.context, host: s.host)
        #expect(try await s.head() == before)

        // Both sides end at the same commit, also with one the host's feature got elsewhere.
        try await s.commit("later\n", "b.txt", at: feature)
        try await s.commit("main\n", "main.txt")
        let phase = await s.sync.merge("feature", on: s.host, s.context)
        let merged = try await s.head()
        #expect(phase == .finished(head: merged, alreadyUpToDate: false) && s.questions.count == 1 && s.notices.isEmpty)
        #expect(try await s.head(at: main) == merged)
        #expect(s.read("new.txt") == "feature\n" && s.read("b.txt") == "later\n" && s.read("main.txt", at: main) == "main\n")
        #expect(await s.sync.merge("feature", on: s.host, s.context) == .finished(head: merged, alreadyUpToDate: true))

        // Uncommitted files on the target there wait for a commit.
        try s.write("edit\n", "a.txt", at: main)
        #expect(await s.sync.merge("feature", on: s.host, s.context) == nil)
        #expect(s.notices.count == 1 && s.notices[0].contains("“main” has uncommitted changes on Scratch"))
        try await s.git("checkout", "--quiet", "--", "a.txt", at: main)

        // A conflict stays there, and this device keeps its commit.
        try await s.commit("feature\n", "a.txt", at: feature)
        try await s.commit("main\n", "a.txt")
        let local = try await s.head()
        s.replies = [.accepted]
        #expect(await s.sync.merge("feature", on: s.host, s.context) == nil)
        #expect(s.chats.map(\.place) == [HostBranchPlace(host: s.host.id, branch: "main")] && s.chats[0].prompt.contains("merging feature into main"))
        #expect(try await s.head() == local)
        #expect(s.status()?.conflicts == ["a.txt"])
        #expect(try await s.git("status", "--porcelain") == "")
    }

    @Test func branchMenuChecksTheBaseAndRequiresASuccessfulHostListing() async throws {
        let s = try await Setup()
        defer { s.end() }
        _ = try await s.start()
        try await s.git("switch", "-qc", "feature")
        try await s.commit("feature", "feature.txt")
        let service = s.context.service
        let context = HostBranchContext(root: s.repo, service: service, mergeBaseBranch: "main", gitHost: s.host.id)
        var repo = GitWorkspace(root: s.repo, status: try await service.status(), canTrashUntracked: false,
                                commits: [], branches: ["main", "feature"])
        repo.baseRelation = await service.baseRelation(in: repo, configuredDefault: nil)
        #expect(repo.baseRelation?.hasBase == true)
        #expect(s.sync.mergeHostStatus(in: repo, on: s.host.id).mayHaveNewCommits)

        await s.sync.refresh(context, on: s.host)
        #expect(s.standing("main")?.relation == .equal)
        #expect(!s.sync.mergeHostStatus(in: repo, on: s.host.id).mayHaveNewCommits)

        let feature = try #require(try await s.prepare()).path
        try s.write("pending", "a.txt", at: feature)
        await s.sync.refresh(context, on: s.host)
        #expect(s.sync.mergeHostStatus(in: repo, on: s.host.id).hasUncommittedChanges)
        try await s.git("restore", "a.txt", at: feature)
        await s.sync.refresh(context, on: s.host)
        #expect(!s.sync.mergeHostStatus(in: repo, on: s.host.id).hasUncommittedChanges)

        s.owner.shutdown()
        await s.sync.refresh(context, on: s.host)
        #expect(s.sync.problem(root: s.repo, host: s.host.id) != nil)
        #expect(s.sync.mergeHostStatus(in: repo, on: s.host.id).mayHaveNewCommits)
    }

    @Test func anUnreachableHostNeverMergesOrDeletesHere() async throws {
        let s = try await Setup()
        defer { s.end() }
        _ = try await s.start()
        try await s.git("switch", "--quiet", "-c", "feature")
        try await s.commit("feature\n", "a.txt")
        try await s.git("switch", "--quiet", "main")
        let before = try await s.head()
        s.owner.shutdown()
        #expect(await s.sync.merge("feature", on: s.host, s.context) == nil)
        await s.sync.deleteBranch("feature", on: s.host, s.context)
        #expect(s.notices.count == 2 && s.questions.isEmpty)
        #expect(try await s.head() == before)
        #expect(try await s.git("branch", "--list", "feature").contains("feature"))
    }

    @Test func aBranchIsDeletedHereAndOnTheHostTogether() async throws {
        let s = try await Setup()
        defer { s.end() }
        _ = try await s.start()
        try await s.git("switch", "--quiet", "-c", "feature")
        try await s.commit("own\n", "own.txt")
        let path = try #require(try await s.prepare()).path
        try await s.commit("there\n", "there.txt", at: path)
        try s.write("edit\n", "a.txt", at: path)
        try await s.git("switch", "--quiet", "main")

        await s.sync.deleteBranch("feature", on: s.host, s.context)
        let asked = try #require(s.questions.last)
        #expect(["Edit own.txt", "Edit there.txt", "1 uncommitted file on Scratch"].allSatisfy { asked.contains($0) })
        #expect(s.read("a.txt", at: path) == "edit\n")
        #expect(try await s.git("branch", "--list", "feature").contains("feature"))

        s.replies = [.accepted]
        await s.sync.deleteBranch("feature", on: s.host, s.context)
        #expect(s.questions.count == 2 && s.notices.isEmpty && s.status("feature") == nil)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(try await s.git("branch", "--list", "feature") == "")
    }

    private func mergeInto(_ s: Setup, _ target: String = "main", on host: ExecutionHostProfile?) async -> BranchMerge? {
        await s.sync.mergeCurrent(into: target, on: host, s.context) {}
    }

    @Test func mergingIntoAnotherBranchChecksBeforeTheSwitch() async throws {
        let s = try await Setup()
        defer { s.end() }
        _ = try await s.start()
        try await s.git("switch", "--quiet", "-c", "feature")
        try await s.commit("own\n", "own.txt")
        let path = try #require(try await s.prepare()).path

        // Anything in the way stops it before the switch.
        try s.write("edit\n", "a.txt", at: path)
        #expect(await mergeInto(s, on: s.host) == nil)
        #expect(s.notices.last?.contains("“feature” has uncommitted files on Scratch") == true)
        try await s.git("checkout", "--quiet", "--", "a.txt", at: path)
        try s.write("edit\n", "a.txt")
        #expect(await mergeInto(s, on: s.host) == nil)
        try await s.git("checkout", "--quiet", "--", "a.txt")
        #expect(s.notices.count == 2 && s.notices.allSatisfy { $0.contains("Nothing was changed.") })
        #expect(try await s.git("branch", "--show-current") == "feature")

        // A commit only the host has is merged too, and the branch stays on both.
        try await s.commit("there\n", "there.txt", at: path)
        let merge = await mergeInto(s, on: s.host)
        #expect(merge?.target == "main" && s.questions.isEmpty && s.notices.count == 2)
        #expect(s.read("own.txt") == "own\n" && s.read("there.txt") == "there\n")
        #expect(try await s.git("branch", "--show-current") == "main")
        #expect(try await s.git("branch", "--list", "feature").contains("feature") && FileManager.default.fileExists(atPath: path))
    }

    /// `main` in the project folder and `feature` in a workspace, each with a commit of its own.
    private func workspace(_ s: Setup, _ file: String = "own.txt") async throws -> String {
        let tree = s.home + "/tree"
        try await s.git("worktree", "add", "--quiet", "-b", "feature", tree, "main")
        try await s.commit("feature\n", file, at: tree)
        try await s.commit("main\n", "b.txt")
        return tree
    }

    private func sync(_ s: Setup, at tree: String, busy: Bool = false) async -> BranchMerge? {
        await s.sync.syncAndMerge("main", on: nil, s.context(at: URL(fileURLWithPath: tree)) { $0 == "main" ? s.context(at: s.repo, isBusy: busy) : nil })
    }

    @Test func syncAndMergeMovesTheBaseWhereItsCheckedOut() async throws {
        let s = try await Setup()
        defer { s.end() }
        let tree = try await workspace(s, "a.txt")
        let heads = [try await s.head("main"), try await s.head("feature")]

        // Work or a file in the way there stops it before either branch changes.
        #expect(await sync(s, at: tree, busy: true) == nil)
        try s.write("edit\n", "a.txt")
        #expect(await sync(s, at: tree) == nil)
        #expect(s.notices.count == 2 && s.notices.allSatisfy { $0.contains("Nothing was changed.") } && s.notices[1].contains("a.txt"))
        #expect([try await s.head("main"), try await s.head("feature")] == heads && s.read("a.txt") == "edit\n")
        try await s.git("checkout", "--quiet", "--", "a.txt")

        // Other edits there stay, and both checkouts keep their branch.
        try s.write("note\n", "note.txt")
        let merge = await sync(s, at: tree), head = try await s.head("main")
        #expect(merge?.phase == .finished(head: head, alreadyUpToDate: false) && merge?.staysOnSource == true)
        #expect(try await s.head("feature") == head && s.read("a.txt") == "feature\n" && s.read("b.txt", at: tree) == "main\n")
        #expect(try await s.git("status", "--porcelain") == "?? note.txt")
        #expect(try await s.git("branch", "--show-current") == "main")
        #expect(try await s.git("branch", "--show-current", at: tree) == "feature")
        #expect(await sync(s, at: tree)?.phase == .finished(head: head, alreadyUpToDate: true) && s.notices.count == 2)
    }

    @Test func syncAndMergeStopsForConflictsInTheBranch() async throws {
        let s = try await Setup()
        defer { s.end() }
        let tree = try await workspace(s, "b.txt"), main = try await s.head("main")
        let stopped = await sync(s, at: tree)
        #expect(stopped?.phase == .needsCommit && stopped?.source == "main" && stopped?.target == "feature" && stopped?.note != nil)
        #expect(try await s.head("main") == main && s.read("b.txt") == "main\n")
        #expect(try await s.git("status", "--porcelain") == "")

        // Once it's resolved, the same command finishes.
        try await s.commit("both\n", "b.txt", at: tree)
        #expect(await sync(s, at: tree)?.target == "main")
        #expect(s.read("b.txt") == "both\n" && s.notices.isEmpty)
    }

    @Test func syncAndMergeStopsForAFileBothBranchesAdded() async throws {
        let s = try await Setup()
        defer { s.end() }
        let tree = try await workspace(s, "new.txt")
        try await s.commit("main\n", "new.txt")
        let main = try await s.head("main")
        // Edited there, it's still in the way.
        try s.write("edit\n", "new.txt")
        #expect(await sync(s, at: tree) == nil)
        #expect(s.notices.count == 1 && s.notices[0].contains("new.txt"))
        try await s.git("checkout", "--quiet", "--", "new.txt")
        #expect(await sync(s, at: tree)?.phase == .needsCommit)
        #expect(s.notices.count == 1 && s.read("new.txt") == "main\n")
        #expect(try await s.head("main") == main)
    }

    @Test func syncAndMergeBringsTheHostsBaseBeforeAConflict() async throws {
        let s = try await Setup()
        defer { s.end() }
        let main = try await s.start()
        try await s.git("switch", "--quiet", "-c", "feature")
        try await s.commit("feature\n", "a.txt")
        _ = try #require(try await s.prepare())
        try await s.commit("there\n", "a.txt", at: main)
        let there = try await s.head(at: main), feature = try await s.head("feature")
        #expect(await s.sync.syncAndMerge("main", on: s.host, s.context) == nil)
        #expect(s.questions.count == 1 && s.questions[0].contains("Has Conflicts"))
        // Only main's own commits came, nothing of the branch.
        #expect(try await s.head("main") == there)
        #expect(try await s.head("feature") == feature)
    }

    @Test func syncAndMergeOnTheHostMovesABaseCheckedOutNowhere() async throws {
        let s = try await Setup()
        defer { s.end() }
        _ = try await s.start()
        try await s.git("switch", "--quiet", "-c", "feature")
        let path = try #require(try await s.prepare()).path
        try await s.commit("there\n", "there.txt", at: path)
        try await s.git("switch", "--quiet", "main")
        try await s.commit("main\n", "b.txt")
        try await s.git("switch", "--quiet", "feature")
        let merge = await s.sync.syncAndMerge("main", on: s.host, s.context)
        #expect(merge?.staysOnSource == true && s.notices.isEmpty && s.questions.isEmpty)
        #expect(s.read("there.txt") == "there\n" && s.read("b.txt") == "main\n" && s.read("b.txt", at: path) == "main\n")
        let head = try await s.head("main")
        #expect(try await s.head("feature") == head)
        #expect(try await s.head(at: path) == head)
        #expect(try await s.git("branch", "--show-current") == "feature")
    }

    @Test func mergingIntoAnotherBranchKeepsAnIgnoredFile() async throws {
        let s = try await Setup()
        defer { s.end() }
        try await s.commit("old\n", ".env")
        try await s.git("switch", "--quiet", "-c", "feature")
        try await s.git("rm", "--quiet", "--cached", ".env")
        try await s.commit("*.log\n.env\n", ".gitignore")
        try s.write("secret\n", ".env")
        #expect(await mergeInto(s, on: nil) == nil)
        #expect(s.notices.count == 1 && s.notices[0].contains(".env") && !s.notices[0].contains("is checked out now"))
        #expect(s.read(".env") == "secret\n")
        #expect(try await s.git("branch", "--show-current") == "feature")
    }

    @Test(arguments: ["feature", "main"]) func divergedBranchesStopAMergeBeforeTheSwitch(_ diverged: String) async throws {
        let s = try await Setup()
        defer { s.end() }
        let main = try await s.start()
        try await s.git("switch", "--quiet", "-c", "feature")
        let feature = try #require(try await s.prepare()).path
        try await s.commit("there\n", "there.txt", at: diverged == "main" ? main : feature)
        try await s.git("switch", "--quiet", diverged)
        try await s.commit("here\n", "here.txt")
        try await s.git("switch", "--quiet", "feature")
        #expect(await mergeInto(s, on: s.host) == nil)
        #expect(s.notices.count == 1 && s.notices[0].contains("“\(diverged)” has new commits here and on Scratch") && s.notices[0].contains("Nothing was changed."))
        #expect(try await s.git("branch", "--show-current") == "feature")
    }

    @Test func aConflictOnTheHostKeepsTheBranch() async throws {
        let s = try await Setup()
        defer { s.end() }
        _ = try await s.start()
        try await s.git("switch", "--quiet", "-c", "feature")
        try await s.commit("feature\n", "a.txt")
        let path = try #require(try await s.prepare()).path
        try await s.git("switch", "--quiet", "main")
        try await s.commit("main\n", "a.txt")
        try await s.git("switch", "--quiet", "feature")
        #expect(await mergeInto(s, on: s.host) == nil)
        #expect(s.status()?.conflicts == ["a.txt"] && FileManager.default.fileExists(atPath: path))
        #expect(try await s.git("branch", "--list", "feature").contains("feature"))
    }

    @Test func managingWorktreesKeepsWorkSafe() async throws {
        let s = try await Setup()
        defer { s.end() }
        var paths = ["main": try await s.start()]
        for branch in ["dirty", "gone", "merged", "unmerged", "unpulled", "used"] {
            try await s.git("switch", "--quiet", "-c", branch, "main")
            if branch == "unmerged" { try await s.commit("own\n", "own.txt") }
            paths[branch] = try #require(try await s.prepare()).path
            try s.write(String(repeating: "x", count: 100_000), "cache.log", at: paths[branch])
        }
        try s.write("cache\n", "cache.log", at: paths["main"])
        try s.write("edit\n", "a.txt", at: paths["dirty"])
        try await s.commit("there\n", "a.txt", at: paths["unpulled"])
        try await s.git("switch", "--quiet", "main")
        // One gone here with nothing of its own, and one whose commit no branch here has.
        try await s.git("branch", "-D", "gone", "unpulled")
        let used = try await s.sync.prepare("used", on: s.host, for: .terminal, s.context)
        defer { used.connection.close() }
        // Runs until its folder is deleted, however the test ends.
        _ = try await used.connection.startTask(used.worktree, task: RemoteTaskSpec(label: "Wait", command: "while [ -d \"$PWD\" ]; do sleep 0.1; done", shell: true))

        #expect(try await used.connection.branchWorktrees().allSatisfy { $0.lastUsed != nil && $0.size == nil && $0.ignoredSize == nil })
        await s.sync.manage(s.context)
        let management = try #require(s.sync.management)
        await s.sync.load(management)
        let entries = Dictionary(uniqueKeysWithValues: try #require(management.sections.first?.entries).map { ($0.id, $0) })
        #expect(management.isMeasured && entries.count == 7 && entries.values.allSatisfy { ($0.status.size ?? 0) > 0 })
        #expect((entries["merged"]?.status.ignoredSize ?? 0) >= 100_000)
        #expect(entries["used"]?.states == [.inUse] && entries["dirty"]?.states == [.uncommittedEdits] && entries["gone"]?.states == [.notOnThisDevice])
        #expect(entries["unpulled"]?.states == [.unpulledCommits, .notOnThisDevice] && entries["merged"]?.states == [])
        #expect(entries["main"]?.isActive == true)
        #expect(s.sync.worktreeSummary(root: s.repo, host: s.host.id)?.hasPrefix("7 worktrees · ") == true)
        #expect(management.inactive.map(\.entry.id) == ["dirty", "gone", "merged", "unmerged", "unpulled"])
        #expect(management.unused.map(\.entry.id) == ["gone", "merged"])

        // Declined, nothing goes.
        await s.sync.cleanInactive(management)
        #expect(s.read("cache.log", at: paths["merged"]) != nil && s.questions.last?.contains("This frees") == true)
        s.replies = [.accepted]
        await s.sync.cleanInactive(management)
        for branch in ["dirty", "gone", "merged", "unmerged", "unpulled"] { #expect(s.read("cache.log", at: paths[branch]) == nil) }
        #expect(s.read("a.txt", at: paths["dirty"]) == "edit\n" && s.read("cache.log", at: paths["used"]) != nil && s.read("cache.log", at: paths["main"]) == "cache\n")

        // An edit made since it was listed keeps a worktree, and that's said.
        try s.write("late\n", "a.txt", at: paths["merged"])
        s.replies = [.accepted]
        await s.sync.deleteUnused(management)
        #expect(s.notices.count == 1 && s.notices[0].contains("merged") && !s.notices[0].contains("gone"))
        #expect(s.sync.worktrees(root: s.repo, host: s.host.id).map(\.branch) == ["dirty", "main", "merged", "unmerged", "unpulled", "used"])

        // One by one: cleaning leaves edits, and work is named before it's discarded.
        try s.write("cache\n", "cache.log", at: paths["dirty"])
        s.replies = [.accepted, .accepted, .declined]
        await s.sync.clean("dirty", s.context, on: s.host)
        #expect(s.read("cache.log", at: paths["dirty"]) == nil && s.read("a.txt", at: paths["dirty"]) == "edit\n")
        await s.sync.delete("dirty", s.context, on: s.host)
        #expect(s.questions.last?.contains("1 uncommitted file") == true && s.read("a.txt", at: paths["dirty"]) == "edit\n")
        s.replies = [.accepted, .accepted]
        await s.sync.delete("dirty", s.context, on: s.host)
        #expect(!FileManager.default.fileExists(atPath: paths["dirty"]!) && s.status("dirty") == nil)
    }

    @Test func theDefaultBranchIsNeverUnused() async throws {
        let s = try await Setup()
        defer { s.end() }
        _ = try await s.start()
        try await s.git("switch", "--quiet", "-c", "feature")
        _ = try #require(try await s.prepare())
        await s.sync.manage(s.context)
        let management = try #require(s.sync.management)
        await s.sync.load(management)
        #expect(management.sections.first?.entries?.map(\.id) == ["feature", "main"] && management.unused.isEmpty)
    }

    @Test func aHostWithoutTheProjectHasNoWorktrees() async throws {
        let s = try await Setup()
        defer { s.end() }
        // Approved, then stopped before anything was sent.
        s.answers = [{ _ in .approve }]
        await #expect(throws: CancellationError.self) {
            _ = try await s.sync.prepare(on: s.host, for: .task("Build"), s.context, isWanted: { s.offered.isEmpty || s.sync.review != nil })
        }
        await s.sync.manage(s.context)
        let management = try #require(s.sync.management)
        await s.sync.load(management)
        #expect(management.sections.count == 1 && management.sections[0].problem == nil && management.sections[0].entries == [] && management.isMeasured)
    }

    @Test func chosenFilesAreCommittedAmendedAndUndoneOnTheHost() async throws {
        let s = try await Setup()
        defer { s.end() }
        s.choosesHost = true
        let path = try await s.start(), initial = try await s.head(), place = HostBranchPlace(host: s.host.id, branch: "main")
        var reviewed = 0
        s.sync.onCommit = { _ in reviewed += 1 }
        func commit(_ message: String) async {
            await s.changes.refresh("main", sync: s.sync, root: s.repo, host: s.host)
            await s.changes.commit("main", message: message, sync: s.sync, context: s.context, host: s.host)
        }
        // b.txt has one version staged and another on disk. Leaving it out keeps both.
        try s.write("one\n", "a.txt", at: path)
        try s.write("staged\n", "b.txt", at: path)
        try await s.git("add", "b.txt", at: path)
        try s.write("disk\n", "b.txt", at: path)
        try s.write("new\n", "new.txt", at: path)
        await s.changes.refresh("main", sync: s.sync, root: s.repo, host: s.host)
        s.changes.include(["b.txt", "new.txt"], false, in: place)
        await commit("Only a")
        #expect(s.changes.failures[place] == nil && s.notices.isEmpty && reviewed == 0)
        let first = try await s.head()
        #expect(try await s.head(at: path) == first)
        #expect(try await s.git("show", "--format=", "--name-only", "HEAD") == "a.txt")
        #expect(try await s.git("show", ":b.txt", at: path) == "staged")
        #expect(s.read("b.txt", at: path) == "disk\n" && s.read("b.txt") == "b\n" && s.status()?.changedFiles == 2)
        #expect(s.changes.leavingOut(place).isEmpty)

        // Amending replaces it on both sides, and an edit here stays, with what's staged.
        try s.write("mine\n", "mine.txt")
        try s.write("staged\n", ".gitignore")
        try await s.git("add", ".gitignore")
        try s.write("*.log\n*.tmp\n", ".gitignore")
        await s.changes.amend(sync: s.sync, context: s.context, host: s.host)
        #expect(s.changes.messages[place] == "Only a")
        s.changes.include(["b.txt"], false, in: place)
        await commit("Two files")
        #expect(s.changes.failures[place] == nil && s.notices.isEmpty)
        let amended = try await s.head()
        #expect(amended != first && s.standing()?.relation == .equal)
        #expect(try await s.head("HEAD^") == initial)
        #expect(try await s.head(at: path) == amended)
        #expect(try await s.git("show", "--format=", "--name-only", "HEAD") == "a.txt\nnew.txt")
        #expect(s.read("new.txt") == "new\n" && s.read("mine.txt") == "mine\n" && s.read(".gitignore") == "*.log\n*.tmp\n")
        #expect(try await s.git("show", ":.gitignore") == "staged")

        // An edit here in the way of what's amended stops it before anything changes.
        try s.write("here\n", "b.txt")
        await s.changes.amend(sync: s.sync, context: s.context, host: s.host)
        await commit("Three files")
        #expect(s.changes.failures[place]?.contains("b.txt") == true)
        #expect(try await s.head(at: path) == amended)
        try s.write("b\n", "b.txt")
        s.changes.stopAmending(place)
        s.changes.messages[place] = nil

        // An edit here in the way of undoing does too.
        try s.write("here\n", "a.txt")
        await s.changes.undoCommit(amended, sync: s.sync, context: s.context, host: s.host)
        #expect(s.notices.count == 1 && s.notices.last?.contains("a.txt") == true)
        #expect(try await s.head() == amended)
        #expect(try await s.head(at: path) == amended)
        try s.write("one\n", "a.txt")
        await s.changes.undoCommit(amended, sync: s.sync, context: s.context, host: s.host)
        #expect(s.notices.count == 1, "\(s.notices)")
        #expect(s.changes.messages[place] == "Two files" && s.standing()?.relation == .equal)
        #expect(try await s.head() == initial)
        #expect(try await s.head(at: path) == initial)
        #expect(s.read("a.txt") == "a\n" && s.read("new.txt") == nil && s.read("mine.txt") == "mine\n")
        #expect(try await s.git("diff", "--cached", "--name-only") == ".gitignore")
        #expect(try await s.git("show", ":.gitignore") == "staged")
        #expect(s.read("a.txt", at: path) == "one\n" && s.read("b.txt", at: path) == "disk\n" && s.read("new.txt", at: path) == "new\n")
        // Not the first commit of all.
        await s.changes.undoCommit(initial, sync: s.sync, context: s.context, host: s.host)
        #expect(s.notices.count == 2)
        #expect(try await s.head() == initial)
        await commit("All")
        #expect(reviewed == 1 && s.status()?.isClean == true)
    }

    @Test func anAmendedCommitWithHookFilesComesHereOnceKept() async throws {
        let s = try await Setup()
        defer { s.end() }
        s.choosesHost = true
        let path = try await s.start(), place = HostBranchPlace(host: s.host.id, branch: "main")
        try await s.commit("one\n", "a.txt")
        let first = try await s.head()
        await s.changes.amend(sync: s.sync, context: s.context, host: s.host)
        try s.write("#!/bin/sh\necho made > made.txt; git add made.txt\n", "hooks/pre-commit", at: s.home)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.home + "/hooks/pre-commit")
        try await s.git("config", "core.hooksPath", s.home + "/hooks", at: path)
        for undoes in [true, false] {
            await s.changes.refresh("main", sync: s.sync, root: s.repo, host: s.host)
            await s.changes.commit("main", message: "Amended", sync: s.sync, context: s.context, host: s.host)
            #expect(s.changes.failures[place] == nil)
            let additions = try #require(s.status()?.hookAdditions)
            #expect(additions.files == ["made.txt"])
            #expect(try await s.head() == first)
            await s.changes.settle(additions, in: "main", undoing: undoes, sync: s.sync, context: s.context, host: s.host)
            guard undoes else { continue }
            #expect(try await s.head(at: path) == first)
            try? FileManager.default.removeItem(atPath: path + "/made.txt")
            await s.changes.amend(sync: s.sync, context: s.context, host: s.host)
        }
        #expect(s.notices.isEmpty && s.standing()?.relation == .equal && s.read("made.txt") == "made\n")
        let head = try await s.head()
        #expect(head != first)
        #expect(try await s.head(at: path) == head)
    }

    @Test func aCherryPickHappensOnTheChosenHost() async throws {
        let s = try await Setup()
        defer { s.end() }
        s.choosesHost = true
        let path = try await s.start(), place = HostBranchPlace(host: s.host.id, branch: "main")
        try await s.git("switch", "--quiet", "-c", "side")
        try await s.commit("side\n", "b.txt")
        try await s.commit("theirs\n", "a.txt")
        try await s.git("switch", "--quiet", "main")
        // The author stays, and the person who picks is the committer.
        await s.sync.cherryPick("side^", s.context, on: s.host)
        #expect(s.notices.isEmpty && s.read("b.txt") == "side\n" && s.standing()?.relation == .equal)
        #expect(try await s.git("log", "-1", "--format=%s|%an|%cn", at: path) == "Edit b.txt|T|Person")
        let picked = try await s.head()
        #expect(try await s.head(at: path) == picked)
        // Again: there's nothing left to apply.
        await s.sync.cherryPick("side^", s.context, on: s.host)
        #expect(s.notices.count == 1 && s.notices.last?.contains("already has") == true && s.status()?.isClean == true)

        try await s.commit("ours\n", "a.txt")
        let ours = try await s.head()
        for finishes in [false, true] {
            s.replies = [.accepted]
            await s.sync.cherryPick("side", s.context, on: s.host)
            #expect(s.status()?.operation == "cherry-pick" && s.status()?.conflicts == ["a.txt"])
            #expect(s.status()?.pickedMessage?.hasPrefix("Edit a.txt") == true && s.chats.last?.prompt.contains("cherry-pick onto main") == true)
            #expect(try await s.head() == ours)
            if finishes { continue }
            // Canceling keeps an edit to another file.
            try s.write("other\n", "b.txt", at: path)
            s.replies = [.accepted]
            await s.sync.cancelMerge("main", s.context, on: s.host)
            #expect(s.status()?.operation == nil && s.read("a.txt", at: path) == "ours\n" && s.read("b.txt", at: path) == "other\n" && s.status()?.changedFiles == 1)
            try s.write("side\n", "b.txt", at: path)
        }
        try s.write("both\n", "a.txt", at: path)
        await s.changes.refresh("main", sync: s.sync, root: s.repo, host: s.host)
        await s.changes.commit("main", message: "Picked", sync: s.sync, context: s.context, host: s.host)
        #expect(s.changes.failures[place] == nil && s.notices.count == 1 && s.read("a.txt") == "both\n" && s.status()?.operation == nil)
        #expect(try await s.git("log", "-1", "--format=%s|%an|%cn") == "Picked|T|Person")

        // The same new file on both branches is a conflict. An ignored one there still stops it.
        try await s.git("switch", "--quiet", "side")
        try await s.commit("theirs\n", "both.txt")
        try await s.commit("theirs\n", "x.log")
        try await s.git("switch", "--quiet", "main")
        try await s.commit("ours\n", "both.txt")
        s.replies = [.accepted]
        await s.sync.cherryPick("side^", s.context, on: s.host)
        #expect(s.notices.count == 1 && s.status()?.operation == "cherry-pick" && s.status()?.conflicts == ["both.txt"])
        s.replies = [.accepted]
        await s.sync.cancelMerge("main", s.context, on: s.host)
        try s.write("secret\n", "x.log", at: path)
        await s.sync.cherryPick("side", s.context, on: s.host)
        #expect(s.notices.count == 2 && s.notices.last?.contains("x.log") == true && s.read("x.log", at: path) == "secret\n")
    }

    @Test func revertingAndPulledCommitsGoToTheChosenHost() async throws {
        let s = try await Setup()
        defer { s.end() }
        s.choosesHost = true
        let path = try await s.start(), initial = try await s.head(), place = HostBranchPlace(host: s.host.id, branch: "main")
        try await s.commit("two\n", "a.txt")
        try await s.commit("added\n", "c.txt")
        let head = try await s.head()
        await s.sync.sendPulled(s.context, on: s.host)
        #expect(try await s.head(at: path) == head)
        #expect(s.offered.count == 1 && s.questions.isEmpty)

        try s.write("edit\n", "b.txt", at: path)
        try s.write("own\n", "own.txt", at: path)
        try await s.git("add", "own.txt", at: path)
        await s.changes.revert(to: initial, subject: "Initial", sync: s.sync, context: s.context, host: s.host)
        #expect(s.questions.count == 1 && s.questions.last?.contains("2 uncommitted files") == true && s.read("b.txt", at: path) == "edit\n")
        s.replies = [.accepted]
        await s.changes.revert(to: initial, subject: "Initial", sync: s.sync, context: s.context, host: s.host)
        #expect(s.notices.isEmpty && s.changes.messages[place]?.hasPrefix("Revert to") == true)
        #expect(s.read("a.txt", at: path) == "a\n" && s.read("b.txt", at: path) == "b\n" && s.read("c.txt", at: path) == nil && s.read("own.txt", at: path) == "own\n")
        // Nothing here changes until it's committed.
        #expect(s.read("a.txt") == "two\n")
        #expect(try await s.head() == head)
        #expect(try await s.head(at: path) == head)

        // Uncommitted files there hold pulled commits back, and only the button says so.
        try await s.commit("later\n", "a.txt")
        await s.sync.sendPulled(s.context, on: s.host)
        #expect(s.notices.isEmpty && s.standing()?.relation == .localAhead)
        await s.sync.sendCommits(s.context, on: s.host)
        #expect(s.notices.count == 1 && s.notices.last?.contains("uncommitted edits") == true)
    }

    @Test func aRevertCanBeEditedBeforeItsCommitted() async throws {
        let s = try await Setup()
        defer { s.end() }
        s.choosesHost = true
        try await s.commit("log\n", "kept.log")
        try await s.commit("old\n", "old.txt")
        let path = try await s.start(), first = try await s.head(), place = HostBranchPlace(host: s.host.id, branch: "main")
        try await s.git("rm", "--quiet", "kept.log", "old.txt")
        try s.write("a2\n", "a.txt")
        try s.write("b2\n", "b.txt")
        try await s.git("commit", "--quiet", "-am", "Second")
        let second = try await s.head()
        await s.sync.sendPulled(s.context, on: s.host)
        func revert(to commit: String) async {
            s.replies = [.accepted]
            await s.changes.revert(to: commit, subject: "Commit", sync: s.sync, context: s.context, host: s.host)
        }
        await revert(to: first)
        #expect(s.read("old.txt", at: path) == "old\n" && s.status()?.changedFiles == 4)
        // Another revert takes away what the first brought back, but not a new file marked with `git add -N`.
        try s.write("own\n", "own.txt", at: path)
        try await s.git("add", "-N", "own.txt", at: path)
        await revert(to: second)
        #expect(s.read("old.txt", at: path) == nil && s.read("kept.log", at: path) == nil && s.read("own.txt", at: path) == "own\n")
        try FileManager.default.removeItem(atPath: path + "/own.txt")

        // One file as it was before, and one gone again. The rest is committed, with the ignored file.
        await revert(to: first)
        try s.write("a2\n", "a.txt", at: path)
        try FileManager.default.removeItem(atPath: path + "/old.txt")
        await s.changes.refresh("main", sync: s.sync, root: s.repo, host: s.host)
        await s.changes.commit("main", message: "Reverted", sync: s.sync, context: s.context, host: s.host)
        #expect(s.changes.failures[place] == nil && s.notices.isEmpty, "\(s.changes.failures) \(s.notices)")
        #expect(try await s.git("show", "--format=", "--name-only", "HEAD") == "b.txt\nkept.log")
        #expect(s.status()?.isClean == true)
    }

    @Test func unsavedEditsStopOnlyMovesThatChangeTheirFile() async throws {
        let s = try await Setup()
        defer { s.end() }
        s.choosesHost = true
        let path = try await s.start(), place = HostBranchPlace(host: s.host.id, branch: "main")
        func amend(_ message: String) async {
            await s.changes.amend(sync: s.sync, context: s.context, host: s.host)
            await s.changes.refresh("main", sync: s.sync, root: s.repo, host: s.host)
            await s.changes.commit("main", message: message, sync: s.sync, context: s.context, host: s.host)
        }
        // Only the message changes, also of a first commit.
        s.drafts = ["a.txt"]
        await amend("First")
        #expect(s.notices.isEmpty && s.changes.failures[place] == nil && s.standing()?.relation == .equal)
        #expect(try await s.git("log", "-1", "--format=%s") == "First")
        s.drafts = []
        try await s.commit("two\n", "a.txt")
        await s.sync.sendPulled(s.context, on: s.host)
        s.drafts = ["a.txt"]
        await amend("Second")
        #expect(s.notices.isEmpty && s.changes.failures[place] == nil && s.standing()?.relation == .equal)
        let second = try await s.head()
        #expect(try await s.head(at: path) == second)
        // Undoing would change the file under the editor.
        await s.changes.undoCommit(second, sync: s.sync, context: s.context, host: s.host)
        #expect(s.notices.count == 1 && s.notices.last?.contains("a.txt") == true && s.read("a.txt") == "two\n")
        #expect(try await s.head() == second)
        #expect(try await s.head(at: path) == second)
    }

    @Test func anUnsettledHookCommitStaysOnTheHost() async throws {
        let s = try await Setup()
        defer { s.end() }
        try await s.git("switch", "--quiet", "-c", "feature")
        let path = try await s.start(), before = try await s.head(), place = HostBranchPlace(host: s.host.id, branch: "feature")
        try s.write("#!/bin/sh\necho made > made.txt; git add made.txt\n", "hooks/pre-commit", at: s.home)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.home + "/hooks/pre-commit")
        try s.write("feature\n", "a.txt")
        try await s.git("commit", "--quiet", "-am", "Feature")
        _ = try #require(try await s.prepare())
        try await s.git("config", "core.hooksPath", s.home + "/hooks", at: path)
        try s.write("there\n", "b.txt", at: path)
        var kept: [HostBranchPlace] = []
        s.sync.onCommit = { kept.append($0) }
        for undoes in [true, false] {
            await s.changes.refresh("feature", sync: s.sync, root: s.repo, host: s.host)
            await s.changes.commit("feature", message: "There", sync: s.sync, context: s.context, host: s.host)
            #expect(s.changes.failures[place] == nil && s.status("feature")?.hookAdditions?.files == ["made.txt"])
            // Runs count as reviewed only once the commit stays.
            #expect(kept.isEmpty)
            guard undoes, let additions = s.status("feature")?.hookAdditions else { continue }
            await s.changes.settle(additions, in: "feature", undoing: true, sync: s.sync, context: s.context, host: s.host)
            #expect(kept.isEmpty && s.status("feature")?.isClean == false)
            try? FileManager.default.removeItem(atPath: path + "/made.txt")
        }
        let local = try await s.head("feature")
        #expect(local != before)
        try await s.git("switch", "--quiet", "main")
        try await s.commit("main\n", "a.txt")
        let main = try await s.head()
        s.replies = [.accepted]
        await s.sync.merge("feature", on: s.host, s.context)
        #expect(s.notices.count == 1 && s.notices.first?.contains("Keep Commit") == true && s.chats.isEmpty)
        #expect(try await s.head("feature") == local)
        #expect(try await s.head() == main)
        let additions = try #require(s.status("feature")?.hookAdditions)
        await s.changes.settle(additions, in: "feature", undoing: false, sync: s.sync, context: s.context, host: s.host)
        #expect(kept == [place])
    }

    @Test func aLinkOpensTheFileHereOnlyWhileBothSidesAreTheSame() async throws {
        let s = try await Setup()
        defer { s.end() }
        let path = try await s.start(), place = HostBranchPlace(host: s.host.id, branch: "main")
        await s.sync.refresh(s.context, on: s.host)
        #expect(await s.sync.isSameHere("b.txt", in: place, s.context))
        // One edited file, listed, and then another one instead.
        try s.write("there\n", "a.txt", at: path)
        await s.sync.noteWorkEnded(s.context, on: s.host)
        await s.changes.refresh("main", sync: s.sync, root: s.repo, host: s.host)
        try s.write("a\n", "a.txt", at: path)
        try s.write("there\n", "b.txt", at: path)
        await s.sync.noteWorkEnded(s.context, on: s.host)
        #expect(await !s.sync.isSameHere("b.txt", in: place, s.context))
        // A commit here since the last look.
        try s.write("b\n", "b.txt", at: path)
        await s.sync.noteWorkEnded(s.context, on: s.host)
        #expect(await s.sync.isSameHere("b.txt", in: place, s.context))
        try await s.commit("here\n", "b.txt")
        #expect(await !s.sync.isSameHere("b.txt", in: place, s.context))
    }

    @Test func theChatsBranchIsComparedWhileAnotherIsCheckedOut() async throws {
        let s = try await Setup()
        defer { s.end() }
        let path = try await s.start()
        try await s.git("switch", "--quiet", "-c", "other")
        try await s.commit("there\n", "a.txt", at: path)
        s.sync.shown = HostBranchPlace(host: s.host.id, branch: "main")
        await s.sync.refresh(s.context, on: s.host)
        #expect(s.standing("main")?.relation == .remoteAhead)
    }

    @Test func anotherBranchsRunKeepsThisOnesStanding() async throws {
        let s = try await Setup()
        defer { s.end() }
        let path = try await s.start()
        try await s.git("branch", "feature")
        let feature = try await s.sync.prepare("feature", on: s.host, for: .chat("Chat"), s.context)
        feature.connection.close()
        try await s.commit("there\n", "a.txt", at: path)
        try await s.commit("there\n", "b.txt", at: feature.path)
        await s.sync.refresh(s.context, on: s.host)
        #expect(s.standing()?.relation == .remoteAhead)
        let again = try await s.sync.prepare("feature", on: s.host, for: .chat("Chat"), s.context)
        again.connection.close()
        #expect(s.standing()?.relation == .remoteAhead && s.standing("feature")?.relation == .equal)
    }

    @Test func mergingHereRefusesDuringAnotherOperationOrOverIgnoredFiles() async throws {
        let s = try await Setup()
        defer { s.end() }
        let path = try await s.start()
        try await s.commit("there\n", "own.log", at: path)
        try await s.commit("here\n", "a.txt")
        try s.write("mine\n", "own.log")
        let head = try await s.head()
        await s.sync.resolve(.mergeHostIntoLocal, "main", s.context, on: s.host)
        #expect(s.notices.count == 1 && s.notices.last?.contains("own.log") == true && s.read("own.log") == "mine\n")
        #expect(try await s.head() == head)
        try FileManager.default.removeItem(at: s.repo.appending(path: "own.log"))

        // An unfinished cherry-pick, which Git refuses to merge over.
        try await s.git("switch", "--quiet", "-c", "side", "HEAD~1")
        try await s.commit("side\n", "a.txt")
        try await s.git("switch", "--quiet", "main")
        _ = try? await s.git("cherry-pick", "side")
        await s.sync.resolve(.mergeHostIntoLocal, "main", s.context, on: s.host)
        await s.sync.merge("side", on: nil, s.context)
        #expect(s.notices.count == 3 && s.notices.dropFirst().allSatisfy { $0.contains("A cherry-pick is in progress on this device") })
        #expect(try await s.head() == head)
        try await s.git("cherry-pick", "--abort")
        await s.sync.resolve(.mergeHostIntoLocal, "main", s.context, on: s.host)
        #expect(s.notices.count == 3 && s.read("own.log") == "there\n" && s.standing()?.relation == .localAhead)
    }

    @Test func aFilesEntryKeepsItsBranchAndPath() {
        let file = SmartEntry.HostFile(HostBranchPlace(host: UUID(), branch: "feature/a b%é"), path: "Sources/x y.swift")
        #expect(SmartEntry.HostFile(file.entry.id) == file)
        #expect(SmartEntry.HostFile("worktree-diff/x/y/z") == nil)
    }
}
