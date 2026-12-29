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
        for path in [".env", "deep", "new.txt", ".pre"] { #expect(!exists(old.path + "/" + path), "\(path)") }
        #expect(read(old.path + "/a.txt") == "a\n" && exists(old.path + "/kept.log") && exists(old.path + "/.venv/lib/cacert.pem"))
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
