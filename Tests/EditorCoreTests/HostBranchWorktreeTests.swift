import EditorCore
import Foundation
import PreCore
import PreHostClient
@testable import PreServer
import Testing

/// One worktree on a host for each local branch, over a real `ServerOwner` in a scratch home.
@MainActor @Suite struct HostBranchWorktreeTests {
    /// A device with its own repository.
    @MainActor final class Device {
        let repo: URL, connection: HostConnection, id = UUID()
        let git = BranchTransferGit.system

        init(_ repo: URL, _ connection: HostConnection) { (self.repo, self.connection) = (repo, connection) }

        @discardableResult func run(_ args: String..., at folder: String? = nil) async throws -> String {
            let output = await ProcessRunner.shared.run(ProcessRequest(
                executable: "/usr/bin/git", arguments: Array(args), workingDirectory: folder.map { URL(fileURLWithPath: $0) } ?? repo,
                environmentAdditions: ["GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@t"]))
            guard output.outcome.isSuccess else { throw ServerFailure.git(message: output.stderrText) }
            return output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func write(_ text: String, _ path: String, at folder: String? = nil) throws {
            let url = (folder.map { URL(fileURLWithPath: $0) } ?? repo).appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        func read(_ path: String, at folder: String? = nil) -> String? { try? String(contentsOfFile: (folder ?? repo.path) + "/" + path, encoding: .utf8) }

        @discardableResult func commit(_ text: String, _ path: String, at folder: String? = nil) async throws -> CommitID {
            try write(text, path, at: folder)
            try await run("add", "-f", "--", path, at: folder)
            try await run("commit", "--quiet", "-m", "Edit " + path, at: folder)
            return try CommitID(await run("rev-parse", "HEAD", at: folder))
        }

        func send(_ commit: CommitID) async throws {
            _ = try await connection.send(commit: commit) { try await self.git.bundle(commit, $0, self.repo) }
        }

        /// As a run on the branch checked out here would.
        @discardableResult func ensure() async throws -> EnsuredBranchWorktree {
            let here = try await git.checkout(repo)
            try await send(here.head)
            try await connection.setProjectFolder("~/work/app", initialCommit: here.initialCommit)
            return try await connection.ensureBranchWorktree(here.branch, at: here.head)
        }

        /// Get the host's commits of a branch and move the local one. Returns the files in the way.
        func pull(_ branch: String = "main") async throws -> [String] {
            let commit = try #require(try await status(branch)?.head)
            let known = try await git.known(commit, repo), bundle = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: bundle) }
            if !known.isHere { try await connection.downloadCommits(ofBranch: branch, at: commit, excluding: known.tips, to: bundle) }
            try await git.receive(known.isHere ? nil : bundle, commit, id, branch, repo)
            #expect(try await run("rev-parse", BranchTransferGit.trackingRef(id, branch)) == commit.value)
            return try await git.fastForward(branch, commit, repo)
        }

        func status(_ branch: String = "main") async throws -> BranchWorktreeStatus? {
            try await connection.branchWorktrees().first { $0.branch == branch }
        }
    }

    @MainActor final class Host {
        let home: String, owner: ServerOwner, line: SocketTransport, workspace = Identity<Workspace>()

        init() throws {
            let folder = FileManager.default.temporaryDirectory.path + "/hb-" + UUID().uuidString.prefix(8)
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            // As the host names it, with `/var` resolved.
            home = try #require(WorktreeFiles.canonical(folder))
            let runtime = try RuntimeDirectory.prepare(home: home)
            line = SocketTransport(path: runtime.socketPath)
            owner = try #require(try ServerOwner.start(runtime: runtime, home: home, release: line.artifact.release))
        }

        func device(_ name: String = "app", from other: Device? = nil) async throws -> Device {
            let repo = URL(fileURLWithPath: home + "/devices/" + name)
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            let device = Device(repo, try await line.open(workspace))
            if let other {
                try await device.run("clone", "--quiet", other.repo.path, ".")
            } else {
                try await device.run("init", "--quiet", "--initial-branch=main")
                try device.write("*.log\n", ".gitignore")
                try device.write("b\n", "b.txt")
                try await device.run("add", "-A")
                try await device.commit("a\n", "a.txt")
            }
            return device
        }

        var records: String { home + "/.pre/projects/\(workspace.value.uuidString.lowercased())/branches" }
        func record() throws -> String {
            records + "/" + (try #require(try FileManager.default.contentsOfDirectory(atPath: records).first { $0.hasSuffix(".json") }))
        }
        var folders: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: home + "/work/app")) ?? []).sorted() }

        func end() {
            owner.shutdown()
            try? FileManager.default.removeItem(atPath: home)
        }
    }

    private let author = GitIdentity(name: "Person", email: "person@example.com")

    private func message(_ body: () async throws -> Void) async -> String {
        do { try await body() } catch { return error.localizedDescription }
        return ""
    }

    @Test func workspaceKeepsItsHostCheckout() async throws {
        let host = try Host(), mac = try await host.device()
        defer { host.end() }
        let initial = try await mac.ensure().status
        let id = try #require(initial.worktree)
        let head = try #require(initial.head)
        let binding = WorkspaceCheckout(id: id, branch: "main")
        let next = try await mac.connection.ensureBranchWorktree("topic", at: head, checkout: binding).status
        #expect(next.worktree == id && next.path == initial.path && next.branch == "topic")
        let main = try await mac.ensure().status
        #expect(main.worktree != id)
        let topic = WorkspaceCheckout(id: id, branch: "topic")
        // The worktree already on a branch wins over the workspace's own.
        #expect(try await mac.connection.ensureBranchWorktree("main", at: head, checkout: topic).status.worktree == main.worktree)
        try mac.write("pending", "scratch.txt", at: next.path)
        let dirty = await message { _ = try await mac.connection.ensureBranchWorktree("other", at: head, checkout: topic) }
        #expect(!dirty.isEmpty)
        #expect(try await mac.status("topic")?.worktree == id)
        #expect(mac.read("scratch.txt", at: next.path) == "pending")
    }

    @Test func aWorkspaceWhoseHostCheckoutIsGoneGetsAnother() async throws {
        let host = try Host(), mac = try await host.device()
        defer { host.end() }
        let first = try await mac.ensure().status
        let id = try #require(first.worktree), head = try #require(first.head)
        let stale = WorkspaceCheckout(id: id, branch: "main")
        // Another workspace or device moved it on.
        _ = try await mac.connection.ensureBranchWorktree("topic", at: head, checkout: stale)
        let second = try await mac.connection.ensureBranchWorktree("main", at: head, checkout: stale).status
        #expect(second.worktree != id && second.branch == "main")
        #expect(try await mac.status("topic")?.worktree == id)
        // Deleted, then used on another branch.
        let gone = WorkspaceCheckout(id: try #require(second.worktree), branch: "main")
        try await mac.connection.removeBranchWorktree("main", haves: [head], discardingWork: true)
        let third = try await mac.connection.ensureBranchWorktree("other", at: head, checkout: gone).status
        #expect(third.worktree != nil && third.worktree != gone.id && third.worktree != id && third.branch == "other")
    }

    @Test func aBranchGetsOneWorktreeThatFollowsThisDevice() async throws {
        let host = try Host(), mac = try await host.device()
        defer { host.end() }
        let made = try await mac.ensure()
        let path = host.home + "/work/app/main"
        #expect(made.relation == .equal && made.hold == nil && made.status.path == path && made.status.isClean && made.status.worktree != nil && !made.status.inUse)
        #expect(try await mac.run("symbolic-ref", "HEAD", at: path) == "refs/heads/main")
        #expect(try await mac.ensure().status == made.status)

        // Ahead here, with nothing uncommitted there.
        let second = try await mac.commit("a2\n", "a.txt")
        let moved = try await mac.ensure()
        #expect(moved.relation == .equal && moved.status.head == second && mac.read("a.txt", at: path) == "a2\n")

        // An ignored file there that the new commit has.
        try mac.write("theirs\n", "new.log", at: path)
        let third = try await mac.commit("ours\n", "new.log")
        var held = try await mac.ensure()
        #expect(held.relation == .localAhead && held.hold == .ignoredFiles(["new.log"]) && held.status.head == second)
        #expect(mac.read("new.log", at: path) == "theirs\n")
        try FileManager.default.removeItem(atPath: path + "/new.log")

        // Any uncommitted edit, even to a file the commit leaves alone.
        try mac.write("edit\n", "b.txt", at: path)
        held = try await mac.ensure()
        #expect(held.relation == .localAhead && held.hold == .uncommittedEdits && held.status.head == second && held.status.changedFiles == 1)
        #expect(mac.read("b.txt", at: path) == "edit\n" && mac.read("new.log", at: path) == nil)

        // Resetting needs the state the person saw.
        let seen = held.status
        try mac.write("more\n", "extra.txt", at: path)
        try mac.write("keep\n", "cache.log", at: path)
        #expect(await message { _ = try await mac.connection.resetBranchWorktree(seen, to: third) }.contains("changed since you looked"))
        #expect(mac.read("b.txt", at: path) == "edit\n")
        let reset = try await mac.connection.resetBranchWorktree(try #require(try await mac.status()), to: third)
        #expect(reset.head == third && reset.isClean && !reset.inUse && mac.read("b.txt", at: path) == "b\n")
        #expect(mac.read("extra.txt", at: path) == nil && mac.read("cache.log", at: path) == "keep\n")

        // Names that clean up to the same folder.
        for branch in ["topic/one", "topic-one", "-odd-"].prefix(2) {
            try await mac.run("switch", "--quiet", "-c", branch)
            try await mac.ensure()
        }
        #expect(host.folders == ["main", "topic-one", "topic-one-2"])
        #expect(try await mac.connection.branchWorktrees().map(\.branch) == ["main", "topic-one", "topic/one"])
        #expect(await message { _ = try await mac.connection.ensureBranchWorktree("topic", at: third) }.contains("“topic/one”"))
        #expect(await message { _ = try await mac.connection.setProjectFolder("~/.pre/x") }.contains("~/.pre"))
    }

    @Test func commitsMadeThereComeBackOnlyWhereNothingIsInTheWay() async throws {
        let host = try Host(), mac = try await host.device()
        defer { host.end() }
        let path = try await mac.ensure().status.path
        try mac.write("a1\n", "a.txt", at: path)
        let list = try await mac.connection.changes(inBranch: "main")
        let first = try await mac.connection.commit(branch: "main", revision: list.revision, message: "There", author: author, signingOff: true, skippingHooks: false).commit
        #expect(try await mac.ensure().relation == .remoteAhead)
        #expect(try await mac.pull() == [])
        #expect(try await mac.run("rev-parse", "HEAD") == first?.value && mac.read("a.txt") == "a1\n")
        #expect(try await mac.run("log", "-1", "--format=%an %B") == "Person There\n\nSigned-off-by: Person <person@example.com>")
        #expect(try await mac.ensure().relation == .equal)

        // Edits the commits leave alone stay, staged ones too.
        try await mac.commit("a2\n", "a.txt", at: path)
        try mac.write("mine\n", "b.txt")
        try await mac.run("add", "b.txt")
        try mac.write("mine\n", "own.txt")
        #expect(try await mac.pull() == [])
        #expect(mac.read("a.txt") == "a2\n")
        #expect(try await mac.run("status", "--porcelain") == "M  b.txt\n?? own.txt")

        // An edited file, an untracked one and an ignored one.
        try await mac.commit("b3\n", "b.txt", at: path)
        try await mac.commit("theirs\n", "own.txt", at: path)
        let last = try await mac.commit("theirs\n", "own.log", at: path)
        try mac.write("mine\n", "own.log")
        let head = try await mac.run("rev-parse", "HEAD")
        #expect(try await mac.pull() == ["b.txt", "own.log", "own.txt"])
        #expect(try await mac.run("rev-parse", "HEAD") == head)
        #expect(["b.txt", "own.txt", "own.log"].allSatisfy { mac.read($0) == "mine\n" })

        // A branch that isn't checked out here, then one that is in another worktree.
        try await mac.run("stash", "--quiet", "--all")
        try await mac.run("switch", "--quiet", "-c", "other")
        #expect(try await mac.pull() == [])
        #expect(try await mac.run("rev-parse", "main") == last.value && mac.read("own.txt") == nil)
        let linked = host.home + "/devices/linked"
        try await mac.run("worktree", "add", "--quiet", linked, "main")
        try await mac.commit("b4\n", "b.txt", at: path)
        #expect(try await mac.pull() == [])
        #expect(mac.read("b.txt", at: linked) == "b4\n")
    }

    @Test func divergedOrUnusableBranchesChangeNothing() async throws {
        let host = try Host(), mac = try await host.device()
        defer { host.end() }
        let path = try await mac.ensure().status.path
        let there = try await mac.commit("there\n", "a.txt", at: path), here = try await mac.commit("here\n", "b.txt")
        let ensured = try await mac.ensure()
        #expect(ensured.relation == .diverged && ensured.hold == nil && ensured.status.head == there)
        #expect(await message { _ = try await mac.pull() }.contains("commits on this device"))
        #expect(try await mac.git.relation(here, there, mac.repo) == .diverged)
        #expect(try await mac.run("rev-parse", "HEAD") == here.value)

        try await mac.run("checkout", "--quiet", "--detach")
        #expect(await message { try await mac.ensure() } == "Check out a branch to run on a host.")
        try await mac.run("switch", "--quiet", "--orphan", "empty")
        #expect(await message { try await mac.ensure() } == "Make a first commit to run on a host.")
    }

    @Test func devicesShareABranchsWorktree() async throws {
        let host = try Host(), mac = try await host.device(), pad = try await host.device("pad", from: mac)
        defer { host.end() }
        async let one = mac.ensure()
        async let two = pad.ensure()
        let (first, second) = try await (one, two)
        #expect(first.status.path == second.status.path && first.status.worktree == second.status.worktree && host.folders == ["main"])

        let newer = try await pad.commit("pad\n", "a.txt")
        #expect(try await pad.ensure().relation == .equal)
        #expect(try await mac.ensure().relation == .remoteAhead)
        #expect(try await mac.pull() == [])
        #expect(try await mac.run("rev-parse", "HEAD") == newer.value)

        // Each has a commit the other lacks. The host keeps the first, and the second learns of it.
        try await mac.commit("mac\n", "b.txt")
        try await pad.commit("pad 2\n", "a.txt")
        #expect(try await mac.ensure().relation == .equal)
        #expect(try await pad.ensure().relation == .diverged)
        #expect(mac.read("b.txt", at: first.status.path) == "mac\n" && mac.read("a.txt", at: first.status.path) == "pad\n")
    }

    @Test func mergingOnTheHost() async throws {
        let host = try Host(), mac = try await host.device()
        defer { host.end() }
        try await mac.run("branch", "topic")
        let main = try await mac.commit("main\n", "a.txt")
        try await mac.send(main)
        try await mac.run("switch", "--quiet", "topic")
        let path = try await mac.ensure().status.path

        // The same branch, diverged.
        let there = try await mac.commit("there\n", "there.txt", at: path), here = try await mac.commit("here\n", "here.txt")
        try await mac.ensure()
        try mac.write("edit\n", "b.txt", at: path)
        #expect(await message { _ = try await mac.connection.merge(here, of: "topic", intoBranch: "topic", author: author) }.contains("uncommitted changes"))
        try mac.write("b\n", "b.txt", at: path)
        let both = try await mac.connection.merge(here, of: "topic", intoBranch: "topic", author: author)
        #expect(both.conflicts == [])
        #expect(try await mac.run("log", "-1", "--format=%P %an %s", at: path) == "\(there) \(here) Person Merge device and host commits on topic")
        #expect(try await mac.ensure().relation == .remoteAhead)

        // Another branch, with a conflict that's cancelled after an edit, then resolved.
        try await mac.commit("topic\n", "a.txt", at: path)
        let before = try #require(try await mac.status("topic")?.head)
        #expect(try await mac.connection.merge(main, of: "main", intoBranch: "topic", author: author) == BranchMergeResult(commit: before, conflicts: ["a.txt"]))
        var status = try #require(try await mac.status("topic"))
        #expect(status.operation == "merge" && status.conflicts == ["a.txt"] && !status.isClean && status.head == before)
        #expect(await message { _ = try await mac.connection.merge(main, of: "main", intoBranch: "topic", author: author) }.contains("in progress"))
        try mac.write("resolving\n", "a.txt", at: path)
        try await mac.connection.cancelMerge(inBranch: "topic")
        status = try #require(try await mac.status("topic"))
        #expect(status.isClean && status.head == before && mac.read("a.txt", at: path) == "topic\n")

        _ = try await mac.connection.merge(main, of: "main", intoBranch: "topic", author: author)
        var list = try await mac.connection.changes(inBranch: "topic")
        #expect(await message { _ = try await mac.connection.commit(branch: "topic", revision: list.revision, message: "M", author: author, signingOff: false, skippingHooks: false) }
            .contains("still has a conflict"))
        try mac.write("both\n", "a.txt", at: path)
        list = try await mac.connection.changes(inBranch: "topic")
        let review = try await mac.connection.review(branch: "topic")
        #expect(list.entries.map(\.path) == ["a.txt"] && Array(review.files.keys) == ["a.txt"])
        _ = try await mac.connection.commit(branch: "topic", revision: list.revision, message: "Merge main", author: author, signingOff: false, skippingHooks: false)
        #expect(try await mac.run("log", "-1", "--format=%P", at: path) == "\(before) \(main)")
        #expect(try await mac.status("topic")?.isClean == true)
    }

    @Test func aMergeNeverWritesOverIgnoredFiles() async throws {
        let host = try Host(), mac = try await host.device()
        defer { host.end() }
        try await mac.commit("t\n", "folder/t.txt")
        let path = try await mac.ensure().status.path
        try await mac.commit("there\n", "a.txt", at: path)
        try mac.write("mine\n", "config.log", at: path)
        try mac.write("mine\n", "folder/own.log", at: path)
        // An ignored file becomes a folder, and a folder that has one becomes a file.
        try await mac.commit("theirs\n", "config.log/config")
        try await mac.run("rm", "-rq", "folder")
        let here = try await mac.commit("file\n", "folder")
        try await mac.send(here)
        let status = try #require(try await mac.status())
        for attempt in [await message { _ = try await mac.connection.merge(here, of: "main", intoBranch: "main", author: author) },
                        await message { _ = try await mac.connection.resetBranchWorktree(status, to: here) }] {
            #expect(attempt.contains("config.log, folder/own.log"))
        }
        #expect(mac.read("config.log", at: path) == "mine\n" && mac.read("folder/own.log", at: path) == "mine\n")
        #expect(try await mac.status()?.head == status.head)
    }

    @Test func cancellingAMergeKeepsOtherEdits() async throws {
        let host = try Host(), mac = try await host.device()
        defer { host.end() }
        for name in ["clean.txt", "gone.txt", "staged.txt"] { try await mac.commit(name, name) }
        let path = try await mac.ensure().status.path
        try await mac.commit("there\n", "a.txt", at: path)
        for name in ["a.txt", "clean.txt", "gone.txt", "new.txt"] { try await mac.commit("here\n", name) }
        let here = try CommitID(await mac.run("rev-parse", "HEAD"))
        try await mac.send(here)
        #expect(try await mac.connection.merge(here, of: "main", intoBranch: "main", author: author).conflicts == ["a.txt"])
        // The merge's own files, resolved, edited and deleted, then others.
        try mac.write("resolved\n", "a.txt", at: path)
        try await mac.run("add", "a.txt", at: path)
        try mac.write("edited\n", "clean.txt", at: path)
        try mac.write("edited\n", "new.txt", at: path)
        try FileManager.default.removeItem(atPath: path + "/gone.txt")
        for name in ["b.txt", "staged.txt", "added.txt", "loose.txt"] { try mac.write("own\n", name, at: path) }
        try await mac.run("add", "staged.txt", "added.txt", at: path)
        try await mac.connection.cancelMerge(inBranch: "main")
        #expect(try await mac.run("status", "--porcelain", at: path) == "M b.txt\n M staged.txt\n?? added.txt\n?? loose.txt")
        #expect(["b.txt", "staged.txt", "added.txt", "loose.txt"].allSatisfy { mac.read($0, at: path) == "own\n" })
        #expect(mac.read("a.txt", at: path) == "there\n" && mac.read("clean.txt", at: path) == "clean.txt")
        #expect(try await mac.status()?.operation == nil)
    }

    @Test func requestsWaitForAWorktreeBeingCheckedOut() async throws {
        let host = try Host(), mac = try await host.device()
        defer { host.end() }
        _ = try await mac.ensure()
        // The host takes two seconds to write this file.
        let repository = host.home + "/.pre/projects/\(host.workspace.value.uuidString.lowercased())/repository"
        try await mac.run("config", "filter.slow.smudge", "sleep 2; cat", at: repository)
        try await mac.run("switch", "--quiet", "-c", "slow")
        try await mac.commit("*.slow filter=slow\n", ".gitattributes")
        let tip = try await mac.commit("slow\n", "x.slow")
        try await mac.send(tip)
        let connection = mac.connection, folder = host.home + "/work/app/slow"
        async let first = connection.ensureBranchWorktree("slow", at: tip)
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: folder) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(FileManager.default.fileExists(atPath: folder) && !FileManager.default.fileExists(atPath: folder + "/x.slow"))
        async let second = connection.ensureBranchWorktree("slow", at: tip)
        async let list = connection.branchWorktrees()
        async let changes = connection.changes(inBranch: "slow")
        async let cleaned: Void = connection.cleanBranchWorktree("slow")
        let (one, two, listed, changed) = try await (first, second, list, changes)
        try await cleaned
        #expect(one.status.worktree == two.status.worktree && two.relation == .equal && changed.entries.isEmpty)
        #expect(listed.map(\.branch) == ["main", "slow"] && listed.allSatisfy(\.isClean))
    }

    @Test func hookAdditionsAreKeptOrUndone() async throws {
        let host = try Host(), mac = try await host.device()
        defer { host.end() }
        let path = try await mac.ensure().status.path, hook = host.home + "/hooks/pre-commit"
        try mac.write("#!/bin/sh\necho made > made.txt; git add made.txt\n", "hooks/pre-commit", at: host.home)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
        try await mac.run("config", "core.hooksPath", host.home + "/hooks", at: path)
        let before = try await mac.status()?.head
        for undoing in [true, false] {
            try mac.write("edit\n", "a.txt", at: path)
            let list = try await mac.connection.changes(inBranch: "main")
            let made = try await mac.connection.commit(branch: "main", revision: list.revision, message: "Work", author: author, signingOff: false, skippingHooks: false)
            let commit = try #require(made.commit)
            #expect(made.additions?.files == ["made.txt"])
            #expect(try await mac.status()?.hookAdditions?.commit == commit)
            try await mac.connection.settleHookAdditions(inBranch: "main", commit: commit, undoing: undoing)
            let status = try #require(try await mac.status())
            #expect(status.hookAdditions == nil && status.head == (undoing ? before : commit) && mac.read("a.txt", at: path) == "edit\n")
            if undoing { try FileManager.default.removeItem(atPath: path + "/made.txt") }
        }
    }

    @Test func workAndRunsKeepAWorktree() async throws {
        let host = try Host(), mac = try await host.device()
        defer { host.end() }
        let made = try await mac.ensure().status, haves = [try #require(made.head)]
        let worktree = Worktree(id: try #require(made.worktree), workspace: host.workspace, host: Identity())
        func remove(haves: [CommitID], discarding: Bool = false) async -> String {
            await message { try await mac.connection.removeBranchWorktree("main", haves: haves, discardingWork: discarding) }
        }

        // Files are read and reverted by branch.
        #expect(try await mac.connection.readFile("a.txt", inBranch: "main").data == Data("a\n".utf8))
        try mac.write("edit\n", "a.txt", at: made.path)
        try await mac.connection.revertFile("a.txt", inBranch: "main", from: Data("edit\n".utf8), to: Data("a\n".utf8))
        #expect(try await mac.status()?.isClean == true)

        // While a task runs, nothing moves it and even a confirmed deletion is refused.
        let run = try await mac.connection.startTask(worktree, task: RemoteTaskSpec(label: "Wait", command: "read x < /dev/null; while [ ! -e done ]; do sleep 0.1; done", shell: true))
        let newer = try await mac.commit("newer\n", "a.txt")
        let held = try await mac.ensure()
        #expect(held.relation == .localAhead && held.hold == .running && held.status.inUse)
        #expect(await message { _ = try await mac.connection.resetBranchWorktree(held.status, to: newer) }.contains("task is running"))
        #expect(await remove(haves: haves, discarding: true) != "")
        #expect(await message { try await mac.connection.cleanBranchWorktree("main") } != "")
        #expect(FileManager.default.fileExists(atPath: made.path))
        try mac.write("", "done", at: made.path)
        for _ in 0..<200 {
            guard try await mac.status()?.inUse == true else { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let changes = try await mac.connection.call(.chatChanges(worktree: worktree.id.value.uuidString.lowercased(), run: run.run.id))
        if case .worktreeChanges(let changes) = changes { #expect(Array(changes.files.keys) == ["done"]) } else { Issue.record("\(changes)") }

        // Edits, then commits this device lacks, ask first.
        #expect(await remove(haves: haves).contains("1 uncommitted file"))
        try FileManager.default.removeItem(atPath: made.path + "/done")
        try mac.write("cache\n", "x.log", at: made.path)
        try await mac.connection.cleanBranchWorktree("main")
        #expect(mac.read("x.log", at: made.path) == nil)
        let own = try await mac.commit("own\n", "b.txt", at: made.path)
        #expect(await remove(haves: haves).contains("1 commit that isn’t on this device"))
        #expect(FileManager.default.fileExists(atPath: made.path))
        // The device has it, though it names a commit the host doesn't know too.
        #expect(await remove(haves: [own, newer]) == "")
        #expect(host.folders == [] && !FileManager.default.fileExists(atPath: host.home + "/work/app"))
        #expect(try await mac.connection.branchWorktrees() == [])
        #expect(try await mac.ensure().relation == .equal)
    }

    @Test func aFolderWithoutAUsableRecordIsNamedAndLeftAlone() async throws {
        let host = try Host(), mac = try await host.device()
        defer { host.end() }
        let path = try await mac.ensure().status.path, record = try host.record(), saved = try Data(contentsOf: URL(fileURLWithPath: record))
        let own = try await mac.commit("own\n", "b.txt", at: path)

        for (contents, why) in [(Data("{".utf8), "can’t read its record"), (nil, "has no record")] {
            if let contents { try contents.write(to: URL(fileURLWithPath: record)) } else { try FileManager.default.removeItem(atPath: record) }
            let status = try #require(try await mac.status())
            #expect(status.problem?.contains(path) == true && status.problem?.contains(why) == true && status.worktree == nil && status.head == own && !status.isClean)
            for attempt in [
                await message { try await mac.ensure() },
                await message { try await mac.connection.removeBranchWorktree("main", haves: [], discardingWork: true) },
                await message { _ = try await mac.connection.changes(inBranch: "main") }
            ] { #expect(attempt.contains(path) && attempt.contains(why)) }
            #expect(host.folders == ["main"] && mac.read("b.txt", at: path) == "own\n")
        }
        // Its commits can still be brought here.
        #expect(try await mac.pull() == [])
        #expect(try await mac.run("rev-parse", "HEAD") == own.value)

        // Switched to another branch there, and back.
        try saved.write(to: URL(fileURLWithPath: record))
        try await mac.run("switch", "--quiet", "--detach", at: path)
        #expect(await message { try await mac.ensure() }.contains(path))
        #expect(try await mac.status()?.problem?.contains("not on a branch") == true)
        try await mac.run("switch", "--quiet", "main", at: path)
        #expect(try await mac.ensure().relation == .equal)

        // With the folder gone, the branch and its commits are still there to make it again.
        let last = try await mac.commit("last\n", "b.txt", at: path)
        try FileManager.default.moveItem(atPath: host.home + "/work", toPath: host.home + "/away")
        #expect(await message { try await mac.ensure() }.contains("may not be mounted"))
        try FileManager.default.moveItem(atPath: host.home + "/away", toPath: host.home + "/work")
        try FileManager.default.removeItem(atPath: path)
        let again = try await mac.ensure()
        #expect(again.status.path == path && again.status.head == last && again.relation == .remoteAhead && host.folders == ["main"])
    }

    @Test func approvalsThatCantBeReadArentTakenAsNone() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "approvals-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "projects.json"), project = Identity<Workspace>(), host = UUID()
        #expect(try HostProjectIDs.load(from: url).project(for: folder, on: host) == nil)
        try HostProjectIDs.set(project, for: folder, on: host, in: url)
        let loaded = try HostProjectIDs.load(from: url)
        #expect(loaded.project(for: folder, on: host) == project && loaded.project(for: folder, on: UUID()) == nil)
        try Data("{".utf8).write(to: url)
        #expect(throws: HostProjectIDs.Unreadable.self) { try HostProjectIDs.load(from: url) }
        #expect(throws: HostProjectIDs.Unreadable.self) { try HostProjectIDs.set(project, for: folder, on: host, in: url) }
        #expect(try Data(contentsOf: url) == Data("{".utf8))
    }
}
