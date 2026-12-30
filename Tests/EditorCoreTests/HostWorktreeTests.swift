import EditorCore
import Foundation
import PreCore
import PreHostClient
@testable import PreHostUI
@testable import PreServer
import Testing

/// Worktrees on a host's own branches, end to end like the synced folder.
extension HostSyncTests {
    /// The person at the questions about worktrees.
    @MainActor private final class Person {
        var asked: [(kind: HostWorktreeQuestion.Kind, message: String)] = []
        var accepts: (HostWorktreeQuestion.Kind) -> Bool = { _ in true }
        private var watching: Task<Void, Never>?

        init(_ sync: HostSync) {
            watching = Task { [weak self, weak sync] in
                while !Task.isCancelled {
                    if let self, let question = sync?.worktreeQuestion {
                        asked.append((question.kind, question.message))
                        question.finish(accepts(question.kind))
                    }
                    try? await Task.sleep(for: .milliseconds(5))
                }
            }
        }

        deinit { watching?.cancel() }
    }

    private func make(_ s: Setup, unsaved: Bool = false) async throws -> (chosen: ChosenWorktree, path: String, notice: String?) {
        let made = try await s.sync.createWorktree(for: s.repo, on: s.host, hasUnsavedEdits: unsaved)
        return (made.worktree, try #require(status(s, made.worktree)).path, made.notice)
    }

    private func status(_ s: Setup, _ worktree: ChosenWorktree) -> ManagedWorktreeStatus? {
        s.sync.status(of: worktree.id, root: s.repo, host: s.host.id)
    }

    private func delete(_ s: Setup, _ worktree: ChosenWorktree) async throws -> Bool {
        await s.sync.deleteWorktree(try #require(status(s, worktree)), root: s.repo, on: s.host)
    }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    @Test func aWorktreeSendsOnlyCommitsAndIsApprovedByItself() async throws {
        let s = try await Setup(files: ["a.txt": "committed\n", ".gitignore": ".env\n"])
        defer { s.end() }
        s.answer { _ in [] }
        try s.write("tracked edit\n", "a.txt")
        try s.write("untracked edit\n", "new.txt")
        let before = try await s.git("status", "--porcelain")

        let one = try await make(s)
        #expect(s.asked == ["commits"] && one.notice?.contains("uncommitted edits") == true)
        #expect(read(one.path + "/a.txt") == "committed\n" && !exists(one.path + "/new.txt"))
        #expect(try await s.git("branch", "--show-current", at: one.path) == one.chosen.branch)
        #expect(try await s.git("rev-parse", "HEAD", at: one.path) == s.git("rev-parse", "HEAD"))
        // Nothing here moved, and its branch is only on the host.
        #expect(try await s.git("status", "--porcelain") == before)
        #expect(try await s.git("branch", "--format=%(refname:short)") == "main")
        #expect(!s.record.approved && s.record.sendsCommits)

        // Saves send nothing until the synced copy is approved by itself.
        s.sync.noteSaved(in: s.repo, savedPaths: ["a.txt"], on: s.host)
        try await Task.sleep(for: .milliseconds(400))
        #expect(s.asked == ["commits"])
        for text in ["tracked edit\n", "untracked edit\n"] { #expect(try await !s.hostHas(text)) }
        s.answer { if case .approve = $0 { ["new.txt"] } else { [] } }
        let synced = try await s.run().path
        #expect(s.asked == ["commits", "approve new.txt"] && read(synced + "/a.txt") == "tracked edit\n")
        #expect(read(one.path + "/a.txt") == "committed\n" && synced != one.path)

        // A synced copy that's paused, or an undecided file, is in the way of syncs only.
        try s.write("undecided\n", "other.txt")
        try await s.git("commit", "--quiet", "--allow-empty", "-m", "there", at: synced)
        let two = try await make(s)
        #expect(s.asked.count == 2 && two.chosen.branch != one.chosen.branch && two.path != one.path)
        #expect(try await !s.hostHas("undecided\n"))
        #expect(s.sync.worktrees(root: s.repo, host: s.host.id).count == 2)

        // Work goes to the chosen one, as it is.
        let ready = try await s.sync.ready(for: s.repo, on: s.host, worktree: one.chosen, purpose: .task("Build"))
        ready.connection.close()
        #expect(ready.path == one.path && ready.baseline == nil && s.asked.count == 2)
    }

    @Test func aFolderIsUsedAgainWithItsCachesAndNothingElse() async throws {
        let s = try await Setup(files: [".gitignore": "build/\n.env\n.venv/\n*.log\n", "a.txt": "a\n", "same.txt": "same\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let person = Person(s.sync)
        var gone: [String] = []
        s.sync.worktreesGone = { gone += $1.map(\.id) }
        let old = try await make(s)
        #expect(old.notice == nil)
        for (path, text) in ["build/cache.o": "object\n", ".env": "KEY=1\n", ".venv/lib/cacert.pem": "public\n", "deep/.env": "KEY=2\n",
                             "kept.log": "log\n", "new.txt": "untracked\n", "a.txt": "edit\n", ".pre/chats/one.json": "{}\n"] {
            try s.write(text, path, at: old.path)
        }
        let dates = [date(old.path + "/same.txt"), date(old.path + "/build/cache.o")]

        person.accepts = { $0 != .discard }
        #expect(try await !delete(s, old.chosen))
        #expect(person.asked.map(\.kind) == [.delete, .discard] && read(old.path + "/new.txt") == "untracked\n")
        let message = try #require(person.asked.last?.message)
        #expect(message.contains("2 uncommitted files") && message.contains("saved chats"), "\(message)")

        person.accepts = { _ in true }
        #expect(try await delete(s, old.chosen))
        #expect(gone == [old.chosen.id] && s.sync.hasIdleFolders(root: s.repo, host: s.host.id))
        #expect(s.sync.worktrees(root: s.repo, host: s.host.id).isEmpty)
        for path in ["new.txt", ".pre"] { #expect(!exists(old.path + "/" + path), "\(path)") }
        #expect(read(old.path + "/a.txt") == "a\n" && exists(old.path + "/.env") && exists(old.path + "/kept.log") && exists(old.path + "/.venv/lib/cacert.pem"))
        #expect(s.sync.worktreeProblem(RunDestinationPreference(host: .remote(id: s.host.id, name: "Scratch"), worktree: old.chosen), root: s.repo) != nil)

        // The next branch doesn't ignore logs or `.venv` any more.
        try s.write("build/\n.env\n", ".gitignore")
        try s.write("a2\n", "a.txt")
        try await s.git("commit", "--quiet", "-am", "second")
        let new = try await make(s)
        #expect(new.path == old.path && new.chosen.id != old.chosen.id)
        #expect(!s.sync.hasIdleFolders(root: s.repo, host: s.host.id))
        #expect(read(new.path + "/a.txt") == "a2\n" && read(new.path + "/build/cache.o") == "object\n")
        #expect([date(new.path + "/same.txt"), date(new.path + "/build/cache.o")] == dates)
        #expect(!exists(new.path + "/kept.log") && !exists(new.path + "/.venv"))
        #expect(try await s.git("status", "--porcelain", at: new.path) == "")
        let left = try await s.git("branch", "--list", old.chosen.branch, at: new.path)
        #expect(left == "" || new.chosen.branch == old.chosen.branch)

        // What ran in the old one can't go on in the new one.
        await #expect(throws: (any Error).self) {
            _ = try await s.sync.ready(for: s.repo, on: s.host, worktree: old.chosen, purpose: .chat("Old"))
        }

        // Clean Folder takes ignored files only.
        try s.write("KEY=3\n", ".env", at: new.path)
        try s.write("edit\n", "a.txt", at: new.path)
        try s.write("untracked\n", "new.txt", at: new.path)
        await s.sync.cleanWorktree(try #require(status(s, new.chosen)), root: s.repo, on: s.host)
        #expect(!exists(new.path + "/build") && !exists(new.path + "/.env"))
        #expect(read(new.path + "/a.txt") == "edit\n" && exists(new.path + "/new.txt"))
    }

    @Test func atMostTwoFoldersStayIdle() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let person = Person(s.sync)
        var made: [(chosen: ChosenWorktree, path: String, notice: String?)] = []
        for _ in 0..<3 { made.append(try await make(s)) }
        #expect(Set(made.map(\.path)).count == 3)
        for one in made { #expect(try await delete(s, one.chosen)) }
        #expect(person.asked.map(\.kind) == [.delete, .delete, .delete])
        #expect(made.map { exists($0.path) } == [true, true, false])
        await s.sync.removeIdleFolders(root: s.repo, on: s.host)
        #expect(made.allSatisfy { !exists($0.path) } && !s.sync.hasIdleFolders(root: s.repo, host: s.host.id) && s.sync.worktreeProblem == nil)
    }

    @Test func committingAndLeavingTheBranch() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let person = Person(s.sync)
        try await s.git("config", "user.name", "Local Person")
        try await s.git("config", "user.email", "local@example.com")
        let one = try await make(s)
        try s.write("edit\n", "a.txt", at: one.path)
        try s.write("new\n", "new.txt", at: one.path)
        await s.sync.refreshWorktrees(root: s.repo, on: s.host)
        #expect(status(s, one.chosen)?.changedFiles == 2)

        let source = try s.sync.changesSource(root: s.repo, host: s.host).source
        let seen = try await source.changeList(of: one.chosen.id)
        #expect(seen.entries.map(\.path).sorted() == ["a.txt", "new.txt"])
        // Files that changed since they were shown aren't committed unseen.
        try s.write("later\n", "new.txt", at: one.path)
        await #expect(throws: (any Error).self) {
            try await s.sync.commit(one.chosen.id, revision: seen.revision, message: "Work", root: s.repo, on: s.host)
        }
        let list = try await source.changeList(of: one.chosen.id)
        try await s.sync.commit(one.chosen.id, revision: list.revision, message: "Work\n\nMore", root: s.repo, on: s.host)
        #expect(try await s.git("log", "-1", "--format=%an <%ae> %cn <%ce> %s", at: one.path)
            == "Local Person <local@example.com> Local Person <local@example.com> Work")
        #expect(try await s.git("status", "--porcelain", at: one.path) == "")
        #expect(status(s, one.chosen)?.changedFiles == 0 && status(s, one.chosen)?.newCommits == 1)

        // On another branch, then on none: shown, no commits, and deleting asks.
        try s.write("again\n", "a.txt", at: one.path)
        for arguments in [["checkout", "--quiet", "-b", "elsewhere"], ["checkout", "--quiet", "--detach"]] {
            _ = try await GitSnapshot.runner.data(arguments, in: one.path)
            await s.sync.refreshWorktrees(root: s.repo, on: s.host)
            #expect(status(s, one.chosen)?.isOnOtherBranch == true)
            let list = try await source.changeList(of: one.chosen.id)
            await #expect(throws: (any Error).self) {
                try await s.sync.commit(one.chosen.id, revision: list.revision, message: "No", root: s.repo, on: s.host)
            }
        }
        person.accepts = { $0 != .discard }
        #expect(try await !delete(s, one.chosen))
        let message = try #require(person.asked.last?.message)
        #expect(message.contains("another branch") && message.contains("1 commit"), "\(message)")
        #expect(exists(one.path))
    }

    private final class Repository { @Published var git: GitWorkspace? }

    private func service(_ s: Setup) -> HostGitService {
        HostGitService(root: s.repo) { [repo = s.repo] arguments, stdin, environment in
            await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/git", arguments: arguments, workingDirectory: repo,
                                                          environmentAdditions: environment, stdin: stdin))
        }
    }

    /// HEAD, the index and files here, which bringing commits back must never change.
    private func checkout(_ s: Setup) async throws -> [String] {
        [try await s.git("symbolic-ref", "HEAD"), try await s.git("rev-parse", "HEAD"), try await s.git("ls-files", "--stage"),
         try await s.git("status", "--porcelain"), try await s.git("worktree", "list", "--porcelain")]
    }

    @Test func commitsComeBackAsALocalBranch() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        try await s.git("config", "user.name", "T")
        try await s.git("config", "user.email", "t@example.com")
        let one = try await make(s), id = one.chosen.id, branch = one.chosen.branch
        try s.write("staged here\n", "a.txt")
        try await s.git("add", "a.txt")
        try s.write("edited here\n", "a.txt")
        let before = try await checkout(s)
        func local() async throws -> String { try await s.git("rev-parse", "refs/heads/" + branch) }
        func host() async throws -> String { try await s.git("rev-parse", "HEAD", at: one.path) }
        func held() -> ReturnedBranch.Hold? { s.sync.returned(id, root: s.repo, host: s.host.id)?.hold }

        // From Changes.
        try s.write("one\n", "one.txt", at: one.path)
        let list = try await s.sync.changesSource(root: s.repo, host: s.host).source.changeList(of: id)
        try await s.sync.commit(id, revision: list.revision, message: "One", root: s.repo, on: s.host)
        #expect(try await local() == host())

        // In a terminal, with a large binary file. Two turns ending at once bring it once.
        let binary = Data((0..<2_500_000).map { _ in UInt8.random(in: 0...255) })
        try binary.write(to: URL(fileURLWithPath: one.path + "/big.bin"))
        try await s.git("add", "-A", at: one.path)
        try await s.git("commit", "--quiet", "-m", "Two", at: one.path)
        var returns = 0
        s.sync.commitsReturned = { _ in returns += 1 }
        async let first: Void = s.sync.refreshWorktrees(root: s.repo, on: s.host)
        async let second: Void = s.sync.refreshWorktrees(root: s.repo, on: s.host)
        _ = await (first, second)
        #expect(try await local() == host() && returns == 1)
        let blob = try await GitSnapshot.runner.data(["cat-file", "blob", "\(branch):big.bin"], in: s.repo.path)
        #expect(blob == binary)
        #expect(try await checkout(s) == before)

        // Its diff is what's committed there since main, also after new commits on main.
        let git = service(s), target = try #require(s.sync.branchTarget(id, root: s.repo))
        try await s.git("commit", "--quiet", "-am", "Main moves on")
        let compared = try await git.compareBranch(base: target.base(in: git.branchRefs().map(\.name)), branch: target.commit)
        #expect(compared.files.map(\.path) == ["big.bin", "one.txt"] && compared.commitCount == 2)

        // Another branch, then none: nothing moves here.
        let kept = try await local()
        for arguments in [["checkout", "--quiet", "-b", "elsewhere"], ["checkout", "--quiet", "--detach"]] {
            _ = try await GitSnapshot.runner.data(arguments, in: one.path)
            try await s.git("commit", "--quiet", "--allow-empty", "-m", "Elsewhere", at: one.path)
            await s.sync.refreshWorktrees(root: s.repo, on: s.host)
            #expect(try await local() == kept && status(s, one.chosen)?.isOnOtherBranch == true)
            #expect(s.sync.returned(id, root: s.repo, host: s.host.id)?.commit?.value == kept)
        }
        _ = try await GitSnapshot.runner.data(["checkout", "--quiet", branch], in: one.path)

        // Committed on its branch, then back at the base before Pre looked: not all here.
        func hasAll() throws -> Bool { s.sync.hasAllCommits(of: try #require(status(s, one.chosen)), root: s.repo, host: s.host.id) }
        try await s.git("commit", "--quiet", "--allow-empty", "-m", "Unseen", at: one.path)
        _ = try await GitSnapshot.runner.data(["checkout", "--quiet", "--detach", try #require(status(s, one.chosen)?.branch).base.value], in: one.path)
        await s.sync.refreshWorktrees(root: s.repo, on: s.host)
        #expect(try await local() == kept)
        #expect(try !hasAll())
        _ = try await GitSnapshot.runner.data(["checkout", "--quiet", branch], in: one.path)
        await s.sync.refreshWorktrees(root: s.repo, on: s.host)
        #expect(try await local() == host())
        #expect(try hasAll())
        let shown = try await local()

        // Checked out here: held, then moved once it isn't, without asking the host.
        try await s.git("switch", "--quiet", branch)
        try await s.git("commit", "--quiet", "--allow-empty", "-m", "Three", at: one.path)
        await s.sync.refreshWorktrees(root: s.repo, on: s.host)
        #expect(try await local() == shown && held() == .checkedOut)
        try await s.git("switch", "--quiet", "main")
        let opens = s.backend.opens
        await s.sync.settleBranches(root: s.repo, host: s.host.id)
        #expect(try await local() == host() && held() == nil && s.backend.opens == opens)

        // Commits on both sides: both stay.
        let mine = try await s.git("commit-tree", "-p", branch, "-m", "Mine", branch + "^{tree}")
        try await s.git("update-ref", "refs/heads/" + branch, mine)
        try await s.git("commit", "--quiet", "--allow-empty", "-m", "Four", at: one.path)
        await s.sync.refreshWorktrees(root: s.repo, on: s.host)
        #expect(try await local() == mine && held() == .changedHere)
        #expect(try await s.git("rev-parse", ReturnedBranch.ref(id)) == host())

        // Renaming it away and asking for it again takes the host's.
        try await s.git("branch", "-m", branch, "mine")
        await s.sync.settleBranches(root: s.repo, host: s.host.id)
        #expect(held() == .deletedHere)
        await s.sync.settleBranches(root: s.repo, host: s.host.id, restoring: id)
        #expect(try await local() == host() && held() == nil)

        // Deleted here and brought back at the same commit: Git is read again.
        try await s.git("branch", "-D", branch)
        await s.sync.refreshWorktrees(root: s.repo, on: s.host)
        #expect(held() == .deletedHere)
        returns = 0
        await s.sync.settleBranches(root: s.repo, host: s.host.id, restoring: id)
        #expect(try await local() == host() && returns == 1)

        // A deleted worktree leaves only the local branch.
        let person = Person(s.sync), last = try await local()
        #expect(try await delete(s, one.chosen))
        #expect(person.asked.map(\.kind) == [.delete, .discard])
        #expect(try await local() == last && s.sync.returned(id, root: s.repo, host: s.host.id) == nil)
        #expect(try await s.git("for-each-ref", "refs/pre/worktrees/") == "")
    }

    /// Commits that couldn't move the local branch outlive the worktree.
    @Test func deletingAWorktreeKeepsHeldCommits() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let person = Person(s.sync), one = try await make(s), branch = one.chosen.branch
        func commit(_ message: String) async throws -> String {
            try await s.git("commit", "--quiet", "--allow-empty", "-m", message, at: one.path)
            await s.sync.refreshWorktrees(root: s.repo, on: s.host)
            return try await s.git("rev-parse", "HEAD", at: one.path)
        }
        let first = try await commit("One")
        try await s.git("switch", "--quiet", branch)
        // The name Pre would take first is someone's.
        try await s.git("branch", branch + "-2", "main")
        let second = try await commit("Two")
        #expect(s.sync.returned(one.chosen.id, root: s.repo, host: s.host.id)?.hold == .checkedOut)
        #expect(try await delete(s, one.chosen))
        #expect(person.asked.last?.message.contains("kept in a local branch") == true)
        #expect(try await s.git("rev-parse", "refs/heads/" + branch) == first)
        #expect(try await s.git("rev-parse", "refs/heads/" + branch + "-3") == second)
        #expect(try await s.git("status", "--porcelain") == "")
        #expect(try await s.git("symbolic-ref", "--short", "HEAD") == branch)
        #expect(try await s.git("for-each-ref", "refs/pre/worktrees/") == "")
    }

    @Test func reconnectingBringsCommitsMadeMeanwhile() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let one = try await make(s), repository = Repository()
        repository.git = GitWorkspace(root: s.repo, status: GitStatus(porcelain: Data()), canTrashUntracked: true, commits: [])
        let following = s.sync.followWorktrees(for: repository.$git)
        defer { following.cancel() }
        try await s.git("commit", "--quiet", "--allow-empty", "-m", "Offline", at: one.path)
        let tip = try await s.git("rev-parse", "HEAD", at: one.path)

        #expect((try? await s.git("rev-parse", "--verify", "--quiet", "refs/heads/" + one.chosen.branch)) == nil)
        var returns = 0
        s.sync.commitsReturned = { _ in returns += 1 }
        try await s.connectSession()
        try await s.waitUntil { returns > 0 }
        #expect(try await s.git("rev-parse", "refs/heads/" + one.chosen.branch) == tip)
        try await Task.sleep(for: .milliseconds(200))
        #expect(returns == 1)
    }

    /// Another repository put where an idle folder was is left alone.
    @Test func aReplacedIdleFolderIsLeftAlone() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let person = Person(s.sync)
        let old = try await make(s)
        #expect(try await delete(s, old.chosen))
        #expect(person.asked.map(\.kind) == [.delete])
        try FileManager.default.removeItem(atPath: old.path)
        try s.write("theirs\n", "b.txt", at: old.path)
        for arguments in [["init", "--quiet"], ["add", "b.txt"], ["-c", "user.name=T", "-c", "user.email=t@example.com", "commit", "--quiet", "-m", "theirs"]] {
            _ = try await GitSnapshot.runner.data(arguments, in: old.path)
        }
        try s.write("unsaved work\n", "b.txt", at: old.path)
        let made = try await make(s)
        #expect(made.path != old.path && read(made.path + "/a.txt") == "a\n")
        #expect(read(old.path + "/b.txt") == "unsaved work\n")
    }

    /// A version only the index has is work too.
    @Test func stagedOnlyWorkIsKept() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", "b.txt": "b\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let person = Person(s.sync)
        try await s.git("config", "user.name", "T")
        try await s.git("config", "user.email", "t@example.com")
        let one = try await make(s)
        try s.write("staged\n", "a.txt", at: one.path)
        _ = try await GitSnapshot.runner.data(["add", "a.txt"], in: one.path)
        try s.write("a\n", "a.txt", at: one.path)
        try s.write("edit\n", "b.txt", at: one.path)
        let list = try await s.sync.changesSource(root: s.repo, host: s.host).source.changeList(of: one.chosen.id)
        #expect(list.entries.map(\.path) == ["b.txt"])
        await #expect(throws: (any Error).self) {
            try await s.sync.commit(one.chosen.id, revision: list.revision, message: "Work", root: s.repo, on: s.host)
        }
        #expect(try await s.git("show", ":a.txt", at: one.path) == "staged")
        try s.write("b\n", "b.txt", at: one.path)
        person.accepts = { $0 != .discard }
        #expect(try await !delete(s, one.chosen))
        #expect(person.asked.last?.message.contains("1 file with changes only staged") == true)
        #expect(try await s.git("show", ":a.txt", at: one.path) == "staged")
    }

    @Test func nothingIsDeletedWhileSomethingRunsThere() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let person = Person(s.sync)
        let one = try await make(s), two = try await make(s)
        let ready = try await s.sync.ready(for: s.repo, on: s.host, worktree: one.chosen, purpose: .terminal)
        defer { ready.connection.close() }
        let shell = try await RemoteTerminal.start(in: ready.worktree, path: ready.path, place: .syncedFolder, chosen: one.chosen,
                                                   host: s.host, over: ready.connection)
        #expect(shell.place == .worktree && shell.placeTitle == "Scratch · \(one.chosen.branch)")
        #expect(try await !delete(s, one.chosen))
        #expect(person.asked.map(\.kind) == [.delete] && s.sync.worktreeProblem != nil && exists(one.path))
        #expect(try await delete(s, two.chosen))
        await ready.connection.abandon(shell.run.id)
    }
}

@MainActor
struct ChatPlaceTests {
    /// Editing chats wait only for others in the same folder.
    @Test func editingChatsQueuePerFolder() throws {
        let host = TaskHost.remote(id: UUID(), name: "nuc")
        func place(_ id: String?) -> ChatPlace { ChatPlace(host: host, worktree: id.map { ChosenWorktree(id: $0, branch: "b-" + $0) }) }
        #expect(place(nil).sharesFiles(with: place(nil)))
        #expect(place("1").sharesFiles(with: place("1")))
        #expect(!place(nil).sharesFiles(with: place("1")))
        #expect(!place("1").sharesFiles(with: place(nil)))
        #expect(!place("1").sharesFiles(with: place("2")))
        #expect(!place("1").sharesFiles(with: ChatPlace(host: .thisMac)))
    }
}
