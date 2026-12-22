import Darwin
import Foundation
import Testing
@testable import EditorCore
import PreExecution
@testable import PreServer

extension CommitID {
    static func zero(_ digit: String) -> CommitID { try! CommitID(String(repeating: digit, count: 40)) }
}

/// Step 31: sending history, staged and working changes to Pre Server and rebuilding them on the
/// host, with real Git and a real owner over its socket (no SSH).
@MainActor
@Suite("Host transfer", .serialized)
struct HostTransferTests {
    private let home: String

    init() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pt-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let canonical = try #require(realpath(url.path, nil))
        defer { free(canonical) }
        home = String(cString: canonical)
    }

    // MARK: Helpers

    @discardableResult
    private func git(_ args: String..., in folder: String) async throws -> String {
        let output = await ProcessRunner.shared.run(ProcessRequest(
            executable: "/usr/bin/git", arguments: Array(args), workingDirectory: URL(fileURLWithPath: folder),
            environmentAdditions: ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
                                   "GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@example.com",
                                   "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@example.com"]), timeout: 60)
        guard output.outcome.isSuccess else { throw GitSnapshot.Failure.git("git \(args.joined(separator: " ")): " + output.stderrText) }
        return output.stdoutText
    }

    private func fails(_ args: String..., in folder: String) async -> Bool {
        await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/git", arguments: Array(args),
                                                      workingDirectory: URL(fileURLWithPath: folder)), timeout: 60).outcome.isSuccess == false
    }

    private func write(_ text: String, _ path: String, in folder: String) throws {
        let url = URL(fileURLWithPath: folder).appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String, in folder: String) -> String? {
        try? String(contentsOfFile: folder + "/" + path, encoding: .utf8)
    }

    private func repository(_ name: String, branch: String = "main") async throws -> String {
        let path = home + "/client/" + name
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try await git("init", "-q", "--initial-branch=" + branch, in: path)
        return path
    }

    private func start() throws -> (ServerOwner, RuntimeDirectory) {
        let runtime = try RuntimeDirectory.prepare(home: home)
        return (try #require(try ServerOwner.start(runtime: runtime, home: home)), runtime)
    }

    private func greet(_ runtime: RuntimeDirectory, _ workspace: Identity<Workspace>) async throws -> Client {
        let client = try Client(runtime)
        _ = try await client.call(.hello(protocolVersion: ServerProtocol.version, workspace: workspace))
        return client
    }

    /// What `HostConnection.send` does, over the test client.
    private func send(_ baseline: GitBaseline, root: String, project: String, over client: Client,
                      mangle: (Data) -> Data = { $0 }) async throws -> (bytes: Int, project: HostProject) {
        guard case .commits(let haves)? = try await client.call(.haves) else { throw GitSnapshot.Failure.git("haves") }
        let bundle = try await GitTransfer.bundle(baseline, excluding: haves, root: URL(fileURLWithPath: root)) ?? Data()
        let sent = mangle(bundle)
        let transfer = UUID()
        var offset = 0
        while offset < sent.count {
            let end = min(offset + ServerProtocol.maxChunk, sent.count)
            #expect(try await client.call(.upload(transfer: transfer, chunk: sent.subdata(in: offset..<end))) == .ok)
            offset = end
        }
        let reply = try await client.call(.importSnapshot(transfer: transfer, baseline: baseline, size: bundle.count, project: project))
        guard case .project(let host)? = reply else { throw GitSnapshot.Failure.git("import: \(String(describing: reply))") }
        return (bundle.count, host)
    }

    private func prepare(_ baseline: GitBaseline, workspace: Identity<Workspace>, over client: Client) async throws -> String {
        let reply = try await client.call(.prepare(worktree: Worktree(workspace: workspace, host: .init()), snapshot: baseline.snapshot))
        guard case .prepared(let path)? = reply else { throw GitSnapshot.Failure.git("prepare: \(String(describing: reply))") }
        return path
    }

    private func statusLines(_ folder: String) async throws -> Set<String> {
        Set(try await git("status", "--porcelain=v1", "-uall", in: folder).split(separator: "\n").map(String.init))
    }

    // MARK: Tests

    @Test func historyStagedAndWorkingChangesArriveExactly() async throws {
        defer { try? FileManager.default.removeItem(atPath: home) }
        let repo = try await repository("client app")
        for (name, text) in [("a.txt", "a1\n"), ("b.txt", "b1\n"), ("old.txt", "old\n"), ("gone.txt", "gone\n"),
                             ("tool.sh", "#!/bin/sh\n"), ("docs/secret.txt", "s3cret\n"), (".gitignore", "build/\n")] {
            try write(text, name, in: repo)
        }
        chmod(repo + "/tool.sh", 0o755)
        try FileManager.default.createSymbolicLink(atPath: repo + "/link-out", withDestinationPath: "../outside.txt")
        try FileManager.default.createSymbolicLink(atPath: repo + "/link-in", withDestinationPath: "a.txt")
        try await git("add", "-A", in: repo)
        try await git("commit", "-q", "-m", "one", in: repo)
        try await git("rm", "-q", "docs/secret.txt", in: repo)
        try await git("commit", "-q", "-m", "two", in: repo)
        try write("a2\n", "a.txt", in: repo)
        try await git("commit", "-q", "-am", "three", in: repo)
        let bare = home + "/client/remote.git"
        try await git("init", "-q", "--bare", bare, in: home)
        try await git("remote", "add", "origin", bare, in: repo)
        try await git("push", "-q", "-u", "origin", "main", in: repo)
        try write("four\n", "four.txt", in: repo)
        try await git("add", "four.txt", in: repo)
        try await git("commit", "-q", "-m", "four", in: repo)

        // Partial staging, a staged rename, an unstaged deletion and mode change, untracked,
        // ignored and private files, and an unsaved draft.
        try write("b2\n", "b.txt", in: repo)
        try await git("add", "b.txt", in: repo)
        try write("b3\n", "b.txt", in: repo)
        try await git("mv", "old.txt", "new.txt", in: repo)
        try FileManager.default.removeItem(atPath: repo + "/gone.txt")
        chmod(repo + "/tool.sh", 0o644)
        try write("keep\n", "keep.txt", in: repo)
        try write("skip\n", "skip.txt", in: repo)
        try write("object\n", "build/out.o", in: repo)
        try write("{}\n", ".pre/settings.json", in: repo)
        try write("*\n", ".pre/.gitignore", in: repo)
        // A nested workspace's .pre that Git doesn't ignore (workspace.keepPreOutOfGit off).
        try write("{}\n", "docs/.pre/settings.json", in: repo)
        let clientStatus = try await git("status", "--porcelain=v2", "-z", "--branch", in: repo)
        let clientStaged = try await git("diff", "--cached", "-M", in: repo)
        let clientLog = try await git("log", "--format=%H %s", in: repo)
        let clientBlame = try await git("blame", "--porcelain", "HEAD", "--", "a.txt", in: repo)

        // An unsaved edit to an ignored file is never offered, like the file itself.
        let preview = try await GitTransfer.preview(workspace: URL(fileURLWithPath: repo), drafts: ["a.txt", "build/out.o"])
        #expect(preview.drafts == ["a.txt"])
        #expect(preview.problems.isEmpty)
        #expect(preview.commits == 4 && preview.unpushed == 1 && preview.remotes == ["origin"])
        #expect(preview.staged == [GitTransfer.Change(status: "M", path: "b.txt"),
                                   GitTransfer.Change(status: "R", path: "new.txt", from: "old.txt")])
        #expect(Set(preview.unstaged) == [GitTransfer.Change(status: "M", path: "b.txt"), GitTransfer.Change(status: "D", path: "gone.txt"),
                                          GitTransfer.Change(status: "M", path: "tool.sh")])
        #expect(preview.untracked.contains("keep.txt") && preview.untracked.contains("skip.txt"))
        #expect(!preview.untracked.contains { $0.hasPrefix("build/") || $0.hasPrefix(".pre") || $0.hasPrefix("docs/.pre") })
        await #expect(throws: GitSnapshot.Failure.self) {
            _ = try await GitTransfer.capture(preview, untracked: ["docs/.pre/settings.json"])
        }
        #expect(preview.externalLinks == ["link-out"])
        #expect(preview.warnings.count == 2)
        let before = try await SnapshotTransfer.state(URL(fileURLWithPath: repo))
        let baseline = try await GitTransfer.capture(preview, untracked: ["keep.txt"], drafts: ["a.txt": Data("a-draft\n".utf8)])
        #expect(baseline.head?.value == preview.head?.value && baseline.branch == "main")

        let (owner, runtime) = try start()
        defer { owner.shutdown() }
        let workspace = Identity<Workspace>()
        let client = try await greet(runtime, workspace)
        let first = try await send(baseline, root: repo, project: "client app", over: client)
        let checkout = home + "/Pre Workspaces/client app"
        #expect(first.project == HostProject(path: checkout, created: true))

        // The host checkout: the client's branch at HEAD, clean, with only that branch and no remotes.
        #expect(try await git("symbolic-ref", "HEAD", in: checkout) == "refs/heads/main\n")
        #expect(try await git("rev-parse", "HEAD", in: checkout) == baseline.head!.value + "\n")
        #expect(try await git("status", "--porcelain", "-uall", in: checkout).isEmpty)
        #expect(try await git("for-each-ref", "--format=%(refname)", "refs/heads", "refs/tags", "refs/remotes", in: checkout) == "refs/heads/main\n")
        #expect(try await git("remote", in: checkout).isEmpty)
        #expect(try await git("log", "--format=%H %s", in: checkout) == clientLog)
        var info = stat()
        #expect(stat(checkout + "/.pre", &info) == 0 && info.st_mode & 0o777 == 0o700)
        #expect(stat(checkout + "/.pre/execution.json", &info) == 0 && info.st_mode & 0o777 == 0o600)
        let registry = try HostRegistry.load(home: home)
        #expect(registry.entry(for: workspace)?.path == checkout)

        // The worktree: same HEAD (detached), staged state, files, history and blame.
        let path = try await prepare(baseline, workspace: workspace, over: client)
        #expect(path.hasPrefix(home + "/Pre Workspaces/client app-worktrees/.pre/"))
        #expect(try await git("rev-parse", "--abbrev-ref", "HEAD", in: path) == "HEAD\n")
        #expect(try await git("rev-parse", "HEAD", in: path) == baseline.head!.value + "\n")
        #expect(try await git("diff", "--cached", "-M", in: path) == clientStaged)
        #expect(try await git("log", "--format=%H %s", in: path) == clientLog)
        #expect(try await git("blame", "--porcelain", "HEAD", "--", "a.txt", in: path) == clientBlame)
        #expect(try await statusLines(path) == ["MM b.txt", "R  old.txt -> new.txt", " D gone.txt", " M tool.sh", " M a.txt", "?? keep.txt"])
        #expect(read("a.txt", in: path) == "a-draft\n" && read("b.txt", in: path) == "b3\n")
        #expect(stat(path + "/tool.sh", &info) == 0 && info.st_mode & 0o111 == 0)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: path + "/link-out") == "../outside.txt")
        for absent in ["skip.txt", "build", ".pre", "docs/.pre", "gone.txt", "old.txt"] {
            #expect(!HostPaths.exists(path + "/" + absent), "\(absent) should not be in the worktree")
        }
        #expect(try await git("worktree", "list", "--porcelain", in: checkout).contains("locked Pre execution worktree"))
        #expect(try await git("for-each-ref", "--format=%(refname)", "refs/heads", in: checkout) == "refs/heads/main\n")

        // The client: HEAD, branches, index, remotes and upstream unchanged, draft unsaved, and
        // nothing private reached the remote.
        #expect(try await SnapshotTransfer.state(URL(fileURLWithPath: repo)) == before)
        #expect(try await git("status", "--porcelain=v2", "-z", "--branch", in: repo) == clientStatus)
        #expect(read("a.txt", in: repo) == "a2\n")
        #expect(try await git("for-each-ref", "--format=%(refname)", in: bare) == "refs/heads/main\n")

        // An unchanged repeat gives the same baseline and sends no objects; a one-file edit sends little.
        let again = try await GitTransfer.capture(try await GitTransfer.preview(workspace: URL(fileURLWithPath: repo), drafts: ["a.txt"]),
                                                  untracked: ["keep.txt"], drafts: ["a.txt": Data("a-draft\n".utf8)])
        #expect(again == baseline)
        #expect(try await send(again, root: repo, project: "client app", over: client).bytes == 0)
        try write("b4\n", "b.txt", in: repo)
        let edited = try await GitTransfer.capture(try await GitTransfer.preview(workspace: URL(fileURLWithPath: repo)))
        let small = try await send(edited, root: repo, project: "client app", over: client)
        #expect(small.bytes > 0 && small.bytes < 2048 && small.bytes * 4 < first.bytes, "sent \(small.bytes) of \(first.bytes)")
        #expect(small.project == HostProject(path: checkout, created: false))

        // A local worktree run with an unsaved ignored file leaves it out and still verifies.
        let record = try await RunWorktrees.prepare(IsolatedWorktreeRequest(mainCheckout: URL(fileURLWithPath: repo)), label: "build",
                                                    drafts: ["a.txt": Data("a-draft\n".utf8), "build/out.o": Data("unsaved\n".utf8)])
        #expect(read("a.txt", in: record.path) == "a-draft\n" && !HostPaths.exists(record.path + "/build"))
        #expect(record.inputs.drafts == ["a.txt"])
    }

    @Test func emptyHistoryNeedsNoVisibleCommit() async throws {
        defer { try? FileManager.default.removeItem(atPath: home) }
        let repo = try await repository("fresh", branch: "trunk")
        try write("x\n", "x.txt", in: repo)
        // Just initialized: nothing staged yet, only untracked files.
        let untouched = try await GitTransfer.preview(workspace: URL(fileURLWithPath: repo))
        #expect(untouched.staged.isEmpty && untouched.unstaged.isEmpty && untouched.untracked == ["x.txt"])
        try await git("add", "x.txt", in: repo)
        try write("y\n", "y.txt", in: repo)
        let preview = try await GitTransfer.preview(workspace: URL(fileURLWithPath: repo))
        #expect(preview.head == nil && preview.commits == 0 && preview.branch == "trunk")
        #expect(preview.staged == [GitTransfer.Change(status: "A", path: "x.txt")] && preview.untracked == ["y.txt"])
        #expect(preview.warnings.isEmpty && preview.problems.isEmpty)
        let baseline = try await GitTransfer.capture(preview, untracked: ["y.txt"])
        #expect(baseline.head == nil)
        #expect(await fails("rev-parse", "--verify", "-q", "HEAD", in: repo))

        let (owner, runtime) = try start()
        defer { owner.shutdown() }
        let workspace = Identity<Workspace>()
        let client = try await greet(runtime, workspace)
        let checkout = try await send(baseline, root: repo, project: "fresh", over: client).project.path
        // The host checkout waits, unborn, on the client's branch name.
        #expect(try await git("symbolic-ref", "HEAD", in: checkout) == "refs/heads/trunk\n")
        #expect(await fails("rev-parse", "--verify", "-q", "HEAD", in: checkout))
        #expect(try FileManager.default.contentsOfDirectory(atPath: checkout).sorted() == [".git", ".pre"])

        let path = try await prepare(baseline, workspace: workspace, over: client)
        #expect(await fails("rev-parse", "--verify", "-q", "HEAD", in: path))
        #expect(try await statusLines(path) == ["A  x.txt", "?? y.txt"])
        #expect(try await git("for-each-ref", "refs/heads", in: checkout).isEmpty)
    }

    @Test func incompleteOrCorruptTransfersAreRefusedAndRetrySucceeds() async throws {
        defer { try? FileManager.default.removeItem(atPath: home) }
        let repo = try await repository("retry")
        for index in 0..<40 { try write(String(repeating: "line \(index)\n", count: 200), "f\(index).txt", in: repo) }
        try await git("add", "-A", in: repo)
        try await git("commit", "-q", "-m", "one", in: repo)
        let baseline = try await GitTransfer.capture(try await GitTransfer.preview(workspace: URL(fileURLWithPath: repo)))
        let (owner, runtime) = try start()
        defer { owner.shutdown() }
        let workspace = Identity<Workspace>()
        let client = try await greet(runtime, workspace)
        let checkout = home + "/Pre Workspaces/retry"

        // Cut short (an interrupted upload), then a flipped byte: refused, and no checkout is left.
        await #expect(throws: GitSnapshot.Failure.self) {
            _ = try await send(baseline, root: repo, project: "retry", over: client) { $0.prefix($0.count / 2) }
        }
        await #expect(throws: GitSnapshot.Failure.self) {
            _ = try await send(baseline, root: repo, project: "retry", over: client) { data in
                var copy = data
                copy[copy.count - 30] ^= 0xFF
                return copy
            }
        }
        #expect(!HostPaths.exists(checkout))
        #expect(try HostRegistry.load(home: home).entry(for: workspace) == nil)
        // A claim that doesn't match the commits sent is refused.
        let wrong = GitBaseline(snapshot: baseline.snapshot, index: baseline.snapshot, head: baseline.head, branch: "main")
        await #expect(throws: GitSnapshot.Failure.self) { _ = try await send(wrong, root: repo, project: "retry", over: client) }

        let sent = try await send(baseline, root: repo, project: "retry", over: client)
        #expect(sent.project.path == checkout && sent.bytes > 0)
        _ = try await prepare(baseline, workspace: workspace, over: client)
        let uploads = try FileManager.default.contentsOfDirectory(atPath: home + "/.pre/server/transfers/" + workspace.value.uuidString)
        #expect(uploads.isEmpty)
    }

    @Test func hostCheckoutStaysTheHostsAndSurvivesRestart() async throws {
        defer { try? FileManager.default.removeItem(atPath: home) }
        let repo = try await repository("app")
        try write("one\n", "file.txt", in: repo)
        try await git("add", "-A", in: repo)
        try await git("commit", "-q", "-m", "one", in: repo)
        let workspace = Identity<Workspace>()
        var (owner, runtime) = try start()
        var client = try await greet(runtime, workspace)
        let baseline = try await GitTransfer.capture(try await GitTransfer.preview(workspace: URL(fileURLWithPath: repo)))
        let checkout = try await send(baseline, root: repo, project: "app", over: client).project.path

        // Someone works in the host checkout directly; a new baseline and run setup leave it alone.
        try write("host edit\n", "file.txt", in: checkout)
        try write("host notes\n", "notes.txt", in: checkout)
        try await git("switch", "-q", "-c", "host-topic", in: checkout)
        try write("client edit\n", "file.txt", in: repo)
        let edited = try await GitTransfer.capture(try await GitTransfer.preview(workspace: URL(fileURLWithPath: repo)))
        _ = try await send(edited, root: repo, project: "app", over: client)
        let path = try await prepare(edited, workspace: workspace, over: client)
        #expect(read("file.txt", in: path) == "client edit\n")
        #expect(read("file.txt", in: checkout) == "host edit\n" && read("notes.txt", in: checkout) == "host notes\n")
        #expect(try await git("symbolic-ref", "--short", "HEAD", in: checkout) == "host-topic\n")
        // Host metadata stays out of Git and out of the worktree.
        #expect(try await statusLines(checkout) == [" M file.txt", "?? notes.txt"])
        #expect(!HostPaths.exists(path + "/.pre"))

        // A new owner (a restart) finds the same checkout through the registry.
        owner.shutdown()
        (owner, runtime) = try start()
        defer { owner.shutdown() }
        client = try await greet(runtime, workspace)
        guard case .commits(let haves)? = try await client.call(.haves) else { Issue.record("haves"); return }
        #expect(haves.contains(edited.snapshot))
        let resent = try await send(edited, root: repo, project: "app", over: client)
        #expect(resent.bytes == 0 && resent.project == HostProject(path: checkout, created: false))

        // A replaced checkout is refused instead of silently making another.
        try FileManager.default.removeItem(atPath: checkout + "/.git")
        try await git("init", "-q", in: checkout)
        await #expect(throws: GitSnapshot.Failure.self) { _ = try await send(edited, root: repo, project: "app", over: client) }
    }

    @Test func unusedWorktreesAndBaselinesExpireButReviewedWorkStays() async throws {
        defer { try? FileManager.default.removeItem(atPath: home) }
        let repo = try await repository("expiry")
        try write("one\n", "file.txt", in: repo)
        try await git("add", "-A", in: repo)
        try await git("commit", "-q", "-m", "one", in: repo)
        let store = ProjectStore(home: home, uid: getuid())
        let workspace = Identity<Workspace>()
        func send(_ baseline: GitBaseline) async throws -> String {
            let bundle = try #require(try await GitTransfer.bundle(baseline, excluding: try await store.haves(workspace), root: URL(fileURLWithPath: repo)))
            let transfer = UUID()
            try store.append(bundle, to: transfer, in: workspace)
            return try await store.importSnapshot(transfer, baseline: baseline, size: bundle.count, name: "expiry",
                                                  in: workspace, keeping: []).path
        }
        let idle = try await GitTransfer.capture(try await GitTransfer.preview(workspace: URL(fileURLWithPath: repo)))
        let checkout = try await send(idle)
        let idlePath = try await store.prepare(Worktree(workspace: workspace, host: .init()), snapshot: idle.snapshot)
        try write("two\n", "file.txt", in: repo)
        let used = try await GitTransfer.capture(try await GitTransfer.preview(workspace: URL(fileURLWithPath: repo)))
        _ = try await send(used)
        let usedPath = try await store.prepare(Worktree(workspace: workspace, host: .init()), snapshot: used.snapshot)
        store.markStarted(usedPath)

        // Within a day nothing goes; after eight days the idle worktree and its baseline do.
        await store.expire(checkout: checkout, workspace: workspace, keeping: [], now: Date().addingTimeInterval(3600))
        #expect(HostPaths.exists(idlePath) && HostPaths.exists(usedPath))
        await store.expire(checkout: checkout, workspace: workspace, keeping: [], now: Date().addingTimeInterval(8 * 24 * 3600))
        #expect(!HostPaths.exists(idlePath) && !HostPaths.exists(idlePath + ".json"))
        #expect(HostPaths.exists(usedPath))
        let refs = try await git("for-each-ref", "--format=%(objectname)", "refs/pre/snapshots", in: checkout)
        #expect(refs == used.snapshot.value + "\n")
    }

    /// Opt-in live check (`PRE_LIVE_HOSTS=1`) from Mac to an SSH alias (`PRE_LIVE_ALIAS`, default `nuc`,
    /// Linux x86_64): cold, unchanged repeat (0 B), dirty host checkout surviving a new incremental
    /// transfer, and git log/blame/status verification on the Linux host, then cleanup.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PRE_LIVE_HOSTS"] == "1"), .timeLimit(.minutes(5)))
    func liveTransferToLinuxHost() async throws {
        defer { try? FileManager.default.removeItem(atPath: home) }
        let alias = ProcessInfo.processInfo.environment["PRE_LIVE_ALIAS"] ?? "nuc"
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let artifacts = try ServerArtifacts(folder: repoRoot.appending(path: "build/server"))
        let destination = SSHDestination(address: .alias(alias),
                                         knownHosts: .system(trusted: home + "/trusted_known_hosts"))

        let repo = try await repository("mac-to-linux")
        try write("a1\n", "a.txt", in: repo)
        try write("b1\n", "b.txt", in: repo)
        try write("old\n", "old.txt", in: repo)
        try write("gone\n", "gone.txt", in: repo)
        try write("build/\n", ".gitignore", in: repo)
        try FileManager.default.createSymbolicLink(atPath: repo + "/link-out", withDestinationPath: "../outside.txt")
        try await git("add", "-A", in: repo)
        try await git("commit", "-q", "-m", "one", in: repo)
        try write("a2\n", "a.txt", in: repo)
        try await git("commit", "-q", "-am", "two", in: repo)

        // Partial staging, rename, deletion, untracked, ignored, .pre, draft.
        try write("b2\n", "b.txt", in: repo)
        try await git("add", "b.txt", in: repo)
        try write("b3\n", "b.txt", in: repo)
        try await git("mv", "old.txt", "new.txt", in: repo)
        try FileManager.default.removeItem(atPath: repo + "/gone.txt")
        try write("keep\n", "keep.txt", in: repo)
        try write("skip\n", "skip.txt", in: repo)
        try write("obj\n", "build/out.o", in: repo)
        try write("{}\n", ".pre/settings.json", in: repo)

        let preview = try await GitTransfer.preview(workspace: URL(fileURLWithPath: repo), drafts: ["a.txt", "build/out.o"])
        let baseline = try await GitTransfer.capture(preview, untracked: ["keep.txt"], drafts: ["a.txt": Data("a-draft\n".utf8)])

        let workspace = Identity<Workspace>()
        let connection = try await HostConnection.open(destination, artifacts: artifacts, workspace: workspace)
        defer { connection.close() }

        let cold = try await connection.send(baseline, project: "mac-to-linux", root: URL(fileURLWithPath: repo))
        let checkout = cold.project.path
        func remote(_ cmd: String) async throws -> String {
            let out = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/ssh",
                                                                    arguments: destination.arguments(running: cmd)), timeout: 60)
            guard out.outcome.isSuccess else { throw GitSnapshot.Failure.git(out.stderrText) }
            return out.stdoutText
        }
        let cleanup = """
        rm -rf '\(checkout)' '\(checkout)-worktrees' && python3 -c "import json,os; p=os.path.expanduser('~/.pre/workspaces.json'); d=json.load(open(p)); d['projects']=[e for e in d.get('projects',[]) if e.get('path')!='\(checkout)']; json.dump(d,open(p,'w'),indent=2,sort_keys=True)"
        """
        do {
            #expect(cold.bytes > 0 && cold.project.created)
            let wt = try await connection.prepare(Worktree(workspace: workspace, host: .init()), baseline: baseline)

            // Verify status, log, blame, staged diff, draft, symlink, exclusions on Linux host.
            let wtStatus = Set(try await remote("git -C '\(wt)' status --porcelain=v1 -uall").split(separator: "\n").map(String.init))
            #expect(wtStatus == [" M a.txt", "MM b.txt", " D gone.txt", "R  old.txt -> new.txt", "?? keep.txt"])
            let wtLog = try await remote("git -C '\(wt)' log --format=%s").split(separator: "\n").map(String.init)
            #expect(wtLog == ["two", "one"])
            #expect(try await remote("git -C '\(wt)' blame --porcelain HEAD -- a.txt").contains("summary two"))
            #expect(try await remote("cat '\(wt)/a.txt'") == "a-draft\n")
            #expect(try await remote("readlink '\(wt)/link-out'").trimmingCharacters(in: .newlines) == "../outside.txt")
            #expect(try await remote("for p in skip.txt build .pre gone.txt old.txt; do [ -e '\(wt)/'\"$p\" ] && echo \"$p\"; done || true").isEmpty)

            // Unchanged repeat sends 0 bytes.
            let repeatSend = try await connection.send(baseline, project: "mac-to-linux", root: URL(fileURLWithPath: repo))
            #expect(repeatSend.bytes == 0 && !repeatSend.project.created)

            // Dirty host main checkout survives an incremental transfer & new worktree.
            _ = try await remote("printf 'host edit\\n' > '\(checkout)/a.txt' && git -C '\(checkout)' switch -q -c host-topic")
            try write("b4\n", "b.txt", in: repo)
            let edited = try await GitTransfer.capture(try await GitTransfer.preview(workspace: URL(fileURLWithPath: repo)))
            let inc = try await connection.send(edited, project: "mac-to-linux", root: URL(fileURLWithPath: repo))
            #expect(inc.bytes > 0 && inc.bytes < cold.bytes)
            let incWT = try await connection.prepare(Worktree(workspace: workspace, host: .init()), baseline: edited)
            #expect(try await remote("cat '\(incWT)/b.txt'") == "b4\n")
            #expect(try await remote("cat '\(checkout)/a.txt'") == "host edit\n")
            #expect(try await remote("git -C '\(checkout)' symbolic-ref --short HEAD").trimmingCharacters(in: .newlines) == "host-topic")
            print("[TRANSFER] Mac -> \(alias): cold \(cold.bytes) B, repeat \(repeatSend.bytes) B, incremental \(inc.bytes) B")
            _ = try? await remote(cleanup)
        } catch {
            _ = try? await remote(cleanup)
            throw error
        }
    }
}
