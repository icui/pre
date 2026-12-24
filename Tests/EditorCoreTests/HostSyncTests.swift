import Darwin
import EditorCore
import Foundation
import PreCore
import PreExecution
import PreHostClient
import PreHostUI
@testable import PreServer
import Testing

/// The synced folder end to end: the client's sync, a real owner in a scratch home, and real Git
/// on both sides. `answer` stands in for the person at the review sheet.
@MainActor
@Suite(.serialized) struct HostSyncTests {
    @MainActor private final class Backend: HostBackend {
        let line: SocketTransport
        init(_ line: SocketTransport) { self.line = line }
        func open(_ profile: ExecutionHostProfile, workspace: Identity<Workspace>,
                  progress: @escaping (HostConnection.Stage) -> Void) async throws -> HostConnection { try await line.open(workspace) }
        func reaches(_ profile: ExecutionHostProfile) async throws -> String { "scratch" }
        func knownFingerprints(_ profile: ExecutionHostProfile) async -> [String] { [] }
        func fetchHostKey(_ profile: ExecutionHostProfile) async throws -> HostKeyOffer { .init(lines: "", fingerprints: []) }
        func trust(_ offer: HostKeyOffer) throws {}
        func isTrustedInPre(_ profile: ExecutionHostProfile) async -> Bool { true }
        func forgetTrustedKey(_ profile: ExecutionHostProfile) async throws {}
        let hostKeyHint = ""
    }

    @MainActor private final class Setup {
        let home: String, repo: URL, owner: ServerOwner, sync: HostSync
        let host = ExecutionHostProfile(name: "Scratch", address: .manual(user: "u", host: "h", port: 22, identityFile: "/k"))
        /// What was asked, in order.
        var asked: [String] = []
        private var watching: Task<Void, Never>?

        init(files: [String: String]) async throws {
            home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/hs-" + UUID().uuidString.prefix(8)
            repo = URL(fileURLWithPath: home + "/app")
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            let runtime = try RuntimeDirectory.prepare(home: home)
            let line = SocketTransport(path: runtime.socketPath)
            owner = try #require(try ServerOwner.start(runtime: runtime, home: home, release: line.artifact.release))
            let folder = URL(fileURLWithPath: home + "/support")
            let hosts = HostsModel(listURL: folder.appending(path: "hosts.json"), backend: Backend(line), localTarget: nil)
            sync = HostSync(hosts: hosts, git: .system, folder: folder, projects: folder.appending(path: "projects.json"))
            try await git("init", "--quiet", "--initial-branch=main")
            for (path, text) in files { try write(text, path) }
            try await git("add", "-A")
            try await git("commit", "--quiet", "-m", "initial")
        }

        func end() {
            watching?.cancel()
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
            case .approve(let preview): "approve " + preview.untracked.joined(separator: " ")
            case .files(let files): "files " + files.joined(separator: " ")
            case .secrets(let findings): "secrets " + findings.map(\.version.path).joined(separator: " ")
            case .hostChanges(let changes, _): "host " + changes.files.joined(separator: " ")
            }
        }

        func run(_ purpose: HostSync.Purpose = .task("Build"), _ target: HostSync.Target = .syncedFolder,
                 drafts: [String: Data] = [:]) async throws -> (path: String, id: String, notice: String?) {
            let ready = try await sync.ready(target, for: repo, on: host, purpose: purpose, drafts: drafts)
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

        /// Whether any repository on the host holds these bytes.
        func hostHas(_ text: String) async throws -> Bool {
            try write(text, "probe-blob", at: home)
            let id = try await git("hash-object", home + "/probe-blob")
            let checkouts = try FileManager.default.contentsOfDirectory(atPath: home + "/Pre Workspaces").filter { !$0.hasSuffix("-worktrees") }
            for checkout in checkouts where (try? await git("cat-file", "-e", id, at: home + "/Pre Workspaces/" + checkout)) != nil { return true }
            return false
        }
    }

    private func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    private func date(_ path: String) -> [Int]? {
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
        let lease = try #require(WorktreeLease.take(on: first.path))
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

        // A separate copy leaves it alone.
        let other = try await s.run(.task("Build"), .newWorktree)
        #expect(other.path != first.path && read(other.path + "/a.txt") == "a2\n")
    }

    @Test func hostEditsPauseEverythingUntilReplaced() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", "b.txt": "b\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("host\n", "a.txt", at: path)
        try s.write("local\n", "b.txt")
        s.answer { if case .hostChanges = $0 { nil } else { [] } }
        #expect(try await s.isPaused())
        #expect(s.asked.last == "host a.txt" && s.record.pending?.contains("1 file changed on the host") == true)
        #expect(read(path + "/a.txt") == "host\n" && read(path + "/b.txt") == "b\n")

        // A terminal still opens there, saying why it's behind.
        let shell = try await s.run(.terminal)
        #expect(shell.path == path && shell.notice?.contains("1 file changed on the host") == true)

        // The same edit made here isn't a conflict.
        try s.write("host\n", "a.txt")
        let asked = s.asked.count
        _ = try await s.run()
        #expect(s.asked.count == asked && read(path + "/b.txt") == "local\n" && s.record.pending == nil)

        // Replacing what was shown is refused once more changed: it asks again with the new state.
        try s.write("host again\n", "a.txt", at: path)
        var shown = 0
        s.answer { kind in
            guard case .hostChanges = kind else { return [] }
            shown += 1
            if shown == 1 { try? s.write("and more\n", "new.txt", at: path) }
            return []
        }
        _ = try await s.run()
        #expect(shown == 2 && s.asked.last == "host a.txt new.txt")
        #expect(read(path + "/a.txt") == "host\n" && read(path + "/new.txt") == nil)
    }

    @Test func hostCommitsAndBranchesPause() async throws {
        let s = try await Setup(files: ["a.txt": "a\n", ".gitignore": "*.log\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        s.answer { if case .hostChanges = $0 { nil } else { [] } }

        try await s.git("switch", "--quiet", "-c", "fix", at: path)
        #expect(try await s.isPaused())
        try s.write("committed\n", "a.txt", at: path)
        try await s.git("commit", "--quiet", "-am", "on the host", at: path)
        #expect(try await s.isPaused())
        #expect(s.record.pending?.contains("branch fix") == true && read(path + "/a.txt") == "committed\n")
        s.answer { _ in [] }
        _ = try await s.run()
        #expect(read(path + "/a.txt") == "a\n" && s.record.pending == nil)
        #expect(try await s.git("show", "fix:a.txt", at: path) == "committed")

        // A file ignored there, which Git would never list, isn't written over either.
        try s.write("host log\n", "run.log", at: path)
        try s.write("local log\n", "run.log")
        try await s.git("add", "-f", "run.log")
        s.answer { if case .hostChanges = $0 { nil } else { [] } }
        #expect(try await s.isPaused())
        #expect(s.asked.last == "host run.log" && read(path + "/run.log") == "host log\n")
    }

    @Test func unsavedTextIsReplacedByTheSavedVersion() async throws {
        let s = try await Setup(files: ["a.txt": "saved\n"])
        defer { s.end() }
        s.answer { if case .hostChanges = $0 { nil } else { [] } }
        let path = try await s.run(drafts: ["a.txt": Data("draft\n".utf8)]).path
        #expect(read(path + "/a.txt") == "draft\n")
        _ = try await s.run()
        #expect(read(path + "/a.txt") == "saved\n")
        _ = try await s.run(drafts: ["a.txt": Data("draft 2\n".utf8)])
        try s.write("host\n", "a.txt", at: path)
        #expect(try await s.isPaused())
        #expect(read(path + "/a.txt") == "host\n")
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

        // Staging isn't consent for a likely secret.
        try await s.git("add", ".env")
        s.answer { if case .secrets = $0 { nil } else { [] } }
        #expect(try await s.isPaused())
        #expect(s.asked.last == "secrets .env")
        #expect(try await !s.hostHas("A=held\n"))
        try await s.git("rm", "--quiet", "--cached", ".env")

        // The host menu can still allow it.
        s.answer { if case .files = $0 { [".env"] } else { nil } }
        #expect(try await s.sync.reviewHeldFiles(s.repo, on: s.host))
        _ = try await s.run()
        #expect(read(path + "/.env") == "A=held\n" && s.record.held.isEmpty)
    }

    @Test func secretsInHistoryStopTheTransfer() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        s.answer { _ in [] }
        let path = try await s.run().path
        try s.write("KEY=1\n", "config/.ENV")
        try await s.git("add", "-A")
        try await s.git("commit", "--quiet", "-m", "oops")
        let commit = try await s.git("rev-parse", "HEAD")
        try await s.git("rm", "--quiet", "config/.ENV")
        try s.write("a2\n", "a.txt")
        try await s.git("commit", "--quiet", "-am", "remove it")

        var found: [SecretFinding] = []
        s.answer { if case .secrets(let list) = $0 { found = list; return nil } else { return [] } }
        #expect(try await s.isPaused())
        #expect(found.map(\.version.path) == ["config/.ENV"] && found.first?.commits == [commit] && found.first?.isCurrent == false)
        // Sync Now and a new worktree are held to the same.
        #expect(await s.sync.syncNow(s.repo, on: s.host) == nil)
        await #expect(throws: HostSync.Paused.self) { _ = try await s.run(.task("Build"), .newWorktree) }
        #expect(s.asked.suffix(3).allSatisfy { $0 == "secrets config/.ENV" } && s.record.pending != nil)
        #expect(try await !s.hostHas("KEY=1\n"))
        #expect(read(path + "/a.txt") == "a\n")

        s.answer { _ in [] }
        _ = try await s.run()
        #expect(read(path + "/a.txt") == "a2\n" && s.record.pending == nil)
        // Agreed to for that version only.
        try s.write("KEY=2\n", "config/.ENV")
        try await s.git("add", "-A")
        s.answer { if case .secrets = $0 { nil } else { [] } }
        #expect(try await s.isPaused())
        #expect(try await !s.hostHas("KEY=2\n"))

        // A terminal in a new worktree has no folder to fall back on, so it asks too.
        let asked = s.asked.count
        await #expect(throws: HostSync.Paused.self) { _ = try await s.run(.terminal, .newWorktree) }
        #expect(s.asked.count == asked + 1 && s.asked.last == "secrets config/.ENV")
        s.answer { _ in [] }
        let copy = try await s.run(.terminal, .newWorktree)
        #expect(copy.path != path && read(copy.path + "/config/.ENV") == "KEY=2\n" && s.record.pending == nil)

        // Approving a staged version doesn't cover the next edit, staged or only saved.
        try s.write("KEY=3\n", "config/.ENV")
        s.answer { if case .secrets = $0 { nil } else { [] } }
        #expect(try await s.isPaused())
        #expect(try await !s.hostHas("KEY=3\n"))
    }

    @Test func mergesDontHideSecrets() async throws {
        let s = try await Setup(files: ["a.txt": "a\n"])
        defer { s.end() }
        let start = try CommitID(try await s.git("rev-parse", "HEAD"))
        try await s.git("switch", "--quiet", "-c", "side")
        try s.write("side\n", "server.pem")
        try await s.git("add", "-A")
        try await s.git("commit", "--quiet", "-m", "side")
        try await s.git("switch", "--quiet", "main")
        try s.write("main\n", "a.txt")
        try await s.git("commit", "--quiet", "-am", "main")
        try await s.git("merge", "--quiet", "--no-commit", "side")
        try s.write("only in the merge\n", "id_rsa")
        try await s.git("rm", "--quiet", "--cached", "server.pem")
        try await s.git("add", "id_rsa")
        try await s.git("commit", "--quiet", "-m", "merge")
        try FileManager.default.removeItem(at: s.repo.appending(path: "server.pem"))
        let preview = try await GitTransfer.preview(workspace: s.repo)
        let baseline = try await GitTransfer.capture(preview)
        let all = try await GitTransfer.outgoingSecrets(baseline, excluding: [start], root: s.repo)
        #expect(Set(all.map(\.version.path)) == ["server.pem", "id_rsa"])
        #expect(try await GitTransfer.outgoingSecrets(baseline, excluding: [try #require(baseline.head)], root: s.repo).isEmpty)
    }
}
