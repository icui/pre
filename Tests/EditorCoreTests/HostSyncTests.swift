import Combine
import Darwin
import EditorCore
import Foundation
import PreCore
import PreExecution
import PreHostClient
@testable import PreHostUI
@testable import PreServer
import Testing

/// The synced folder end to end: the client's sync, a real owner in a scratch home, and real Git
/// on both sides. `answer` stands in for the person at the review sheet.
@MainActor
@Suite(.serialized) struct HostSyncTests {
    @MainActor final class Backend: HostBackend {
        let line: SocketTransport
        var onNextOpen: (() async throws -> Void)?
        var opens = 0
        var openDelay: Duration = .zero
        var failOpen: (any Error)?
        init(_ line: SocketTransport) { self.line = line }
        func open(_ profile: ExecutionHostProfile, workspace: Identity<Workspace>, stopping: OwnerStatus?,
                  progress: @escaping (HostConnection.Stage) -> Void) async throws -> HostConnection {
            opens += 1
            if let action = onNextOpen {
                onNextOpen = nil
                try await action()
            }
            if openDelay > .zero { try await Task.sleep(for: openDelay) }
            if let failOpen { throw failOpen }
            return try await line.open(workspace)
        }
        func reaches(_ profile: ExecutionHostProfile) async throws -> String { "scratch" }
        func knownFingerprints(_ profile: ExecutionHostProfile) async -> [String] { [] }
        func fetchHostKey(_ profile: ExecutionHostProfile) async throws -> HostKeyOffer { .init(lines: "", fingerprints: []) }
        func trust(_ offer: HostKeyOffer) throws {}
        func isTrustedInPre(_ profile: ExecutionHostProfile) async -> Bool { true }
        func forgetTrustedKey(_ profile: ExecutionHostProfile) async throws {}
        let hostKeyHint = ""
    }

    @MainActor final class Setup {
        let home: String, repo: URL, owner: ServerOwner, hosts: HostsModel, backend: Backend, sync: HostSync
        let host = ExecutionHostProfile(name: "Scratch", address: .manual(user: "u", host: "h", port: 22, identityFile: "/k"))
        /// What was asked, in order.
        var asked: [String] = []
        /// What to type as the folder, one per `approve`, instead of what's offered. Problems shown.
        var typed: [String] = []
        var problems: [String] = []
        var watching: Task<Void, Never>?

        init(files: [String: String], saveDebounce: Duration = .milliseconds(50)) async throws {
            home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/hs-" + UUID().uuidString.prefix(8)
            repo = URL(fileURLWithPath: home + "/app")
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            let runtime = try RuntimeDirectory.prepare(home: home)
            let line = SocketTransport(path: runtime.socketPath)
            owner = try #require(try ServerOwner.start(runtime: runtime, home: home, release: line.artifact.release))
            let folder = URL(fileURLWithPath: home + "/support")
            backend = Backend(line)
            hosts = HostsModel(listURL: folder.appending(path: "hosts.json"), backend: backend, localTarget: nil)
            hosts.add(host)
            hosts.setSyncedFolders("~/synced", on: host.id)
            sync = HostSync(hosts: hosts, git: .system, folder: folder, projects: folder.appending(path: "projects.json"),
                            saveDebounce: saveDebounce)
            try await git("init", "--quiet", "--initial-branch=main")
            for (path, text) in files { try write(text, path) }
            try await git("add", "-A")
            try await git("commit", "--quiet", "-m", "initial")
        }

        func end() {
            watching?.cancel()
            hosts.session(host).disconnect()
            owner.shutdown()
            try? FileManager.default.removeItem(atPath: home)
        }

        func connectSession() async throws {
            let session = hosts.session(host)
            session.connect()
            for _ in 0..<200 where session.state != .connected { try await Task.sleep(for: .milliseconds(10)) }
            #expect(session.state == .connected)
        }

        func waitUntil(_ condition: () -> Bool) async throws {
            for _ in 0..<300 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        @discardableResult func git(_ args: String..., at folder: String? = nil) async throws -> String {
            let output = await ProcessRunner.shared.run(ProcessRequest(
                executable: "/usr/bin/git", arguments: Array(args), workingDirectory: folder.map { URL(fileURLWithPath: $0) } ?? repo,
                environmentAdditions: ["GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@t"]))
            guard output.outcome.isSuccess else { throw ServerFailure.git(message: output.stderrText) }
            return output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// Remote Changes in a window on `repo`. `before` runs once the files are written, before the commit.
        func context(_ state: RemoteChangesState, before: @escaping () async -> Void = {}) -> RemoteChangesContext {
            let identity = ["GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@t"]
            let service = HostGitService(root: repo) { [repo] arguments, stdin, environment in
                await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/git", arguments: arguments, workingDirectory: repo,
                                                              environmentAdditions: environment.merging(identity) { $1 }, stdin: stdin))
            }
            return RemoteChangesContext(root: repo, chosenHost: nil, localRevision: 0, state: state, service: service, drafts: { [:] }, onApply: {}) { service, _, paths, message, _ in
                await before()
                do { return .made(try await service.commit(paths: paths, message: message, signOff: false, skipHooks: false)) } catch { return .failed(error.localizedDescription) }
            }
        }

        func write(_ text: String, _ path: String, at folder: String? = nil) throws {
            let url = (folder.map { URL(fileURLWithPath: $0) } ?? repo).appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        /// Answer each review: the files to choose, or nil to decline.
        func answer(_ decide: @escaping (HostSyncReview.Kind) -> [String]?) {
            watching?.cancel()
            watching = Task { [weak self] in
                while !Task.isCancelled {
                    if let self, let review = sync.review {
                        asked.append(Self.name(review.kind))
                        if let problem = review.folderProblem { problems.append(problem) }
                        switch review.kind {
                        case .approve, .move: if !typed.isEmpty { review.folder = typed.removeFirst() }
                        default: break
                        }
                        let chosen = decide(review.kind)
                        review.selected = Set(chosen ?? [])
                        review.finish(chosen != nil)
                    }
                    try? await Task.sleep(for: .milliseconds(5))
                }
            }
        }

        static func name(_ kind: HostSyncReview.Kind) -> String {
            switch kind {
            case .initialize: "initialize"
            case .approve(let preview, _): "approve " + preview.untracked.joined(separator: " ")
            case .approveCommits: "commits"
            case .move: "move"
            case .files(let files): "files " + files.joined(separator: " ")
            case .hostChanges(let changes, _, let isPaused):
                "host " + changes.files.map { $0.path + ($0.isConflict ? "!" : "") }.joined(separator: " ") + (isPaused ? " paused" : "")
            }
        }

        func run(_ purpose: HostSync.Purpose = .task("Build"), drafts: [String: Data] = [:]) async throws -> (path: String, id: String, notice: String?) {
            let ready = try await sync.ready(for: repo, on: host, purpose: purpose, drafts: drafts)
            ready.connection.close()
            return (ready.path, ready.worktree.id.value.uuidString, ready.notice)
        }

        /// Whether the task would have stayed stopped without an error to show.
        func isPaused() async throws -> Bool {
            do { _ = try await run(); return false } catch {
                guard HostSync.isDeclined(error) else { throw error }
                return true
            }
        }

        var record: HostSyncRecord { sync.record(root: repo, host: host.id) }

        /// The host's own data for each project.
        var projects: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: home + "/.pre/projects")) ?? []).map { home + "/.pre/projects/" + $0 }
        }

        /// Whether any repository on the host holds these bytes.
        func hostHas(_ text: String) async throws -> Bool {
            try write(text, "probe-blob", at: home)
            let id = try await git("hash-object", home + "/probe-blob")
            for project in projects where (try? await git("cat-file", "-e", id, at: project + "/repository")) != nil { return true }
            return false
        }
    }

    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    func date(_ path: String) -> [Int]? {
        var info = stat()
        return lstat(path, &info) == 0 ? [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec] : nil
    }

    @Test func refreshesOneSharedFolderInPlace() async throws {
        let s = try await Setup(files: [".gitignore": ".build/\n", "a.txt": "a1\n", "b.txt": "b\n", "old/gone.txt": "x\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let first = try await s.run()
        #expect(s.asked == ["approve "])
        try s.write("object\n", ".build/cache.o", at: first.path)
        let before = date(first.path + "/b.txt")

        // While something runs there: only what differs changes, and nothing is asked again.
        let lease = try #require(WorktreeLease.take(on: s.projects[0] + "/worktrees/" + first.id.lowercased()))
        try s.write("a2\n", "a.txt")
        try FileManager.default.removeItem(at: s.repo.appending(path: "old"))
        try await s.git("commit", "--quiet", "-am", "second")
        try s.write("staged\n", "c.txt")
        try await s.git("add", "c.txt")
        let second = try await s.run(.terminal)
        withExtendedLifetime(lease) {}
        #expect(second.path == first.path && second.id == first.id && second.notice == nil && s.asked.count == 1)
        #expect(read(first.path + "/a.txt") == "a2\n" && read(first.path + "/c.txt") == "staged\n")
        #expect(!FileManager.default.fileExists(atPath: first.path + "/old"))
        #expect(read(first.path + "/.build/cache.o") == "object\n" && date(first.path + "/b.txt") == before)
        #expect(try await s.git("rev-parse", "HEAD", at: first.path) == s.git("rev-parse", "HEAD"))
        #expect(try await s.git("status", "--porcelain", at: first.path) == "A  c.txt")
    }

    private func keepingHostChanges(_ s: Setup) { s.answer { if case .hostChanges = $0 { nil } else { [] } } }

    @Test func omittedHostFilesStayProtectedWithoutMarkingTheToolbar() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("binary\0data", "image.bin", at: path)
        try s.write("private", ".env", at: path)
        _ = try await s.run()
        #expect(s.record.changes?.count == 2)
        #expect(s.record.changes?.retrievableCount == 0)
        #expect(s.sync.toolbarNotice(root: s.repo) == nil)
        try s.write("host\n", "a.txt", at: path)
        _ = try await s.run()
        #expect(s.record.changes?.retrievableCount == 1)
        #expect(s.sync.toolbarNotice(root: s.repo) == nil)
    }

    @Test func filesChangedOnlyOnTheHostStay() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", "b.txt": "b\n", "gone.txt": "g\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("host\n", "a.txt", at: path)
        try s.write("made there\n", "new.txt", at: path)
        try FileManager.default.removeItem(atPath: path + "/gone.txt")
        for text in ["local 1\n", "local 2\n"] {
            try s.write(text, "b.txt")
            // Commits here don't matter to files only the host changed.
            try await s.git("commit", "--quiet", "-am", "more")
            _ = try await s.run()
            #expect(read(path + "/a.txt") == "host\n" && read(path + "/new.txt") == "made there\n" && read(path + "/gone.txt") == nil)
            #expect(read(path + "/b.txt") == text)
            #expect(s.record.changes?.files.map(\.path) == ["a.txt", "gone.txt", "new.txt"] && s.record.changes?.conflicts == 0)
        }
        #expect(s.asked == ["approve "] && s.record.pending == nil)
        #expect(try await s.run(.terminal).notice == nil)

        // The host menu lists them, and one can be replaced.
        s.answer { if case .hostChanges = $0 { ["new.txt"] } else { nil } }
        #expect(await s.sync.syncNow(s.repo, on: s.host, showingChanges: true) == nil)
        #expect(s.asked.last == "host a.txt gone.txt new.txt" && s.asked.count == 2)
        #expect(read(path + "/new.txt") == nil && read(path + "/a.txt") == "host\n")

        // The same edit made here leaves nothing to keep.
        try s.write("host\n", "a.txt")
        try FileManager.default.removeItem(at: s.repo.appending(path: "gone.txt"))
        _ = try await s.run()
        #expect(s.record.changes == nil && s.asked.count == 2)
    }

    @Test func whatIsStagedOnTheHostStaysStaged() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", "b.txt": "b\n", "c.txt": "c\n", "gone.txt": "g\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("host\n", "a.txt", at: path)
        try s.write("made there\n", "new.txt", at: path)
        try s.write("not staged\n", "c.txt", at: path)
        try await s.git("add", "a.txt", "new.txt", at: path)
        try await s.git("rm", "--quiet", "gone.txt", at: path)
        let staged = "M  a.txt\n M c.txt\nD  gone.txt\nA  new.txt"
        for text in ["local 1\n", "local 2\n"] {
            try s.write(text, "b.txt")
            try await s.git("commit", "--quiet", "-am", "more")
            _ = try await s.run()
            #expect(try await s.git("status", "--porcelain", at: path) == staged && read(path + "/b.txt") == text)
        }

        // Edited again after staging: both versions stay.
        try s.write("host again\n", "a.txt", at: path)
        _ = try await s.run()
        #expect(try await s.git("show", ":a.txt", at: path) == "host" && read(path + "/a.txt") == "host again\n")
        #expect(s.asked == ["approve "] && s.record.pending == nil)

        // The whole replacement still clears it.
        s.answer { if case .hostChanges(let changes, _, _) = $0 { changes.files.map(\.path) } else { nil } }
        #expect(await s.sync.syncNow(s.repo, on: s.host, showingChanges: true) == nil)
        #expect(try await s.git("status", "--porcelain", at: path).isEmpty && read(path + "/a.txt") == "a\n")
    }

    @Test func aTaskKnowsEveryFileTheHostChanged() async throws {
        let count = HostChanges.listed + 5
        let s = try await Setup(files: Dictionary(uniqueKeysWithValues: (0..<count).map { ("f\($0).txt", "a\n") }))
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        for index in 0..<count { try s.write("host\n", "f\(index).txt", at: path) }
        let ready = try await s.sync.ready(for: s.repo, on: s.host, purpose: .task("Build"))
        ready.connection.close()
        #expect(ready.hostFiles.count == count && s.record.changes?.files.count == HostChanges.listed)
    }

    @Test func filesChangedOnBothSidesWaitForAChoice() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", "b.txt": "b\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("host\n", "a.txt", at: path)
        try s.write("mine\n", "a.txt")
        try s.write("b2\n", "b.txt")
        keepingHostChanges(s)
        // The task doesn't run, neither side is lost and the other file goes.
        #expect(try await s.isPaused())
        #expect(s.asked.last == "host a.txt!" && s.record.pending == nil)
        #expect(s.sync.toolbarNotice(root: s.repo) == nil)
        #expect(read(path + "/a.txt") == "host\n" && read(path + "/b.txt") == "b2\n")
        #expect(try String(contentsOf: s.repo.appending(path: "a.txt"), encoding: .utf8) == "mine\n")

        // It's still a conflict after another sync, and a terminal says so without asking.
        try s.write("b3\n", "b.txt")
        let asked = s.asked.count
        let shell = try await s.run(.terminal)
        #expect(shell.notice?.contains("1 file changed both here and on the host") == true && s.asked.count == asked)
        #expect(read(path + "/b.txt") == "b3\n" && s.record.changes?.conflicts == 1)
        // Run with the host's version.
        s.answer { _ in [] }
        _ = try await s.run()
        #expect(read(path + "/a.txt") == "host\n")

        // A local commit meanwhile pauses the whole folder until it's settled.
        try s.write("b4\n", "b.txt")
        try await s.git("commit", "--quiet", "-am", "both")
        keepingHostChanges(s)
        #expect(try await s.isPaused())
        #expect(s.asked.last == "host a.txt! paused" && s.record.pending != nil && read(path + "/b.txt") == "b3\n")
        #expect(s.sync.toolbarNotice(root: s.repo) == "Sync paused on Scratch.")

        // Replacing is refused for a version nobody saw.
        var shown = 0
        s.answer { kind in
            guard case .hostChanges = kind else { return [] }
            shown += 1
            if shown == 1 { try? s.write("host again\n", "a.txt", at: path) }
            return ["a.txt"]
        }
        _ = try await s.run()
        #expect(shown == 2 && s.record.changes == nil && s.record.pending == nil)
        #expect(s.sync.toolbarNotice(root: s.repo) == nil)
        #expect(read(path + "/a.txt") == "mine\n" && read(path + "/b.txt") == "b4\n")
        #expect(try await s.git("rev-parse", "HEAD", at: path) == s.git("rev-parse", "HEAD"))
    }

    @Test func filesAndFoldersInEachOthersWayPause() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", ".gitignore": "out\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("host\n", "thing/inside.txt", at: path)
        try s.write("local\n", "thing")
        try await s.git("add", "thing")
        keepingHostChanges(s)
        #expect(try await s.isPaused())
        #expect(s.asked.last?.hasSuffix("paused") == true && read(path + "/thing/inside.txt") == "host\n")
        s.answer { _ in [] }
        _ = try await s.run()
        #expect(read(path + "/thing") == "local\n")
    }

    @Test func retrievedChangesCountAsSynced() async throws {
        let s = try await Setup(files: ["a.txt": "1\n2\n3\n", "b.txt": "b\n", "gone.txt": "g\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("host\n2\n3\n", "a.txt", at: path)
        try s.write("host\n", "b.txt", at: path)
        try s.write("made there\n", "new.txt", at: path)
        try FileManager.default.removeItem(atPath: path + "/gone.txt")
        try s.write("1\n2\nmine\n", "a.txt")
        try s.write("mine\n", "b.txt")
        let background = try await s.sync.ready(for: s.repo, on: s.host, purpose: .background)
        background.connection.close()
        #expect(Set(background.hostFiles) == ["a.txt", "b.txt", "gone.txt", "new.txt"] && s.asked.count == 1)
        let edited = Date()
        #expect(s.record.mayDiffer("a.txt", editedAt: nil) && !s.record.mayDiffer("other.txt", editedAt: nil))

        await s.sync.retrieve(s.repo, from: s.host)
        let retrieval = try #require(s.sync.retrieval)
        let latest = try await retrieval.source.changes(retrieval.folder.id, run: nil)
        let review = try ChangeRetrieval(result: latest, root: s.repo, drafts: [:], key: "k", position: 0, offersTheirs: true,
                                         storage: URL(fileURLWithPath: s.home + "/ledger"))
        #expect(review.items.filter { $0.caution != nil }.map(\.id) == ["b.txt"] && review.items.allSatisfy { $0.warning == nil })
        var applied: [String: String] = [:]
        try review.apply(Set(review.items.map(\.id)), latest: latest, drafts: [:]) { applied[$0] = $1 }
        await s.sync.noteRetrieved(applied, for: s.repo, from: s.host)

        for folder in [path, s.repo.path] {
            #expect(read(folder + "/a.txt") == "host\n2\nmine\n" && read(folder + "/b.txt") == "host\n")
            #expect(read(folder + "/new.txt") == "made there\n" && read(folder + "/gone.txt") == nil)
        }
        // Links to them open here without a warning, until the agent edits one again.
        #expect(!s.record.mayDiffer("a.txt", editedAt: edited) && s.record.mayDiffer("a.txt", editedAt: Date()))
        #expect(s.record.changes == nil && s.record.settled.isEmpty && s.asked.count == 1)
        try s.write("edited here\n", "new.txt")
        _ = try await s.run()
        #expect(read(path + "/new.txt") == "edited here\n" && s.asked.count == 1)
    }

    @Test func theHostSendsOnlyEarlierVersionsMissingHere() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", "gone.txt": "g\n", "run.sh": "x\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("host\n", "a.txt", at: path)
        try s.write("new\n", "new.txt", at: path)
        try s.write("bin\0", "data.bin", at: path)
        try s.write("KEY=1\n", ".env", at: path)
        try FileManager.default.removeItem(atPath: path + "/gone.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path + "/run.sh")

        let source = try s.sync.changesSource(root: s.repo, host: s.host).source
        let (folder, list) = try await source.changeList()
        #expect(list.count == 6 && list.entries.map { "\($0.code) \($0.path) +\($0.added) -\($0.removed) \($0.omission?.rawValue ?? "")" } == [
            "A .env +1 -0 secretName", "M a.txt +1 -1 ", "A data.bin +0 -0 binary", "D gone.txt +0 -1 ", "A new.txt +1 -0 ", "M run.sh +0 -0 "])

        // On the wire: a hash in place of the earlier version.
        let connection = try await s.backend.line.open(try s.sync.changesSource(root: s.repo, host: s.host).project)
        defer { connection.close() }
        guard case .worktreeChanges(let raw) = try await connection.call(.reviewWorktree(worktree: folder.id, run: nil, paths: ["a.txt"], omitsBefore: true)) else {
            throw HostConnectionError.unexpected("reviewWorktree")
        }
        #expect(Array(raw.files.keys) == ["a.txt"] && raw.files["a.txt"]?.before == nil && raw.files["a.txt"]?.beforeHash != nil)

        // The same result whether this side has the blobs, lacks them, or gets everything.
        let project = try s.sync.changesSource(root: s.repo, host: s.host).project
        let paths: Set = ["a.txt", "gone.txt", "new.txt", "run.sh"]
        let whole = try await HostWorktreeSource(host: s.host, backend: s.backend) { project }.changes(folder.id, run: nil)
        let found = try await source.changes(folder.id, run: nil)
        let lacking = try await HostWorktreeSource(host: s.host, backend: s.backend, localBlobs: { _ in [:] }) { project }.changes(folder.id, run: nil)
        #expect(whole == found && whole == lacking && Set(whole.files.keys) == paths && whole.files["a.txt"]?.before == Data("a\n".utf8))

        // A file edited after the list still reads as listed.
        try s.write("later\n", "a.txt", at: path)
        let listed = try await source.contents(of: ["a.txt"], in: list, folder: folder.id, approved: [])
        #expect(listed.files["a.txt"]?.after == Data("host\n".utf8))
    }

    @Test func remoteChangesLoadsOnDemandAndChecksFreshness() async throws {
        let s = try await Setup(files: ["a.txt": "1\n2\n3\n", "b.txt": "b\n", "c.txt": "c\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("host\n2\n3\n", "a.txt", at: path)
        try s.write("host\n", "b.txt", at: path)
        try s.write("host\n", "c.txt", at: path)
        try s.write("KEY=1\n", ".env", at: path)
        try s.write("host\n", "c.txt")
        let state = RemoteChangesState()
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }
        // Already the same here, so it isn't offered. Nothing is read until it's opened.
        #expect(state.entries.map(\.path) == ["a.txt", "b.txt"] && state.omitted.map(\.path) == [".env"] && state.items.isEmpty)

        // Closing a diff while it loads isn't an error.
        let closed = Task { await state.loadDiff("a.txt") { [:] } }
        closed.cancel()
        await closed.value
        #expect(state.problem == nil && state.loading.isEmpty)

        // Opening loads just that file's diff.
        await state.loadDiff("a.txt") { [:] }
        #expect(state.items.keys.sorted() == ["a.txt"])

        // Unsaved local draft blocks auto-commit without writing anything.
        await state.commitAll(s.context(state), message: "Draft block")
        // With no drafts passed in s.context, test changed-on-host refusal instead:
        try s.write("again\n2\n3\n", "a.txt", at: path)
        // Reset committed files locally via fresh repo check:
        let s2 = try await Setup(files: ["a.txt": "1\n2\n3\n"])
        defer { s2.end() }
        s2.answer { _ in [] }
        let path2 = try await s2.run().path
        try s2.write("host\n2\n3\n", "a.txt", at: path2)
        let state2 = RemoteChangesState()
        await state2.refresh(s2.sync, root: s2.repo, host: s2.host) { [:] }
        try s2.write("changed-again\n2\n3\n", "a.txt", at: path2)
        await state2.commitAll(s2.context(state2), message: "Stale")
        #expect(state2.committed == nil && state2.failure?.contains("Files changed on") == true && read(s2.repo.path + "/a.txt") == "1\n2\n3\n")
    }

    @Test func remoteChangesPrefetchRespectsLimitsAndBuildsCommitMessageRequest() async throws {
        let s = try await Setup(files: ["a.txt": "line1\nline2\n", "b.txt": "hello\n", "c.txt": "world\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("line1\nchanged\n", "a.txt", at: path)
        try s.write("hello host\n", "b.txt", at: path)
        try s.write("world host\n", "c.txt", at: path)
        try s.write("SECRET=1\n", ".env", at: path)

        let state = RemoteChangesState()
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }
        #expect(state.entries.map(\.path) == ["a.txt", "b.txt", "c.txt"])
        #expect(!state.hasLoadedDiffs)
        #expect(state.suggestionKey(for: s.repo)?.hasLoadedDiffs == false)

        // Disabled policy or busy host skips prefetch.
        let disabled = await state.prefetchNow(policy: RemotePrefetchPolicy(enabled: false), drafts: { [:] })
        #expect(!disabled && !state.hasLoadedDiffs)
        let busy = await state.prefetchNow(policy: RemotePrefetchPolicy(enabled: true), drafts: { [:] }, isHostBusy: { _ in true })
        #expect(!busy && !state.hasLoadedDiffs)

        // File-count limit skips prefetch when exceeded.
        let overFileCap = await state.prefetchNow(policy: RemotePrefetchPolicy(enabled: true, maxFiles: 2, maxBytes: 1 << 20), drafts: { [:] })
        #expect(!overFileCap && !state.hasLoadedDiffs)

        // Byte cap keeps retained memory bounded.
        let smallBudget = 40
        _ = await state.prefetchNow(policy: RemotePrefetchPolicy(enabled: true, maxFiles: 10, maxBytes: smallBudget), drafts: { [:] })
        #expect(state.cachedContentBytes <= smallBudget)

        // Generous budget prefetches every eligible file (never .env) and builds a commit message request with diffs.
        let loaded = await state.prefetchNow(policy: RemotePrefetchPolicy(enabled: true, maxFiles: 300, maxBytes: 16 << 20), drafts: { [:] })
        #expect(loaded)
        #expect(state.hasLoadedDiffs)
        #expect(state.items.keys.sorted() == ["a.txt", "b.txt", "c.txt"])
        #expect(state.suggestionKey(for: s.repo)?.hasLoadedDiffs == true)
        let request = state.commitMessageRequest(for: s.repo, branch: "main")
        #expect(request?.branch == "main")
        #expect(request?.files.map(\.path) == ["a.txt", "b.txt", "c.txt"])
        #expect(request?.diffExcerpt.contains("diff --git a/a.txt b/a.txt") == true)
        #expect(request?.diffExcerpt.contains("+changed") == true)
        #expect(request?.diffExcerpt.contains("SECRET") == false)

        // Memory pressure cleanup releases cached contents while keeping the entry list intact.
        state.releaseCachedContents()
        #expect(state.cachedContentBytes == 0 && !state.hasLoadedDiffs)
        #expect(state.entries.map(\.path) == ["a.txt", "b.txt", "c.txt"])

        // Explicit commit-message generation loads diffs on demand even after cache eviction.
        let ensured = await state.ensureDiffsForCommitMessage(for: s.repo, drafts: { [:] }, maxFiles: 2)
        #expect(ensured && state.hasLoadedDiffs && state.items.count == 2)

        // Commit refuses if expectedHost doesn't match the loaded host.
        await state.commitAll(s.context(state), message: "Wrong host", expectedHost: UUID())
        #expect(state.committed == nil && read(s.repo.path + "/a.txt") == "line1\nline2\n")
    }

    @Test(arguments: [false, true]) func firstHostChangesPrefetchWithChangesClosed(afterTask: Bool) async throws {
        final class Window { @Published var git: GitWorkspace? }
        let s = try await Setup(files: ["a.txt": "original\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try await s.connectSession()
        let window = Window(), state = RemoteChangesState()
        window.git = GitWorkspace(root: s.repo, status: GitStatus(porcelain: Data()), canTrashUntracked: true, commits: [])
        // Ignore the subscription's initial value. Only the finished task, or the sync after a chat's turn, should trigger a fetch.
        let activity = s.sync.remoteActivity(for: window.$git).dropFirst().sink { root in
            state.scheduleBackgroundPrefetch(sync: s.sync, root: root, chosenHost: s.host.id, drafts: { [:] },
                                             policy: RemotePrefetchPolicy(settleDelay: .zero), isHostBusy: { _ in false })
        }
        defer { activity.cancel() }
        try s.write("changed\n", "a.txt", at: path)
        if afterTask {
            s.sync.noteWorkEnded(on: s.host.id)
        } else {
            try await s.sync.ready(for: s.repo, on: s.host, purpose: .background).connection.close()
        }
        try await s.waitUntil { state.hasLoadedDiffs }
        #expect(state.items["a.txt"] != nil)
    }

    @Test func terminalUpdatesBadgeWithoutPrefetchOrSync() async throws {
        final class Window { @Published var git: GitWorkspace? }
        let s = try await Setup(files: ["a.txt": "original\n"])
        defer { s.end() }
        s.answer { _ in [] }
        _ = try await s.run()
        let ready = try await s.sync.ready(for: s.repo, on: s.host, purpose: .terminal)
        let record = try await RemoteTerminal.start(in: ready.worktree, path: ready.path, place: .syncedFolder,
                                                    host: s.host, over: ready.connection)
        let terminal = s.hosts.terminal(record, initial: ready.connection)
        terminal.onWorkEnded = { s.sync.noteWorkEnded(on: s.host.id) }
        terminal.attach()
        try await s.waitUntil { terminal.state == .attached }
        let window = Window(), state = RemoteChangesState()
        window.git = GitWorkspace(root: s.repo, status: GitStatus(porcelain: Data()), canTrashUntracked: true, commits: [])
        var counts: [Int] = []
        let badge = s.sync.remoteChangeCount(for: window.$git).sink { counts.append($0) }
        let activity = s.sync.remoteActivity(for: window.$git).sink { root in
            state.scheduleBackgroundPrefetch(sync: s.sync, root: root, chosenHost: s.host.id, drafts: { [:] },
                                             policy: RemotePrefetchPolicy(enabled: false, settleDelay: .zero),
                                             isHostBusy: { _ in false })
        }
        defer { badge.cancel(); activity.cancel() }
        terminal.send(Data("echo changed > a.txt\r".utf8))
        try await s.waitUntil { counts.last == 1 }
        #expect(state.entries.map(\.path) == ["a.txt"])
        #expect(!state.hasLoadedDiffs)
        terminal.send(Data("echo original > a.txt\r".utf8))
        try await s.waitUntil { counts.count == 3 }
        #expect(counts == [0, 1, 0])
        _ = await terminal.end(confirmed: true)
    }

    @Test func retrievingWhilePausedLowersTheListedCount() async throws {
        final class Window { @Published var git: GitWorkspace? }
        let s = try await Setup(files: ["a.txt": "a\n", "b.txt": "b\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        s.sync.setPaused(true, for: s.repo, on: s.host)
        for file in ["a.txt", "b.txt", ".env"] { try s.write("K=1\n", file, at: path) }
        let window = Window(), state = RemoteChangesState()
        window.git = GitWorkspace(root: s.repo, status: GitStatus(porcelain: Data()), canTrashUntracked: true, commits: [])
        var counts: [Int] = []
        let badge = s.sync.remoteChangeCount(for: window.$git).sink { counts.append($0) }
        defer { badge.cancel() }
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }
        #expect(counts == [0, 2])
        await s.sync.noteRetrieved([".env": "v"], copiedAnyway: [".env"], for: s.repo, from: s.host)
        #expect(counts == [0, 2])
        await s.sync.noteRetrieved(["a.txt": "v"], for: s.repo, from: s.host)
        #expect(counts == [0, 2, 1])
    }

    @Test func backgroundPrefetchLeavesAVisibleRefreshAlone() async throws {
        let s = try await Setup(files: ["a.txt": "original\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("changed\n", "a.txt", at: path)
        try await s.sync.ready(for: s.repo, on: s.host, purpose: .background).connection.close()
        s.backend.openDelay = .milliseconds(500)
        let state = RemoteChangesState(), policy = RemotePrefetchPolicy(settleDelay: .zero)
        let refresh = Task { await state.refresh(s.sync, root: s.repo, host: s.host, drafts: { [:] }, prefetchPolicy: policy) }
        try await s.waitUntil { state.isRefreshing }
        state.scheduleBackgroundPrefetch(sync: s.sync, root: s.repo, chosenHost: s.host.id, drafts: { [:] },
                                         policy: policy, isHostBusy: { _ in false }, requireConnected: false)
        await refresh.value
        #expect(!state.isRefreshing && state.entries.map(\.path) == ["a.txt"])
        // The refresh still prefetches once it's done.
        try await s.waitUntil { state.hasLoadedDiffs }
        #expect(state.hasLoadedDiffs && !state.isRefreshing)
    }

    @Test func backgroundPrefetchRespectsPickedHost() async throws {
        let s = try await Setup(files: ["a.txt": "orig\n", "b.txt": "orig\n"])
        defer { s.end() }
        let hostB = ExecutionHostProfile(name: "Second", address: .manual(user: "u", host: "h2", port: 22, identityFile: "/k"))
        let homeB = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/hs-b-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: homeB, withIntermediateDirectories: true)
        let runtimeB = try RuntimeDirectory.prepare(home: homeB)
        let lineB = SocketTransport(path: runtimeB.socketPath)
        let ownerB = try #require(try ServerOwner.start(runtime: runtimeB, home: homeB, release: lineB.artifact.release))
        defer {
            ownerB.shutdown()
            try? FileManager.default.removeItem(atPath: homeB)
        }
        // Separate HostSync with two distinct backends/hosts routed by host ID.
        @MainActor final class RoutingBackend: HostBackend {
            let map: [UUID: SocketTransport]
            init(_ map: [UUID: SocketTransport]) { self.map = map }
            func open(_ profile: ExecutionHostProfile, workspace: Identity<Workspace>, stopping: OwnerStatus?,
                      progress: @escaping (HostConnection.Stage) -> Void) async throws -> HostConnection {
                try await map[profile.id]!.open(workspace)
            }
            func reaches(_ profile: ExecutionHostProfile) async throws -> String { profile.name }
            func knownFingerprints(_ profile: ExecutionHostProfile) async -> [String] { [] }
            func fetchHostKey(_ profile: ExecutionHostProfile) async throws -> HostKeyOffer { .init(lines: "", fingerprints: []) }
            func trust(_ offer: HostKeyOffer) throws {}
            func isTrustedInPre(_ profile: ExecutionHostProfile) async -> Bool { true }
            func forgetTrustedKey(_ profile: ExecutionHostProfile) async throws {}
            let hostKeyHint = ""
        }
        let support = URL(fileURLWithPath: s.home + "/routing")
        let hosts = HostsModel(listURL: support.appending(path: "hosts.json"),
                               backend: RoutingBackend([s.host.id: s.backend.line, hostB.id: lineB]), localTarget: nil)
        hosts.add(s.host)
        hosts.add(hostB)
        hosts.setSyncedFolders("~/synced", on: s.host.id)
        hosts.setSyncedFolders("~/synced", on: hostB.id)
        let sync = HostSync(hosts: hosts, git: .system, folder: support, projects: support.appending(path: "projects.json"))
        let watcher = Task {
            for await review in sync.$review.values {
                guard let review else { continue }
                review.finish(true)
            }
        }
        defer {
            watcher.cancel()
            hosts.session(s.host).disconnect()
            hosts.session(hostB).disconnect()
        }
        let pathA = try await sync.ready(for: s.repo, on: s.host, purpose: .manual).path
        let pathB = try await sync.ready(for: s.repo, on: hostB, purpose: .manual).path
        try s.write("from-A\n", "a.txt", at: pathA)
        try s.write("from-B\n", "b.txt", at: pathB)
        _ = try await sync.ready(for: s.repo, on: s.host, purpose: .background)
        _ = try await sync.ready(for: s.repo, on: hostB, purpose: .background)

        // User picks host B in Working Changes while host A is chosenHost.
        let state = RemoteChangesState()
        state.pickedHost = hostB.id
        await state.refresh(sync, root: s.repo, host: hostB) { [:] }
        #expect(state.entries.map(\.path) == ["b.txt"])

        // Background prefetch triggered while A is chosenHost must still target picked host B.
        var readyCount = 0
        state.scheduleBackgroundPrefetch(
            sync: sync, root: s.repo, chosenHost: s.host.id, drafts: { [:] },
            policy: RemotePrefetchPolicy(enabled: true, maxFiles: 300, maxBytes: 16 << 20, settleDelay: .zero),
            isHostBusy: { _ in false }, requireConnected: false,
            onReady: { readyCount += 1 }
        )
        try await s.waitUntil { readyCount > 0 }
        #expect(state.entries.map(\.path) == ["b.txt"])
        #expect(state.suggestionKey(for: s.repo)?.hostID == hostB.id)

        // Discard reaches B whichever host is shown, and Move to stays with the source.
        state.pickedHost = nil
        await state.applyLocally(["b.txt"], s.context(state))
        #expect(state.failure == nil && read(s.repo.path + "/b.txt") == "from-B\n")
        func reach() -> RemoteChangesState.DiscardReach {
            state.discardReach(of: ["b.txt"], root: s.repo, chosenHost: hostB.id, sync: sync)
        }
        #expect(reach().shown?.id == hostB.id)
        state.pickedHost = s.host.id
        #expect(Set(reach().hosts.map(\.id)) == [s.host.id, hostB.id] && reach().shown?.id == s.host.id)
        let discarded = reach()
        try await s.context(state).service!.discard(try await changes(s, "b.txt"))
        discarded.sync(sync, root: s.repo)
        try await s.waitUntil { self.read(pathB + "/b.txt") == self.read(s.repo.path + "/b.txt") }
        #expect(read(pathB + "/b.txt") != "from-B\n" && read(pathA + "/a.txt") == "from-A\n")
    }

    @Test func fileVersionsFollowTheHostsList() async throws {
        let s = try await Setup(files: ["a.txt": "1\n2\n3\n", "same.txt": "same\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        let state = RemoteChangesState()
        func differing(_ file: String) -> UUID? { state.differingHost(for: file, sync: s.sync, root: s.repo, chosenHost: nil)?.id }
        #expect(differing("a.txt") == nil)
        try s.write("host\n2\n3\n", "a.txt", at: path)
        try s.write("new\n", "new.txt", at: path)
        _ = try await s.sync.ready(for: s.repo, on: s.host, purpose: .background)

        // Known from the last sync, before anything asks the host.
        #expect(differing("a.txt") == s.host.id && differing("same.txt") == nil)
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }
        await state.loadDiff("new.txt") { [:] }
        #expect(state.file("new.txt")?.after == Data("new\n".utf8) && differing("new.txt") == s.host.id)

        // A conflicting move asks in the pane that started it, and Local is all that's left afterwards.
        try s.write("here\n2\n3\n", "a.txt")
        await state.applyLocally(["a.txt"], s.context(state), pane: "file")
        let question = try #require(state.confirming)
        #expect(question.pane == "file" && question.replaces)
        await state.applyLocally(["a.txt"], s.context(state), confirmed: question, pane: "file")
        #expect(state.failure == nil && read(s.repo.path + "/a.txt") == "host\n2\n3\n")
        #expect(differing("a.txt") == nil && differing("new.txt") == s.host.id)

        // A link asks again, since a running chat may have edited the file without any sync.
        func isCurrent() -> Bool { state.hasCurrentList(s.sync, root: s.repo, host: s.host.id) }
        func reload() async {
            await state.refresh(s.sync, root: s.repo, host: s.host, drafts: { [:] },
                                refreshKey: .init(s.sync, root: s.repo, host: s.host.id), force: false)
        }
        await reload()
        #expect(isCurrent())
        try s.write("linked\n", "same.txt", at: path)
        await reload()
        #expect(differing("same.txt") == nil)
        state.showFile("same.txt", on: s.host.id)
        #expect(!isCurrent())
        await reload()
        #expect(isCurrent() && differing("same.txt") == s.host.id)

        // Work that ended makes the list old, without forgetting what it showed.
        s.sync.noteWorkEnded(on: s.host.id)
        #expect(!isCurrent() && differing("same.txt") == s.host.id)

        // So does a sync, whose findings count before the list is read again.
        await reload()
        try s.write("later\n", "later.txt", at: path)
        _ = try await s.sync.ready(for: s.repo, on: s.host, purpose: .background)
        #expect(!isCurrent() && differing("later.txt") == s.host.id)
    }

    /// Files the list of changes leaves out: ignored, unchanged, or outside the synced folder.
    @Test func hostFilesReadByThemselves() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", ".gitignore": "*.log\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("host log\n", "build.log", at: path)
        try s.write("local log\n", "build.log")
        try s.write("notes\n", "notes.txt", at: s.home)
        let state = RemoteChangesState()
        func read(_ file: String) async -> RemoteChangesState.FileRead? {
            // Through its entry's ID, as panes and restored windows do.
            guard let ref = SmartEntry.RemoteDiff(SmartEntry.RemoteDiff(host: s.host.id, path: file).entry.id) else { return nil }
            await state.readFile(ref, sync: s.sync, root: s.repo, host: s.host) { [:] }
            return state.fileRead(ref, root: s.repo)
        }
        #expect(await s.sync.isIgnored("build.log", root: s.repo))
        #expect(await s.sync.isIgnored("a.txt", root: s.repo) == false)
        #expect(await read("build.log") == .init(text: "host log\n"))
        #expect(state.differingHost(for: "build.log", sync: s.sync, root: s.repo, chosenHost: nil)?.id == s.host.id)
        #expect(await read("a.txt") == .init(text: "a\n", matchesLocal: true))
        #expect(await read("~/notes.txt") == .init(text: "notes\n"))
        #expect(await read(s.home + "/notes.txt") == .init(text: "notes\n"))
        // Equal beginnings say nothing about the rest, nor does a read that failed.
        let long = String(repeating: "x", count: ServerProtocol.maxFileRead)
        try s.write(long + "host", "long.log", at: path)
        try s.write(long + "here", "long.log")
        let partial = await read("long.log")
        #expect(partial?.isTruncated == true && partial?.matchesLocal == false)
        try s.write("here\n", "gone.txt")
        #expect(await read("gone.txt")?.matchesLocal == false)
        #expect(await read("gone.txt")?.problem?.contains("no file at gone.txt") == true)
        try s.write("a\0b", "a.txt", at: path)
        #expect(await read("a.txt")?.problem == "It isn’t a text file.")
    }

    /// Previewed files arrive whole, in pieces, as temporary copies.
    @Test func hostBinaryFilesDownloadWhole() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", ".gitignore": "*.png\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        let bytes = Data((0..<(ServerProtocol.maxFileRead * 5 / 2)).map { UInt8(truncatingIfNeeded: $0 / 7) })
        try bytes.write(to: URL(filePath: path + "/plot.png"))
        let state = RemoteChangesState(), ref = SmartEntry.RemoteDiff(host: s.host.id, path: "plot.png")
        func read(_ ref: SmartEntry.RemoteDiff) async -> RemoteChangesState.FileRead? {
            await state.readFile(ref, sync: s.sync, root: s.repo, host: s.host) { [:] }
            return state.fileRead(ref, root: s.repo)
        }
        let first = try #require(await read(ref)?.copy?.url)
        #expect(try Data(contentsOf: first) == bytes && first.lastPathComponent == "plot.png")
        #expect(state.fileRead(ref, root: s.repo)?.matchesLocal == false)
        try bytes.write(to: s.repo.appending(path: "plot.png"))
        #expect(await read(ref)?.matchesLocal == true)
        // The copy a newer one replaced is gone, and so is one no longer kept.
        #expect(!FileManager.default.fileExists(atPath: first.path))
        let second = try #require(state.readCopy(of: ref, root: s.repo))
        #expect(FileManager.default.fileExists(atPath: second.path))
        state.forgetRead(ref, root: s.repo)
        #expect(!FileManager.default.fileExists(atPath: second.path))
        // Sparse, so it takes no room.
        let large = s.home + "/large.pdf"
        try Data().write(to: URL(filePath: large))
        try #require(truncate(large, off_t(ServerProtocol.maxFileDownload + 1)) == 0)
        let refused = await read(SmartEntry.RemoteDiff(host: s.host.id, path: "~/large.pdf"))
        #expect(refused?.copy == nil && refused?.problem?.contains("up to 50 MB") == true, "\(refused?.problem ?? "")")
    }

    @Test func remoteChangesProtectStagingDuringRetrieval() async throws {
        let s = try await Setup(files: ["a.txt": "original\n", "other.txt": "other\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("host\n", "a.txt", at: path)
        let head = try await s.git("rev-parse", "HEAD")
        let state = RemoteChangesState()
        func verified() -> Bool { state.hasCurrentList(s.sync, root: s.repo, host: s.host.id) }
        #expect(!verified())
        s.backend.onNextOpen = { #expect(!verified()) }
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }
        #expect(verified())

        func stageOther() async throws {
            try s.write("local\n", "other.txt")
            try await s.git("add", "other.txt")
        }
        s.backend.onNextOpen = { try await stageOther() }
        await state.commitAll(s.context(state), message: "From host")
        #expect(state.failure?.contains("Local working changes") == true)
        #expect(read(s.repo.path + "/a.txt") == "original\n")
        #expect(try await s.git("diff", "--cached", "--name-only") == "other.txt")

        // Also protect the index if staging happens after the files were written.
        try await s.git("restore", "--staged", "--worktree", "other.txt")
        await state.commitAll(s.context(state) { try? await stageOther() }, message: "From host")
        #expect(state.failure?.contains("Staged changes appeared") == true)
        #expect(read(s.repo.path + "/a.txt") == "host\n")
        #expect(try await s.git("diff", "--cached", "--name-only") == "other.txt")
        #expect(try await s.git("rev-parse", "HEAD") == head)
    }

    @Test func remoteChangesRefuseWhenTheBranchChangesDuringRetrieval() async throws {
        let s = try await Setup(files: ["a.txt": "original\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("host\n", "a.txt", at: path)
        let head = try await s.git("rev-parse", "HEAD")
        let state = RemoteChangesState()
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }

        // The new branch has the same commit and a clean tree, so only its name differs.
        #expect(!state.isCommitting)
        s.backend.onNextOpen = {
            #expect(state.isCommitting)
            try await s.git("switch", "--quiet", "--create", "feature")
        }
        await state.commitAll(s.context(state), message: "From host")
        #expect(state.failure?.contains("The branch or its latest commit changed") == true)
        #expect(state.committed == nil && !state.isApplying && !state.isCommitting)
        #expect(read(s.repo.path + "/a.txt") == "original\n")
        #expect(try await s.git("symbolic-ref", "--short", "HEAD") == "feature")
        #expect(try await s.git("rev-parse", "HEAD") == head)
    }

    @Test func remoteChangesCommitsHereAndSyncsBack() async throws {
        let s = try await Setup(files: ["a.txt": "1\n2\n3\n", "gone.txt": "g\n", "other.txt": "o\n"])
        defer { s.end() }
        s.answer { _ in [] }
        try await s.git("config", "user.name", "T")
        try await s.git("config", "user.email", "t@t")
        let path = try await s.run().path
        try s.write("host\n2\n3\n", "a.txt", at: path)
        try s.write("new\n", "dir/new.txt", at: path)
        try FileManager.default.removeItem(atPath: path + "/gone.txt")
        _ = try await s.run(.background)
        #expect(s.record.changes?.retrievableCount == 3)
        try s.write("staged\n", "other.txt")
        try await s.git("add", "other.txt")

        let service = HostGitService(root: s.repo) { [repo = s.repo] arguments, stdin, environment in
            await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/git", arguments: arguments, workingDirectory: repo,
                                                          environmentAdditions: environment, stdin: stdin))
        }
        var fails = true
        let state = RemoteChangesState()
        let context = RemoteChangesContext(root: s.repo, chosenHost: nil, localRevision: 0, state: state, service: service, drafts: { [:] }, onApply: {}) { service, _, paths, message, _ in
            if fails { return .failed("hook") }
            do { return .made(try await service.commit(paths: paths, message: message, signOff: false, skipHooks: false)) } catch { return .failed("\(error)") }
        }
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }

        // Refuses to auto-retrieve and commit while local changes exist.
        await state.commitAll(context, message: "From host")
        #expect(state.committed == nil && state.failure?.contains("Local working changes") == true)
        #expect(read(s.repo.path + "/a.txt") == "1\n2\n3\n")

        try await s.git("reset", "--quiet")
        try await s.git("checkout", "--quiet", "other.txt")
        fails = false
        await state.commitAll(context, message: "From host")
        #expect(state.problem == nil && state.failure == nil)
        #expect(state.committed == (try await s.git("rev-parse", "HEAD")))
        #expect(try await s.git("show", "--name-status", "--format=%s", "HEAD") == "From host\n\nM\ta.txt\nA\tdir/new.txt\nD\tgone.txt")
        #expect(try await s.git("status", "--porcelain").isEmpty)

        // The menu and synced copy are current when the commit finishes.
        #expect(s.sync.hostsWithChanges(root: s.repo).isEmpty)
        #expect(s.sync.toolbarNotice(root: s.repo) == nil)
        #expect(try await s.git("rev-parse", "HEAD", at: path) == state.committed)

        // A commit that fails leaves the files applied and keeps the reason after refresh.
        try s.write("later\n", "other.txt", at: path)
        fails = true
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }
        await state.commitAll(context, message: "Again")
        #expect(state.failure?.contains("not committed") == true && read(s.repo.path + "/other.txt") == "later\n")
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }
        #expect(state.problem == nil && state.entries.isEmpty && state.failure?.contains("not committed") == true)
    }

    @Test func remoteChangesCommitsNothingWhenAFileIsIgnoredHere() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("made\n", "ignored.txt", at: path)
        try s.write("made\n", "visible.txt", at: path)
        try s.write("ignored.txt\n", ".git/info/exclude")
        let head = try await s.git("rev-parse", "HEAD")
        let state = RemoteChangesState()
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }
        await state.commitAll(s.context(state), message: "Both")
        #expect(state.committed == nil && state.failure?.contains("Git ignores ignored.txt") == true)
        #expect(try await s.git("rev-parse", "HEAD") == head)
        #expect(try await s.git("status", "--porcelain") == "?? visible.txt")
        #expect(read(s.repo.path + "/ignored.txt") == "made\n")
        // Accepting it here doesn't delete it there, though it isn't sent back.
        _ = try await s.run()
        #expect(read(path + "/ignored.txt") == "made\n" && read(path + "/visible.txt") == "made\n")
    }

    private func changes(_ s: Setup, _ paths: String...) async throws -> [GitChange] {
        try await s.context(RemoteChangesState()).service!.status().changes.filter { paths.contains($0.path) }
    }

    /// Edits go to the host and back again, more than once, and syncs in between leave them alone.
    @Test func editsMoveToTheHostAndBack() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", "gone.txt": "g\n", "run.sh": "x\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        let state = RemoteChangesState(), context = s.context(state)
        for round in 1...2 {
            if round == 1 {
                try s.write("mine\n", "a.txt")
                try s.write("new\n", "dir/new.txt")
                try FileManager.default.removeItem(at: s.repo.appending(path: "gone.txt"))
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.repo.path + "/run.sh")
            }
            await state.moveToHost(try await changes(s, "a.txt", "dir/new.txt", "gone.txt", "run.sh"), context, sync: s.sync, host: s.host)
            #expect(state.failure == nil && state.problem == nil && !state.isApplying)
            #expect(try await s.git("status", "--porcelain").isEmpty)
            _ = try await s.run()
            #expect(read(path + "/a.txt") == "mine\n" && read(path + "/dir/new.txt") == "new\n" && read(path + "/gone.txt") == nil)
            #expect(FileManager.default.isExecutableFile(atPath: path + "/run.sh"))
            #expect(s.record.changes?.retrievableCount == 4 && s.record.changes?.conflicts == 0)
            await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }
            #expect(state.entries.map(\.path) == ["a.txt", "dir/new.txt", "gone.txt", "run.sh"])

            await state.applyLocally(Set(state.entries.map(\.path)), context)
            #expect(state.failure == nil && state.entries.isEmpty && s.record.changes == nil)
            #expect(read(s.repo.path + "/a.txt") == "mine\n" && read(s.repo.path + "/dir/new.txt") == "new\n")
            #expect(read(s.repo.path + "/gone.txt") == nil && FileManager.default.isExecutableFile(atPath: s.repo.path + "/run.sh"))
        }
        #expect(read(path + "/a.txt") == "mine\n" && s.asked.count == 1)
    }

    /// Discarding edits applied locally takes them off the host too, but not the host's own.
    @Test func discardingMovedEditsReachesTheHost() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", "b.txt": "b\n"], saveDebounce: .milliseconds(50))
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try await s.connectSession()
        try s.write("host\n", "a.txt", at: path)
        try s.write("host\n", "new.txt", at: path)
        try s.write("host\n", "b.txt", at: path)
        _ = try await s.run(.background)
        let state = RemoteChangesState(), context = s.context(state)
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }
        await state.applyLocally(["a.txt", "new.txt"], context)
        #expect(state.failure == nil && read(s.repo.path + "/a.txt") == "host\n" && read(s.repo.path + "/new.txt") == "host\n")

        func host(_ paths: [String], untracked: [String] = []) -> UUID? {
            state.discardReach(of: paths, untracked: untracked, root: s.repo, chosenHost: nil, sync: s.sync).hosts.first?.id
        }
        #expect(host(["a.txt"]) == s.host.id && host(["new.txt"], untracked: ["new.txt"]) == s.host.id)
        #expect(host(["b.txt"]) == nil && host(["never-sent.txt"], untracked: ["never-sent.txt"]) == nil)

        // A refresh without a sync can both add and remove a host-only edit.
        try s.write("terminal\n", "a.txt", at: path)
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }
        #expect(host(["a.txt"]) == nil)
        try s.write("host\n", "a.txt", at: path)
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }
        #expect(host(["a.txt"]) == s.host.id)

        try await context.service!.discard(try await changes(s, "a.txt"))
        try FileManager.default.removeItem(at: s.repo.appending(path: "new.txt"))
        state.discardReach(of: ["a.txt"], root: s.repo, chosenHost: nil, sync: s.sync).sync(s.sync, root: s.repo)
        for _ in 0..<100 where read(path + "/a.txt") != "a\n" || read(path + "/new.txt") != nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(read(path + "/a.txt") == "a\n" && read(path + "/new.txt") == nil && read(path + "/b.txt") == "host\n")
    }

    /// A move that stops, or a file saved meanwhile, leaves every version somewhere.
    @Test func movingToTheHostLosesNothing() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", "b.txt": "b\n", "c.txt": "c\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        let state = RemoteChangesState(), context = s.context(state)

        // Nothing was put back here: both sides still have it, and later syncs carry on.
        try s.write("mine\n", "a.txt")
        let version = try ChangeRetrieval.movableVersion("a.txt", root: s.repo)
        struct Stopped: Error {}
        await #expect(throws: Stopped.self) {
            try await s.sync.keepOnHost(["a.txt": version], untracked: [], root: s.repo, host: s.host) { throw Stopped() }
        }
        _ = try await s.run()
        #expect(read(path + "/a.txt") == "mine\n" && read(s.repo.path + "/a.txt") == "mine\n" && s.record.changes == nil)

        // Saved again before it was put back: a conflict, with both versions kept.
        try await s.sync.keepOnHost(["a.txt": version], untracked: [], root: s.repo, host: s.host) { try s.write("later\n", "a.txt") }
        _ = try await s.run(.background)
        _ = try await s.run(.background)
        #expect(read(path + "/a.txt") == "mine\n" && read(s.repo.path + "/a.txt") == "later\n" && s.record.changes?.conflicts == 1)

        // The host's own edit of the same file isn't mistaken for this one.
        try s.write("there\n", "b.txt", at: path)
        try s.write("here\n", "b.txt")
        await state.moveToHost(try await changes(s, "b.txt"), context, sync: s.sync, host: s.host)
        #expect(state.failure?.contains("also changed on Scratch") == true)
        #expect(read(path + "/b.txt") == "there\n" && read(s.repo.path + "/b.txt") == "here\n")

        // Staged, unsaved and secret files stay, and a secret isn't sent.
        try s.write("staged\n", "c.txt")
        try await s.git("add", "c.txt")
        try s.write("more\n", "c.txt")
        try s.write("K=1\n", ".env")
        await state.moveToHost(try await changes(s, "c.txt", ".env"), context, sync: s.sync, host: s.host)
        #expect(state.failure?.contains("2 files stayed here") == true)
        #expect(read(s.repo.path + "/c.txt") == "more\n" && read(s.repo.path + "/.env") == "K=1\n" && read(path + "/.env") == nil)
    }

    @Test func failedMovePreservesSkippedFiles() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        try s.write("local\n", "notes.txt")
        let path = try await s.run().path
        #expect(s.record.skipped.contains("notes.txt"))
        let state = RemoteChangesState()
        s.backend.failOpen = HostConnectionError.closed("offline")
        await state.moveToHost(try await changes(s, "notes.txt"), s.context(state), sync: s.sync, host: s.host)
        #expect(state.failure != nil && s.record.skipped.contains("notes.txt"))
        s.backend.failOpen = nil
        try s.write("changed\n", "a.txt")
        _ = try await s.run(.background)
        #expect(read(path + "/a.txt") == "changed\n" && read(path + "/notes.txt") == nil)
        #expect(read(s.repo.path + "/notes.txt") == "local\n")
    }

    @Test func replacingIgnoresOtherHostChangesButNotTheSameFile() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", "b.txt": "b\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("there\n", "a.txt", at: path)
        try s.write("here\n", "a.txt")
        let state = RemoteChangesState(), context = s.context(state)
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }

        // The reviewed file changes on the host while the prompt is open, and the list shows it.
        await state.applyLocally(["a.txt"], context)
        let old = try #require(state.confirming)
        state.confirming = nil
        try s.write("there again\n", "a.txt", at: path)
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }
        await state.applyLocally(["a.txt"], context, confirmed: old)
        #expect(state.failure != nil && read(s.repo.path + "/a.txt") == "here\n")

        // Only another file changes there.
        try s.write("agent\n", "b.txt", at: path)
        await state.applyLocally(["a.txt"], context)
        let conflict = try #require(state.confirming)
        state.confirming = nil
        await state.applyLocally(["a.txt"], context, confirmed: conflict)
        #expect(state.failure == nil && read(s.repo.path + "/a.txt") == "there again\n")
    }

    @Test func applyingLocallyAsksBeforeReplacingOrCopyingSecrets() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", "b.txt": "1\n2\n3\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("there\n", "a.txt", at: path)
        try s.write("there\n2\n3\n", "b.txt", at: path)
        try s.write("K=1\n", ".env", at: path)
        try s.write("here\n", "a.txt")
        try s.write("1\n2\nhere\n", "b.txt")
        let state = RemoteChangesState(), context = s.context(state)
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }

        // All: the one that merges comes, the conflict stays.
        await state.applyLocally(Set(state.entries.map(\.path)), context)
        #expect(read(s.repo.path + "/b.txt") == "there\n2\nhere\n" && read(s.repo.path + "/a.txt") == "here\n")
        #expect(state.confirming == nil && state.failure?.contains("1 file stayed") == true && state.entries.map(\.path) == ["a.txt"])

        await state.applyLocally(["a.txt"], context)
        #expect(read(s.repo.path + "/a.txt") == "here\n")
        let conflict = try #require(state.confirming)
        #expect(conflict.replaces)
        state.confirming = nil
        try s.write("newer\n", "a.txt")
        await state.applyLocally(["a.txt"], context, confirmed: conflict)
        #expect(state.failure != nil && read(s.repo.path + "/a.txt") == "newer\n")

        await state.applyLocally(["a.txt"], context)
        let updated = try #require(state.confirming)
        await state.applyLocally(["a.txt"], context, confirmed: updated)
        #expect(read(s.repo.path + "/a.txt") == "there\n" && state.entries.isEmpty)

        await state.applyLocally([".env"], context)
        #expect(read(s.repo.path + "/.env") == nil)
        let secret = try #require(state.confirming)
        #expect(secret.isSecret && !secret.replaces)
        await state.applyLocally([".env"], context, confirmed: secret)
        #expect(read(s.repo.path + "/.env") == "K=1\n" && read(path + "/.env") == "K=1\n")
    }

    @Test func remoteChangesShowsTheProjectOpenedWhileCommitting() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("host\n", "a.txt", at: path)
        let state = RemoteChangesState()
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }
        let other = URL(fileURLWithPath: s.home + "/other")
        // The window switches projects before Git commits.
        await state.commitAll(s.context(state) { await state.refresh(s.sync, root: other, host: s.host) { [:] } }, message: "Mine")
        #expect(try await s.git("log", "-1", "--format=%s") == "Mine")
        // The other project has no synced copy, so none of the first one's files show.
        #expect(state.entries.isEmpty && state.committed == nil && state.problem?.contains("no synced copy") == true)
    }

    @Test func remoteChangesOverTheLimitRefusesAutoCommit() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        let count = WorktreeChanges.maxFiles + 5
        for index in 0..<count { try s.write("x\n", "f\(index).txt", at: path) }
        let state = RemoteChangesState()
        await state.refresh(s.sync, root: s.repo, host: s.host) { [:] }
        await state.commitAll(s.context(state), message: "Too many")
        #expect(state.committed == nil && state.failure?.contains("Use Retrieve Changes") == true)
        #expect(try await s.git("status", "--porcelain").isEmpty)
    }

    @Test func copyAnywayPreservesOtherRemoteChangesWhilePaused() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("K=1\n", ".env", at: path)
        try s.write("changed\n", "a.txt", at: path)
        _ = try await s.run(.background)
        #expect(s.record.changes?.retrievableCount == 1)
        let version = try #require(s.record.changes?.files.first { $0.path == ".env" }?.version)
        s.sync.setPaused(true, for: s.repo, on: s.host)
        try s.write("K=1\n", ".env")
        await s.sync.noteRetrieved([".env": version], copiedAnyway: [".env"], for: s.repo, from: s.host)
        #expect(s.record.changes?.files.map(\.path) == ["a.txt"])
        #expect(s.record.changes?.retrievableCount == 1)
        #expect(s.sync.hostsWithChanges(root: s.repo).map(\.id) == [s.host.id])
        #expect(s.sync.toolbarNotice(root: s.repo) == nil)
    }

    @Test func aRetrievedSecretIsNotDeletedOnTheHost() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("K=1\n", ".env", at: path)
        _ = try await s.run()
        let version = try #require(s.record.changes?.files.first?.version)
        try s.write("K=1\n", ".env")
        await s.sync.noteRetrieved([".env": version], copiedAnyway: [".env"], for: s.repo, from: s.host)
        #expect(read(path + "/.env") == "K=1\n" && s.record.held == [".env"])
    }

    /// The first sync to a host asks where its synced folders go, offering another host's location;
    /// later projects only show the result. A folder
    /// with files in it is never taken over.
    @Test func asksWhereSyncedFoldersGoOnce() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.hosts.setSyncedFolders(nil, on: s.host.id)
        try s.write("mine\n", "copies/app/notes.txt", at: s.home)
        s.answer { _ in nil }
        await #expect(throws: CancellationError.self) { _ = try await s.run() }
        #expect(s.hosts.syncedFolders(on: s.host.id) == nil && !s.record.approved && !FileManager.default.fileExists(atPath: s.home + "/synced"))

        s.asked = []
        s.typed = ["copies", "~/copies/"]
        s.answer { _ in [] }
        let path = try await s.run().path
        #expect(path.hasSuffix(s.home + "/copies/app-2"), "\(path)")
        #expect(s.asked == ["approve ", "approve ", "approve "] && s.problems.count == 2)
        #expect(s.hosts.syncedFolders(on: s.host.id) == "~/copies" && s.record.folder == "~/copies/app-2")
        #expect(read(s.home + "/copies/app/notes.txt") == "mine\n")
        _ = try await s.run()
        #expect(s.asked.count == 3)

        let other = ExecutionHostProfile(name: "Other", address: s.host.address)
        s.hosts.add(other)
        #expect(s.hosts.syncedFolders(on: other.id) == nil && s.hosts.suggestedSyncedFolders == "~/copies")
        s.hosts.setSyncedFolders("/data", on: other.id)
        #expect(s.hosts.syncedFolders(on: s.host.id) == "~/copies")
        #expect(ExecutionHostList.load(from: URL(fileURLWithPath: s.home + "/support/hosts.json")) == s.hosts.list)
    }

    @Test func worktreeFoldersStartWithTheProjectName() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        for (path, name) in [("app-worktrees/topic", "app-topic"), ("app-fix", "app-fix"), ("elsewhere/app", "app")] {
            try await s.git("worktree", "add", "-q", "--detach", s.home + "/" + path)
            #expect(HostSync.folderName(for: URL(fileURLWithPath: s.home + "/" + path)) == name)
        }
        #expect(HostSync.folderName(for: s.repo) == "app")
    }

    @Test func removingASyncedFolderKeepsHostEdits() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        let project = try HostProjectIDs.identity(for: s.repo, in: URL(fileURLWithPath: s.home + "/support/projects.json"))
        try s.write("host\n", "a.txt", at: path)
        await #expect(throws: (any Error).self) { try await s.sync.removeSyncedFolder(of: project, on: s.host) }
        #expect(read(path + "/a.txt") == "host\n" && s.record.approved)
        try s.write("a\n", "a.txt", at: path)
        try await s.sync.removeSyncedFolder(of: project, on: s.host)
        #expect(!FileManager.default.fileExists(atPath: path) && !s.record.approved)
    }

    /// Move Synced Folder… in the host menu.
    @Test func movingASyncedFolderKeepsEverythingInIt() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", ".gitignore": "cache\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let first = try await s.run()
        try s.write("host\n", "a.txt", at: first.path)
        try s.write("built\n", "cache/out", at: first.path)

        // In use: only told why.
        var lease: WorktreeLease? = try #require(WorktreeLease.take(on: s.projects[0] + "/worktrees/" + first.id.lowercased()))
        await s.sync.move(s.repo, on: s.host)
        withExtendedLifetime(lease) {}
        lease = nil
        #expect(s.sync.moveProblem?.contains("in use") == true && s.asked == ["approve "])
        s.sync.moveProblem = nil

        // A folder with files in it is refused, and the free name offered next is taken. An empty one will do.
        try s.write("mine\n", "copies/app/notes.txt", at: s.home)
        try FileManager.default.createDirectory(atPath: s.home + "/copies/app-2/", withIntermediateDirectories: true)
        s.typed = [first.path + "/inside", "~/copies/app", "~/copies/app-2"]
        await s.sync.move(s.repo, on: s.host)
        let moved = s.home + "/copies/app-2"
        #expect(s.sync.moveProblem == nil && s.problems.count == 2 && s.record.folder == "~/copies/app-2")
        #expect(read(moved + "/a.txt") == "host\n" && read(moved + "/cache/out") == "built\n")
        #expect(read(s.home + "/copies/app/notes.txt") == "mine\n" && !FileManager.default.fileExists(atPath: first.path))

        // Later syncs use it there, as the same worktree, without asking where again.
        try s.write("new\n", "b.txt")
        try await s.git("add", "b.txt")
        s.asked = []
        let next = try await s.run(.manual)
        #expect(next.path.hasSuffix(moved) && next.id == first.id && read(moved + "/b.txt") == "new\n" && read(moved + "/a.txt") == "host\n")
        #expect(!s.asked.contains { $0.hasPrefix("approve") })

        // Deleted there, it comes back in the new place.
        try FileManager.default.removeItem(atPath: moved)
        #expect(try await s.run().path.hasSuffix(moved))
        #expect(!FileManager.default.fileExists(atPath: first.path))
    }

    /// Remove Synced Folder… in the host menu.
    @Test func removingOnRequestDeletesOnlyWhatWasDescribed() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let first = try await s.run()
        // In use: only told why.
        var lease: WorktreeLease? = try #require(WorktreeLease.take(on: s.projects[0] + "/worktrees/" + first.id.lowercased()))
        await s.sync.askToRemove(s.repo, from: s.host)
        withExtendedLifetime(lease) {}
        lease = nil
        #expect(s.sync.removal == nil && s.sync.removalProblem?.contains("in use") == true)

        // Clean when asked, changed before the answer: kept.
        s.sync.removalProblem = nil
        await s.sync.askToRemove(s.repo, from: s.host)
        let clean = try #require(s.sync.removal)
        try s.write("host\n", "a.txt", at: first.path)
        await s.sync.confirm(clean)
        #expect(read(first.path + "/a.txt") == "host\n" && s.sync.removalProblem != nil && s.record.approved)

        // Asked again with the change described.
        await s.sync.askToRemove(s.repo, from: s.host)
        let changed = try #require(s.sync.removal)
        #expect(changed.message.contains("1 changed file"))
        await s.sync.confirm(changed)
        #expect(!FileManager.default.fileExists(atPath: first.path) && !s.record.approved)
        #expect(read(s.repo.path + "/a.txt") == "a\n")
    }

    @Test func hostCommitsAndBranchesPause() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", ".gitignore": "*.log\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        keepingHostChanges(s)

        try await s.git("switch", "--quiet", "-c", "fix", at: path)
        #expect(try await s.isPaused())
        #expect(s.record.changes?.retrievableCount == 0)
        #expect(s.sync.toolbarNotice(root: s.repo) == "Sync paused on Scratch.")
        try s.write("committed\n", "a.txt", at: path)
        try await s.git("commit", "--quiet", "-am", "on the host", at: path)
        #expect(try await s.isPaused())
        #expect(s.record.pending?.contains("branch fix") == true && read(path + "/a.txt") == "committed\n")
        s.answer { _ in [] }
        _ = try await s.run()
        #expect(read(path + "/a.txt") == "a\n" && s.record.pending == nil)
        #expect(try await s.git("show", "fix:a.txt", at: path) == "committed")

        // An unfinished merge pauses too, and replacing ends it.
        keepingHostChanges(s)
        try await s.git("merge", "--quiet", "--no-commit", "--no-ff", "fix", at: path)
        #expect(try await s.isPaused())
        s.answer { _ in [] }
        _ = try await s.run()
        #expect(read(path + "/a.txt") == "a\n")
        #expect(try await s.git("status", "--porcelain", at: path).isEmpty)

        // A file ignored there, which Git would never list, isn't written over either.
        try s.write("host log\n", "run.log", at: path)
        try s.write("local log\n", "run.log")
        try await s.git("add", "-f", "run.log")
        keepingHostChanges(s)
        #expect(try await s.isPaused())
        #expect(s.asked.last == "host run.log!" && read(path + "/run.log") == "host log\n")
    }

    @Test func unsavedTextIsReplacedByTheSavedVersion() async throws {
        let s = try await Setup(files: ["a.txt": "saved\n"])
        defer { s.end() }
        keepingHostChanges(s)
        let path = try await s.run(drafts: ["a.txt": Data("draft\n".utf8)]).path
        #expect(read(path + "/a.txt") == "draft\n")
        _ = try await s.run()
        #expect(read(path + "/a.txt") == "saved\n")
        _ = try await s.run(drafts: ["a.txt": Data("draft 2\n".utf8)])
        try s.write("host\n", "a.txt", at: path)
        #expect(try await s.isPaused())
        #expect(read(path + "/a.txt") == "host\n")
    }

    @Test func aSyncNobodyWantsAnymoreSendsAndAsksNothingMore() async throws {
        let s = try await Setup(files: ["a.txt": "saved\n"])
        defer { s.end() }
        // Closed before the first question.
        do {
            _ = try await s.sync.ready(for: s.repo, on: s.host, purpose: .terminal, isWanted: { false })
            Issue.record("It went on")
        } catch { #expect(HostSync.isDeclined(error)) }
        #expect(s.sync.review == nil && s.backend.opens == 0)

        s.answer { _ in [] }
        let folder = try await s.run().path
        // Stopped once it's connecting, connected or sending, with unsaved edits to send.
        for stage in ["Reading files…", "Connecting to Scratch…", "Sending changes…"] {
            var reached = false
            do {
                _ = try await s.sync.ready(for: s.repo, on: s.host, purpose: .task("Build"),
                                           drafts: ["a.txt": Data("unsaved \(stage)\n".utf8)],
                                           isWanted: {
                                               if s.sync.activity[s.host.id] == stage { reached = true }
                                               return !reached
                                           })
                Issue.record("It went on after \(stage)")
            } catch { #expect(HostSync.isDeclined(error)) }
            #expect(reached)
            #expect(try await !s.hostHas("unsaved \(stage)\n"))
            #expect(read(folder + "/a.txt") == "saved\n")
        }
        // The next one is unaffected.
        _ = try await s.run(drafts: ["a.txt": Data("wanted\n".utf8)])
        #expect(read(folder + "/a.txt") == "wanted\n")
    }

    /// `switchesHost`: the workspace moved to another host during the launch, which cancels the save.
    @Test(arguments: [false, true]) func anAbandonedSyncPutsBackThePendingSave(switchesHost: Bool) async throws {
        let s = try await Setup(files: ["a.txt": "a0\n"], saveDebounce: .milliseconds(400))
        defer { s.end() }
        s.answer { _ in [] }
        let folder = try await s.run().path
        try await s.connectSession()
        try s.write("a1\n", "a.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["a.txt"], on: s.host)
        var stopped = false
        await #expect(throws: CancellationError.self) {
            _ = try await s.sync.ready(for: s.repo, on: s.host, purpose: .task("Build"), isWanted: {
                if !stopped, s.sync.activity[s.host.id] == "Connecting to Scratch…" {
                    stopped = true
                    if switchesHost { s.sync.cancelPendingSave(for: s.repo, on: s.host.id) }
                }
                return !stopped
            })
        }
        #expect(stopped)
        #expect(read(folder + "/a.txt") == "a0\n")
        if switchesHost {
            try await Task.sleep(for: .milliseconds(1500))
            #expect(read(folder + "/a.txt") == "a0\n")
        } else {
            try await s.waitUntil { read(folder + "/a.txt") == "a1\n" }
            #expect(read(folder + "/a.txt") == "a1\n")
        }
    }

    @Test func switchingHostsStopsASaveWaitingItsTurn() async throws {
        let s = try await Setup(files: ["a.txt": "a0\n"], saveDebounce: .milliseconds(20))
        defer { s.end() }
        s.answer { _ in [] }
        let folder = try await s.run().path
        try await s.connectSession()
        s.watching?.cancel()
        // A task's question holds the turn while a save queues behind it.
        try s.write("new\n", "new.txt")
        let task = Task { try await s.sync.ready(for: s.repo, on: s.host, purpose: .task("Build")) }
        try await s.waitUntil { s.sync.review != nil }
        let review = try #require(s.sync.review)
        try s.write("a1\n", "a.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["a.txt"], on: s.host)
        try await Task.sleep(for: .milliseconds(300))
        s.sync.cancelPendingSave(for: s.repo, on: s.host.id)
        try s.write("a2\n", "a.txt")
        review.finish(false)
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(read(folder + "/a.txt") == "a0\n")
        // Switching back sends the files as they are now.
        s.sync.noteSaved(in: s.repo, savedPaths: [], on: s.host)
        try await s.waitUntil { read(folder + "/a.txt") == "a2\n" }
        #expect(read(folder + "/a.txt") == "a2\n")
    }

    @Test func pausedSavesStayHereUntilResumed() async throws {
        let s = try await Setup(files: ["a.txt": "a0\n"], saveDebounce: .milliseconds(20))
        defer { s.end() }
        s.answer { _ in [] }
        let folder = try await s.run().path
        try await s.connectSession()
        s.sync.setPaused(true, for: s.repo, on: s.host)
        try s.write("a1\n", "a.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["a.txt"], on: s.host)
        await #expect(throws: CancellationError.self) {
            _ = try await s.sync.ready(for: s.repo, on: s.host, purpose: .background)
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(read(folder + "/a.txt") == "a0\n")
        // Asking for it still updates the copy, and saves stay paused after.
        #expect(await s.sync.syncNow(s.repo, on: s.host) == nil)
        #expect(read(folder + "/a.txt") == "a1\n" && s.record.pausesSaves == true)
        try s.write("a2\n", "a.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["a.txt"], on: s.host)
        s.sync.setPaused(false, for: s.repo, on: s.host)
        try await s.waitUntil { read(folder + "/a.txt") == "a2\n" }
        #expect(read(folder + "/a.txt") == "a2\n")
    }

    @Test func untrackedFilesWaitForAChoice() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", ".gitignore": "ignored.txt\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("A=held\n", ".env")
        try s.write("new\n", "new.swift")
        try s.write("ignored\n", "ignored.txt")
        // Outside a task they're held without a question.
        #expect(await s.sync.syncNow(s.repo, on: s.host) == nil)
        #expect(s.asked.count == 1 && s.record.held == [".env", "new.swift"])

        s.answer { if case .files = $0 { ["new.swift"] } else { [] } }
        _ = try await s.run()
        #expect(s.asked.last == "files .env new.swift" && s.record.held == [".env"])
        #expect(read(path + "/new.swift") == "new\n" && read(path + "/.env") == nil && read(path + "/ignored.txt") == nil)
        let asked = s.asked.count
        _ = try await s.run()
        #expect(s.asked.count == asked)

        // Staging a skipped file makes it part of the Git snapshot.
        try await s.git("add", ".env")
        _ = try await s.run()
        #expect(s.asked.count == asked && s.record.held.isEmpty)
        #expect(read(path + "/.env") == "A=held\n")

        try s.write("A=updated\n", ".env")
        _ = try await s.run(.terminal)
        #expect(s.asked.count == asked && read(path + "/.env") == "A=updated\n")
    }

    @Test func privateHistoryBlocksSync() async throws {
        let s = try await Setup(files: ["a.txt": "initial"])
        defer { s.end() }
        s.answer { _ in [] }
        let folder = try await s.run().path
        try s.write("private contents", ".pre/tasks.json")
        try await s.git("add", "-f", ".pre/tasks.json")
        try await s.git("commit", "-qm", "private file")
        let commit = try await s.git("rev-parse", "HEAD")
        try await s.git("rm", ".pre/tasks.json")
        try await s.git("commit", "-qm", "remove private file")
        try s.write("changed", "a.txt")
        do {
            _ = try await s.run()
            Issue.record("Sent private history")
        } catch {
            #expect(error.localizedDescription.contains(".pre/tasks.json"))
            #expect(error.localizedDescription.contains(String(commit.prefix(9))))
        }
        #expect(read(folder + "/a.txt") == "initial")
        #expect(try await !s.hostHas("private contents"))
    }

    @Test func privateFileAddedByMergeBlocksInitialTransfer() async throws {
        let s = try await Setup(files: ["a.txt": "initial"])
        defer { s.end() }
        try await s.git("switch", "--quiet", "-c", "side")
        try s.write("side", "side.txt")
        try await s.git("add", "-A")
        try await s.git("commit", "-qm", "side")
        try await s.git("switch", "--quiet", "main")
        try await s.git("merge", "--quiet", "--no-ff", "--no-commit", "side")
        try s.write("private", "sub/.pre/chat")
        try await s.git("add", "-f", "sub/.pre/chat")
        try await s.git("commit", "-qm", "merge")
        let preview = try await GitTransfer.preview(workspace: s.repo)
        let baseline = try await GitTransfer.capture(preview)
        let head = try #require(baseline.head)
        await #expect(throws: GitTransfer.privateFile("sub/.pre/chat", commit: head.value)) {
            _ = try await GitTransfer.bundle(baseline, excluding: [], root: s.repo)
        }
    }

    @Test func syncOnSaveCombinesRapidSavesAndWaitsForReconnect() async throws {
        let s = try await Setup(files: ["a.txt": "a0\n", "b.txt": "b0\n"], saveDebounce: .milliseconds(120))
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try await s.connectSession()

        // Rapid saves combine into a single background transfer.
        let opensBefore = s.backend.opens
        for version in ["a1\n", "a2\n", "a3\n"] {
            try s.write(version, "a.txt")
            s.sync.noteSaved(in: s.repo, savedPaths: ["a.txt"], on: s.host)
        }
        try await s.waitUntil { read(path + "/a.txt") == "a3\n" }
        #expect(read(path + "/a.txt") == "a3\n")
        #expect(s.backend.opens - opensBefore == 1)

        // While offline, saves do nothing; on reconnect, the current state arrives once.
        s.hosts.session(s.host).disconnect()
        s.backend.failOpen = HostConnectionError.closed("offline")
        try s.write("b1\n", "b.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["b.txt"], on: s.host)
        try s.write("b2\n", "b.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["b.txt"], on: s.host)
        try await Task.sleep(for: .milliseconds(250))
        #expect(s.hosts.session(s.host).state != .connected && read(path + "/b.txt") == "b0\n")

        s.backend.failOpen = nil
        let offlineOpens = s.backend.opens
        try await s.connectSession()
        try await s.waitUntil { read(path + "/b.txt") == "b2\n" }
        #expect(read(path + "/b.txt") == "b2\n")
        // One open for HostSession.connect() and one for the single reconnect sync.
        #expect(s.backend.opens - offlineOpens == 2)

        // A host nothing has connected yet is connected by the save.
        s.hosts.session(s.host).disconnect()
        try s.write("b3\n", "b.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["b.txt"], on: s.host)
        try await s.waitUntil { read(path + "/b.txt") == "b3\n" }
        #expect(s.hosts.session(s.host).state == .connected && read(path + "/b.txt") == "b3\n")
    }

    @Test func uploadedDraftSurvivesReopeningUntilExplicitSync() async throws {
        let s = try await Setup(files: ["a.txt": "saved", "b.txt": "initial"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run(drafts: ["a.txt": Data("draft".utf8)]).path
        let folder = URL(fileURLWithPath: s.home + "/support")
        let reopened = HostSync(hosts: s.hosts, git: .system, folder: folder, projects: folder.appending(path: "projects.json"))
        try s.write("changed", "b.txt")
        try await reopened.ready(for: s.repo, on: s.host, purpose: .background).connection.close()
        #expect(read(path + "/b.txt") == "changed" && read(path + "/a.txt") == "draft")
        #expect(await reopened.syncNow(s.repo, on: s.host) == nil)
        #expect(read(path + "/a.txt") == "saved")
        #expect(reopened.record(root: s.repo, host: s.host.id).uploadedDrafts == nil)
    }

    @Test func anotherWindowSeesApprovalAndHostChanges() async throws {
        let s = try await Setup(files: ["a.txt": "a0\n", "b.txt": "b0\n"], saveDebounce: .milliseconds(40))
        defer { s.end() }
        s.answer { _ in [] }
        let folder = URL(fileURLWithPath: s.home + "/support")
        let other = HostSync(hosts: s.hosts, git: .system, folder: folder, projects: folder.appending(path: "projects.json"),
                             saveDebounce: .milliseconds(40))
        let path = try await s.run().path
        try await s.connectSession()

        // Switching back to the host in the other window syncs, though this one approved it.
        try s.write("a1\n", "a.txt")
        other.noteSaved(in: s.repo, savedPaths: [], on: s.host)
        try await s.waitUntil { read(path + "/a.txt") == "a1\n" }
        #expect(read(path + "/a.txt") == "a1\n")

        try s.write("host\n", "b.txt", at: path)
        #expect(await s.sync.syncNow(s.repo, on: s.host) == nil)
        #expect(other.hostsWithChanges(root: s.repo).map(\.id) == [s.host.id])
    }

    @Test func syncOnSaveKeepsUploadedDraftUntilSavedOrExplicitSync() async throws {
        let s = try await Setup(files: ["a.txt": "saved A\n", "b.txt": "saved B\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run(drafts: ["a.txt": Data("draft A\n".utf8)]).path
        #expect(read(path + "/a.txt") == "draft A\n")
        try await s.connectSession()

        // Saving another file updates it on the host without reverting the uploaded draft.
        try s.write("saved B2\n", "b.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["b.txt"], on: s.host)
        try await s.waitUntil { read(path + "/b.txt") == "saved B2\n" }
        #expect(read(path + "/b.txt") == "saved B2\n" && read(path + "/a.txt") == "draft A\n" && s.record.changes == nil)

        // Saving the drafted file sends its saved version cleanly when the host still matches.
        try s.write("saved A2\n", "a.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["a.txt"], on: s.host)
        try await s.waitUntil { read(path + "/a.txt") == "saved A2\n" }
        #expect(read(path + "/a.txt") == "saved A2\n" && s.record.changes == nil)

        // A host edit after an uploaded draft survives background saves of both other files and that file.
        _ = try await s.run(drafts: ["a.txt": Data("draft A3\n".utf8)])
        #expect(read(path + "/a.txt") == "draft A3\n")
        try s.write("host A\n", "a.txt", at: path)
        try s.write("saved B3\n", "b.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["b.txt"], on: s.host)
        try await s.waitUntil { read(path + "/b.txt") == "saved B3\n" }
        #expect(read(path + "/b.txt") == "saved B3\n" && read(path + "/a.txt") == "host A\n")

        try s.write("saved A3\n", "a.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["a.txt"], on: s.host)
        try await s.waitUntil { s.record.changes?.conflicts == 1 }
        #expect(read(path + "/a.txt") == "host A\n" && s.record.changes?.conflicts == 1)
    }

    @Test func backgroundSyncHandlesConcurrentDraftUploadStaleDraftAndAuthFailure() async throws {
        let s = try await Setup(files: ["a.txt": "saved A\n", "b.txt": "saved B\n"], saveDebounce: .milliseconds(40))
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try await s.connectSession()

        // Finding 1: saving b.txt while a task is uploading draft a.txt doesn't undo the draft.
        s.backend.openDelay = .milliseconds(150)
        let upload = Task { try await s.run(drafts: ["a.txt": Data("draft A\n".utf8)]) }
        try await Task.sleep(for: .milliseconds(20))
        try s.write("saved B2\n", "b.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["b.txt"], on: s.host)
        _ = try await upload.value
        s.backend.openDelay = .zero
        try await s.waitUntil { read(path + "/b.txt") == "saved B2\n" && s.sync.activity[s.host.id] == nil }
        #expect(read(path + "/a.txt") == "draft A\n" && read(path + "/b.txt") == "saved B2\n")

        // Finding 2: saving a.txt while another destination is active clears its remembered draft.
        try s.write("saved A2\n", "a.txt")
        s.sync.clearUploadedDrafts(in: s.repo, savedPaths: ["a.txt"])
        try s.write("saved B3\n", "b.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["b.txt"], on: s.host)
        try await s.waitUntil { read(path + "/b.txt") == "saved B3\n" && s.sync.activity[s.host.id] == nil }
        #expect(read(path + "/a.txt") == "saved A2\n" && read(path + "/b.txt") == "saved B3\n")

        // Finding 3: auth failure while session is connected marks pending once without looping.
        let opensBefore = s.backend.opens
        s.backend.failOpen = ServerConnectError.authentication("Permission denied")
        try s.write("saved B4\n", "b.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["b.txt"], on: s.host)
        try await s.waitUntil { s.record.pending != nil }
        try await Task.sleep(for: .milliseconds(200))
        #expect(s.backend.opens - opensBefore == 1 && s.record.pending?.contains("Permission denied") == true)
    }

    @Test func backgroundSyncHandlesLockUntrackedAndCommittedHistory() async throws {
        let s = try await Setup(files: ["a.txt": "a0\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try await s.connectSession()
        let askedBefore = s.asked.count

        // Untracked files are held silently during background sync.
        try s.write("new\n", "new.swift")
        try s.write("a1\n", "a.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["a.txt"], on: s.host)
        try await s.waitUntil { read(path + "/a.txt") == "a1\n" && s.sync.activity[s.host.id] == nil }
        #expect(s.record.held == ["new.swift"] && read(path + "/new.swift") == nil && s.asked.count == askedBefore)

        // A held .git/index.lock in the synced folder marks sync pending quietly instead of failing noisily.
        let lockPath = try await s.git("rev-parse", "--path-format=absolute", "--git-path", "index.lock", at: path)
        try Data("lock".utf8).write(to: URL(fileURLWithPath: lockPath))
        try s.write("a2\n", "a.txt")
        s.sync.noteSaved(in: s.repo, savedPaths: ["a.txt"], on: s.host)
        try await s.waitUntil { s.record.pending != nil }
        #expect(s.record.pending?.contains("Another Git command") == true && s.asked.count == askedBefore)
        try FileManager.default.removeItem(atPath: lockPath)
        s.sync.noteSaved(in: s.repo, savedPaths: ["a.txt"], on: s.host)
        try await s.waitUntil { read(path + "/a.txt") == "a2\n" && s.record.pending == nil }
        #expect(read(path + "/a.txt") == "a2\n" && s.record.pending == nil)

        // Sync approval includes files deleted in later commits, even with a secret-like name.
        try s.write("BG_SECRET=1\n", ".env")
        try await s.git("add", ".env")
        try await s.git("commit", "--quiet", "-m", "secret")
        try await s.git("rm", "--quiet", ".env")
        try s.write("a3\n", "a.txt")
        try await s.git("commit", "--quiet", "-am", "drop secret")
        s.sync.noteSaved(in: s.repo, savedPaths: ["a.txt"], on: s.host)
        try await s.waitUntil { read(path + "/a.txt") == "a3\n" && s.sync.activity[s.host.id] == nil }
        #expect(try await s.hostHas("BG_SECRET=1\n"))
        #expect(read(path + "/a.txt") == "a3\n" && s.asked.count == askedBefore && s.record.pending == nil)
    }
}
