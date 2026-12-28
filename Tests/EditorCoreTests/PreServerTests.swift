import Darwin
import Foundation
import PreExecution
@testable import PreServer
import Testing

/// Runtime-directory safety and owner authorization, against real directories and sockets.
@MainActor
@Suite(.serialized) struct PreServerTests {
    private func scratch() throws -> String {
        // Resolve /var → /private/var so ownership checks see the real directory.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ps-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url.resolvingSymlinksInPath().path
    }

    @Test func cloneRechecksCheckout() throws {
        let fm = FileManager.default
        let scratchPath = try scratch()
        let canonical = try #require(realpath(scratchPath, nil))
        defer { free(canonical) }
        let home = String(cString: canonical)
        defer { try? fm.removeItem(atPath: home) }
        let root = home + "/custom root"
        let git = root + "/.git"
        for path in [home + "/.pre", git + "/objects", git + "/refs"] {
            try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        try "ref: refs/heads/topic\n".write(toFile: git + "/HEAD", atomically: true, encoding: .utf8)
        let store = HostClone()
        let source = try store.preview(root)
        try fm.createSymbolicLink(atPath: home + "/alias", withDestinationPath: root)
        #expect(throws: ServerFailure.self) { try store.preview(home + "/alias") }
        chmod(git, 0)
        #expect(throws: ServerFailure.self) { try store.export(source) }
        chmod(git, 0o700)
    }

    @Test func runtimeDirectoryChecks() throws {
        let home = try scratch()
        defer { try? FileManager.default.removeItem(atPath: home) }

        let runtime = try RuntimeDirectory.prepare(home: home)
        #expect(runtime.path == home + "/.pre/server/runtime")
        var info = stat()
        #expect(stat(runtime.path, &info) == 0 && info.st_mode & 0o777 == 0o700)

        // Loosened permissions are refused, not repaired.
        chmod(runtime.path, 0o750)
        #expect(throws: RuntimeDirectoryError.self) { try RuntimeDirectory.prepare(home: home) }
        chmod(runtime.path, 0o700)

        // Another account's directory (simulated by expecting a different uid).
        #expect(throws: RuntimeDirectoryError.self) { try RuntimeDirectory.prepare(home: home, uid: getuid() + 1) }

        // A symlink planted at any level is not followed.
        let elsewhere = try scratch()
        defer { try? FileManager.default.removeItem(atPath: elsewhere) }
        try FileManager.default.removeItem(atPath: home + "/.pre/server")
        try FileManager.default.createSymbolicLink(atPath: home + "/.pre/server", withDestinationPath: elsewhere)
        #expect(throws: RuntimeDirectoryError.unsafe(home + "/.pre/server", reason: "not a real directory")) {
            try RuntimeDirectory.prepare(home: home)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere).isEmpty)
    }

    @Test func longHomeUsesShortPrivateDirectory() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let home = root + "/" + String(repeating: "h", count: 90)
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: false)
        let base = try scratch()
        defer { try? FileManager.default.removeItem(atPath: base) }

        let runtime = try RuntimeDirectory.prepare(home: home, fallbackBase: base)
        #expect(runtime.path.hasPrefix(base + "/pre-\(getuid())-"))
        #expect(runtime.socketPath.utf8.count <= RuntimeDirectory.maxSocketPathLength)
        #expect(try RuntimeDirectory.prepare(home: home, fallbackBase: base) == runtime)
        // The default macOS base is the account's private temporary directory.
        let defaultRuntime = try RuntimeDirectory.prepare(home: home)
        defer { try? FileManager.default.removeItem(atPath: defaultRuntime.path) }
        #expect(!defaultRuntime.path.hasPrefix(home))

        // The owner binds and serves there.
        let owner = try #require(try ServerOwner.start(runtime: runtime, home: home))
        defer { owner.shutdown() }
        #expect(try ServerOwner.start(runtime: runtime, home: home) == nil)
        let client = try Client(runtime)
        let hello = try await client.call(.hello(protocolVersion: ServerProtocol.version, workspace: .init()))
        #expect(hello == .hello(info: owner.info))
    }

    @Test func remotePlanSocketScope() async throws {
        let home = try scratch()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)
        let owner = try #require(try ServerOwner.start(runtime: runtime, home: home))
        defer { owner.shutdown() }
        let client = try Client(runtime), helper = try Client(runtime), other = try Client(runtime)
        defer { helper.close(); other.close() }
        let hello = ServerRequest.Operation.hello(protocolVersion: ServerProtocol.version, workspace: .init())
        _ = try await client.call(hello)
        _ = try await other.call(hello)
        let token = UUID()
        let request = ServerRequest.Operation.planRequest(token: token, line: "request")
        #expect(try await helper.call(request) == .planResult(data: nil))
        #expect(try await client.call(.planAccess(token: token, enabled: true)) == .ok)
        // The chat's window reconnecting takes its token over; nobody else can end it.
        #expect(try await other.call(.planAccess(token: token, enabled: true)) == .ok)
        #expect(try await client.call(.planAccess(token: token, enabled: true)) == .ok)
        async let result = helper.call(request)
        let message = await client.receivePlanCall()
        guard case .planCall(token, let ticket, "request") = message else {
            Issue.record("Missing forwarded call")
            return
        }
        let data = Data("reply".utf8)
        #expect(try await other.call(.planAnswer(ticket: ticket, data: data)) == .unknown)
        #expect(try await client.call(.planAnswer(ticket: ticket, data: data)) == .ok)
        let received = try await result
        #expect(received == .planResult(data: data))
        client.close()
        #expect(try await helper.call(request) == .planResult(data: nil))
        // Pre reopened and granted the saved token again: the same helper gets answers.
        #expect(try await other.call(.planAccess(token: token, enabled: true)) == .ok)
        async let resumed = helper.call(request)
        guard case .planCall(token, let next, "request") = await other.receivePlanCall() else {
            Issue.record("Missing forwarded call after reopening")
            return
        }
        #expect(try await other.call(.planAnswer(ticket: next, data: data)) == .ok)
        #expect(try await resumed == .planResult(data: data))
    }

    @Test func rejectsOtherAccountsAndForeignRuns() async throws {
        let home = try scratch()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)

        // Expecting another uid, the owner drops this test's connection before replying.
        let strict = try #require(try ServerOwner.start(runtime: runtime, home: home, expectedUID: getuid() + 1))
        let refused = try Client(runtime)
        #expect(try await refused.call(.hello(protocolVersion: ServerProtocol.version, workspace: .init())) == nil)
        strict.shutdown()

        let owner = try #require(try ServerOwner.start(runtime: runtime, home: home))
        defer { owner.shutdown() }
        let mine = Identity<Workspace>(), theirs = Identity<Workspace>()

        let first = try Client(runtime)
        #expect(try await first.call(.runs) == .failure(reason: .helloRequired))
        _ = try await first.call(.hello(protocolVersion: ServerProtocol.version, workspace: mine))
        let tree = try await prepared(first, workspace: mine, scratch: home)
        #expect(try await first.call(.start(worktree: Worktree(workspace: theirs, host: .init()), task: RemoteTaskSpec(argv: ["/bin/echo"])))
                == .failure(reason: .wrongWorkspace))
        let key = UUID()
        guard case .run(let started)? = try await first.call(.start(worktree: tree, task: RemoteTaskSpec(argv: ["/bin/sleep", "5"])), operationID: key) else {
            Issue.record("start failed"); return
        }
        let id = started.run.id
        first.close()

        // Another workspace sees nothing and cannot address the run.
        let other = try Client(runtime)
        _ = try await other.call(.hello(protocolVersion: ServerProtocol.version, workspace: theirs))
        #expect(try await other.call(.runs) == .runs(list: []))
        #expect(try await other.call(.lookup(operation: key)) == .unknown)
        #expect(try await other.call(.stop(run: id)) == .failure(reason: .unknownRun(run: id)))
        #expect(try await other.call(.attach(run: id)) == .failure(reason: .unknownRun(run: id)))

        // The run outlived the first connection and is still running for its own workspace.
        let again = try Client(runtime)
        _ = try await again.call(.hello(protocolVersion: ServerProtocol.version, workspace: mine))
        #expect(try await again.call(.runs) == .runs(list: [started]))
        #expect(try await again.call(.stop(run: id)) == .ok)
    }
}

extension PreServerTests {
    @Test func attachmentsShareARunAndSlowReadersAreDropped() async throws {
        let home = try scratch()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)
        let owner = try #require(try ServerOwner.start(runtime: runtime, home: home))
        defer { owner.shutdown() }
        let workspace = Identity<Workspace>()
        func client() async throws -> Client {
            let client = try Client(runtime)
            _ = try await client.call(.hello(protocolVersion: ServerProtocol.version, workspace: workspace))
            return client
        }

        // Two attachments both stream; closing one leaves the other with completion.
        let a = try await client(), b = try await client()
        let tree = try await prepared(a, workspace: workspace, scratch: home)
        guard case .run(let started)? = try await a.call(.start(worktree: tree, task: RemoteTaskSpec(argv: ["/bin/sh", "-c", "sleep 0.5; echo end"]))) else {
            Issue.record("start failed"); return
        }
        let id = started.run.id
        _ = try await a.call(.attach(run: id))
        _ = try await b.call(.attach(run: id))
        #expect(try await b.call(.attach(run: id)) == .failure(reason: .alreadyAttached(run: id)))
        b.close()
        #expect(await a.readUntilFinished(id) == [.output(.stdout, Data("end\n".utf8)), .finished(.exited(0))])

        // A client that never reads is cut off once its queue passes the limit.
        let slow = try await client()
        guard case .run(let loud)? = try await slow.call(.start(worktree: tree, task: RemoteTaskSpec(argv: ["/bin/sh", "-c", "sleep 0.2; head -c 30000000 /dev/zero"]))) else {
            Issue.record("start failed"); return
        }
        _ = try await slow.call(.attach(run: loud.run.id))
        try await Task.sleep(for: .seconds(2))
        #expect(await slow.drainsToEnd())

        // The stream exceeded retention. Completion and the captured result still exist.
        let recovered = try await client()
        defer { recovered.close() }
        guard case .run(let state)? = try await recovered.call(.attach(run: loud.run.id)) else {
            Issue.record("missing snapshot"); return
        }
        #expect(state.gap && state.outcome == .exited(0))
        guard case .ready = state.capture else { Issue.record("result lost with output"); return }
    }
}

extension PreServerTests {
    @discardableResult
    private func git(_ args: String..., in folder: String) async throws -> String {
        let output = await ProcessRunner.shared.run(ProcessRequest(
            executable: "/usr/bin/git", arguments: Array(args), workingDirectory: URL(fileURLWithPath: folder),
            environmentAdditions: ["GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "T",
                                   "GIT_COMMITTER_EMAIL": "t@t"]))
        guard output.outcome.isSuccess else { throw ServerFailure.git(message: output.stderrText) }
        return output.stdoutText
    }

    /// A one-commit repository in `scratch`, sent as a baseline (as project `name`) and rebuilt
    /// in the synced folder. Returns the worktree and its path on the host.
    @discardableResult
    private func prepared(_ client: Client, workspace: Identity<Workspace>, scratch: String,
                          name: String = "src") async throws -> Worktree {
        try await preparedAt(client, workspace: workspace, scratch: scratch, name: name).0
    }

    private func preparedAt(_ client: Client, workspace: Identity<Workspace>, scratch: String,
                            name: String = "src") async throws -> (Worktree, String) {
        let repo = scratch + "/src-" + UUID().uuidString.prefix(6)
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: false)
        try await git("init", "--quiet", "--initial-branch=main", in: repo)
        try Data("one\n".utf8).write(to: URL(fileURLWithPath: repo + "/file.txt"))
        try await git("add", "file.txt", in: repo)
        try await git("commit", "--quiet", "-m", "one", in: repo)
        let runner = GitProcess.runner(home: scratch)
        let head = try CommitID(try await git("rev-parse", "HEAD", in: repo))
        let baseline = try await GitBaselines.commit(
            index: try await GitBaselines.indexTree(at: repo, head: head, git: runner),
            working: try await GitBaselines.workingTree(at: repo, head: head, untracked: .none, git: runner),
            head: head, branch: "main", in: repo, git: runner)
        try await git("update-ref", GitBaseline.snapshotRef(baseline.snapshot), baseline.snapshot.value, in: repo)
        try await git("bundle", "create", "--quiet", "b.bundle", GitBaseline.snapshotRef(baseline.snapshot), in: repo)
        let bundle = try Data(contentsOf: URL(fileURLWithPath: repo + "/b.bundle"))
        let transfer = UUID()
        #expect(try await client.call(.upload(transfer: transfer, chunk: bundle)) == .ok)
        let imported = try await client.call(.importSnapshot(transfer: transfer, baseline: baseline, size: bundle.count, folder: "~/synced/" + name))
        guard case .project? = imported else { throw ServerFailure.git(message: "import failed: \(String(describing: imported))") }
        guard case .syncedFolder(let folder?)? = try await client.call(.syncFolder(host: .init(), snapshot: baseline.snapshot, branch: baseline.branch, replacing: .init())) else {
            throw ServerFailure.git(message: "sync failed")
        }
        return (folder.worktree, folder.path)
    }

    /// Runs start only in a folder the owner made, and leave a result the
    /// host captures even with nobody attached.
    @Test func checkoutsShareRunsAndCaptureResultsWhileDetached() async throws {
        let home = try scratch()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)
        let owner = try #require(try ServerOwner.start(runtime: runtime, home: home))
        defer { owner.shutdown() }
        let workspace = Identity<Workspace>()
        let first = try Client(runtime)
        _ = try await first.call(.hello(protocolVersion: ServerProtocol.version, workspace: workspace))

        #expect(try await first.call(.start(worktree: Worktree(workspace: workspace, host: .init()), task: RemoteTaskSpec(argv: ["/bin/pwd"])))
                == .failure(reason: .notPrepared))
        let fake = CommitID.zero("a")
        #expect(try await first.call(.importSnapshot(transfer: UUID(), baseline: GitBaseline(snapshot: fake, index: fake, head: nil, branch: nil),
                                                     size: 0, folder: "~/synced/src"))
                == .failure(reason: .invalidRequest(message: "unknown transfer")))
        #expect(!FileManager.default.fileExists(atPath: home + "/synced"))
        let (tree, checkout) = try await preparedAt(first, workspace: workspace, scratch: home)
        // The store resolves the home (/var → /private/var) before making the checkout.
        let resolved = try #require(realpath(home, nil))
        let canonicalHome = String(cString: resolved)
        free(resolved)
        #expect(checkout == canonicalHome + "/synced/src")
        guard case .run(let started)? = try await first.call(.start(worktree: tree, task: RemoteTaskSpec(argv: [
            "/bin/sh", "-c", "pwd; sleep 0.5; echo two >> file.txt; echo new > added.txt"]))) else {
            Issue.record("start failed"); return
        }
        let key = UUID()
        let command = ServerRequest.Operation.start(worktree: tree, task: RemoteTaskSpec(argv: ["/bin/echo", "second"]))
        guard case .run(let second)? = try await first.call(command, operationID: key) else {
            Issue.record("second run failed"); return
        }
        #expect(try await first.call(command, operationID: key) == .unknown)
        #expect(try await first.call(.lookup(operation: key), owner: UUID()) == .unknown)
        first.close()
        try await Task.sleep(for: .seconds(1.5))

        // A finished run nobody has seen keeps the owner from retiring.
        let probe = try Client(runtime)
        guard case .status(let held)? = try await probe.call(.retire) else { Issue.record("retired with an unseen outcome"); return }
        #expect(held.unfetchedResults == 2 && held.activeRuns == 0 && held.sessions == 0)

        let again = try Client(runtime)
        _ = try await again.call(.hello(protocolVersion: ServerProtocol.version, workspace: workspace))
        #expect(try await again.call(.lookup(operation: key)) == .run(info: second))
        guard case .run(let state)? = try await again.call(.attach(run: second.run.id, after: 1)) else {
            Issue.record("second run missing"); return
        }
        #expect(state.cursor == 2 && !state.gap)
        #expect(await again.readUntilFinished(second.run.id) == [.finished(.exited(0))])
        _ = try await again.call(.stop(run: second.run.id))
        guard case .run(let ended)? = try await again.call(.attach(run: started.run.id)) else { Issue.record("first run missing"); return }
        let replay = await again.readUntilFinished(started.run.id)
        // `pwd` may spell the folder /var/… rather than /private/var/….
        guard case .output(.stdout, let printed)? = replay.first else { Issue.record("no output"); return }
        #expect(String(decoding: printed, as: UTF8.self).hasSuffix("/synced/src\n"))
        guard case .ready(let result) = ended.capture, let snapshot = ended.startSnapshot else { Issue.record("no result"); return }
        #expect(try await again.call(.stop(run: started.run.id)) == .ok)
        let repo = canonicalHome + "/.pre/projects/\(workspace.value.uuidString.lowercased())/repository"
        #expect(try await git("rev-parse", result.value + "^", in: repo).hasPrefix(snapshot.value))
        #expect(try await git("diff", "--name-status", snapshot.value, result.value, in: repo)
                == "A\tadded.txt\nM\tfile.txt\n")
        // Capturing the result left the worktree's own index alone.
        #expect(try await git("status", "--porcelain", in: checkout) == " M file.txt\n?? added.txt\n")
        guard case .status(let seen)? = try await probe.call(.status) else { Issue.record("no status"); return }
        #expect(seen.unfetchedResults == 0)
    }
}

extension PreServerTests {
    /// The bootstrap subset: status before hello, retire only when idle, and activation that
    /// uses a matching owner and never disturbs a busy or silent one.
    @Test func statusRetireAndActivation() async throws {
        let home = try scratch()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)
        let owner = try #require(try ServerOwner.start(runtime: runtime, home: home, release: "rel-a"))
        defer { owner.shutdown() }
        var retired = false
        owner.onRetire = { retired = true }

        let asking = try Client(runtime)
        guard case .status(let idle)? = try await asking.call(.status) else { Issue.record("no status"); return }
        #expect(idle.release == "rel-a" && !idle.isBusy && idle.pid == getpid())

        // A matching release is used as is; the socket comes back ready for hello.
        let ready = await Task.detached {
            ServerActivation.activate(runtime: runtime, release: "rel-a", executable: "/usr/bin/false", timeout: 3)
        }.value
        #expect(ready.0 == .ready(owner: OwnerStatus(release: "rel-a", version: ServerProtocol.serverVersion,
                                                     protocolVersion: ServerProtocol.version, pid: getpid(),
                                                     activeRuns: 0, sessions: 1, pendingWork: 0, unfetchedResults: 0)))
        let session = try #require(ready.1)

        // Another release while a session is open: used as is when the protocol matches.
        let adopted = await Task.detached {
            ServerActivation.activate(runtime: runtime, release: "rel-b", executable: "/usr/bin/false", timeout: 3)
        }.value
        guard case .ready(let kept) = adopted.0, let shared = adopted.1 else { Issue.record("expected ready, got \(adopted.0)"); return }
        #expect(kept.release == "rel-a" && !retired)
        close(shared)
        for _ in 0..<100 {
            guard case .status(let current)? = try await asking.call(.status), current.sessions == 2 else { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        // Another protocol version: left alone.
        let busy = await Task.detached {
            ServerActivation.activate(runtime: runtime, release: "rel-b", executable: "/usr/bin/false",
                                      protocolVersion: ServerProtocol.version + 1, timeout: 3)
        }.value
        guard case .busy(let running, "rel-b") = busy.0 else { Issue.record("expected busy, got \(busy.0)"); return }
        #expect(running.release == "rel-a" && running.sessions == 2 && busy.1 == nil)
        // The busy probe closed its socket. Wait for the owner to process EOF on that
        // connection before checking retirement through another socket.
        for _ in 0..<100 {
            guard case .status(let current)? = try await asking.call(.status), current.sessions == 2 else { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .status(let stillBusy)? = try await asking.call(.retire) else { Issue.record("retire not refused"); return }
        #expect(stillBusy.sessions == 1 && !retired)
        #expect(try await asking.call(.hello(protocolVersion: ServerProtocol.version, workspace: .init())) != nil)
        #expect(try await asking.call(.status) == .failure(reason: .alreadyGreeted))

        // Idle: the owner retires, releasing socket and lock. Activation then starts its own
        // release; `/usr/bin/false` never listens, which it reports instead of hanging.
        asking.close()
        close(session)
        try await Task.sleep(for: .milliseconds(200))
        let upgrade = await Task.detached {
            ServerActivation.activate(runtime: runtime, release: "rel-b", executable: "/usr/bin/false", timeout: 2)
        }.value
        #expect(retired)
        #expect(upgrade.0 == .uncertain(reason: "the new server did not start listening"))
        let next = try #require(try ServerOwner.start(runtime: runtime, home: home, release: "rel-b"))
        defer { next.shutdown() }
        let restarted = try Client(runtime)
        defer { restarted.close() }
        _ = try await restarted.call(.hello(protocolVersion: ServerProtocol.version, workspace: .init()))
        #expect(try await restarted.call(.ping, owner: owner.info.instance) == .unknown)
        #expect(try await restarted.call(.ping) == .ok)
    }

    /// One regular file at a time, never before `hello`, which is all an agent's plan connection has.
    @Test func readFileTakesRegularFilesUpToTheLimit() async throws {
        let home = try scratch()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)
        let owner = try #require(try ServerOwner.start(runtime: runtime, home: home))
        defer { owner.shutdown() }
        let limit = ServerProtocol.maxFileRead
        try Data(repeating: 65, count: limit).write(to: URL(fileURLWithPath: home + "/full.txt"))
        try Data(repeating: 65, count: limit + 1).write(to: URL(fileURLWithPath: home + "/over.txt"))
        try #require(mkfifo(home + "/pipe", 0o600) == 0)
        let client = try Client(runtime)
        #expect(try await client.call(.readFile(path: "~/full.txt")) == .failure(reason: .helloRequired))
        _ = try await client.call(.hello(protocolVersion: ServerProtocol.version, workspace: .init()))
        func read(_ path: String, from offset: Int64 = 0) async throws -> (data: Data, isTruncated: Bool, stamp: HostFileStamp)? {
            guard case .file(let data, let isTruncated, let stamp)? = try await client.call(.readFile(path: path, offset: offset)) else { return nil }
            return (data, isTruncated, stamp)
        }
        let full = try #require(try await read("~/full.txt")), over = try #require(try await read(home + "/over.txt"))
        #expect(full.data == Data(repeating: 65, count: limit) && !full.isTruncated && full.stamp.size == Int64(limit))
        #expect(over.data == full.data && over.isTruncated)
        let rest = try #require(try await read("~/over.txt", from: Int64(limit)))
        #expect(rest.data == Data([65]) && !rest.isTruncated && rest.stamp == over.stamp)
        try Data(repeating: 66, count: limit + 1).write(to: URL(fileURLWithPath: home + "/over.txt"))
        #expect(try await read("~/over.txt", from: Int64(limit))?.stamp != over.stamp)
        for (path, problem) in [(home, "is a folder"), ("~/pipe", "isn’t a regular file"), ("~/none", "no file"), ("/dev/zero", "isn’t a regular file"),
                                ("a.txt", "no synced copy")] {
            guard case .failure(.invalidRequest(let message))? = try await client.call(.readFile(path: path)) else {
                Issue.record("\(path) was read"); continue
            }
            #expect(message.contains(problem), "\(message)")
        }
    }

    /// Leftover jobs of an owner with another protocol version end only as confirmed, not when
    /// the work has changed since. Connected clients don't prevent it; they're disconnected.
    @Test func stopAllEndsOnlyConfirmedWork() async throws {
        let home = try scratch()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)
        let owner = try #require(try ServerOwner.start(runtime: runtime, home: home, release: "rel-a"))
        defer { owner.shutdown() }
        var retired = false
        owner.onRetire = { retired = true }
        // Two workspaces, as from two devices.
        var clients: [Client] = []
        for _ in 0..<2 {
            let client = try Client(runtime)
            _ = try await client.call(.hello(protocolVersion: ServerProtocol.version, workspace: .init()))
            guard case .run? = try await client.call(.startDirectoryTerminal(directory: home, columns: 80, rows: 24)) else {
                Issue.record("no terminal"); return
            }
            clients.append(client)
        }
        func activate(stopping: OwnerStatus?) async -> ActivationReport {
            await Task.detached {
                ServerActivation.activate(runtime: runtime, release: "rel-b", executable: "/usr/bin/false",
                                          protocolVersion: ServerProtocol.version + 1, stopping: stopping, timeout: 2).0
            }.value
        }
        func confirmed(runs: Int) -> OwnerStatus {
            OwnerStatus(release: "rel-a", version: ServerProtocol.serverVersion, protocolVersion: ServerProtocol.version,
                        pid: getpid(), activeRuns: runs, sessions: 0, pendingWork: 0, unfetchedResults: 0)
        }
        // An idle chat's MCP helper: connected, never greets.
        let helper = try Client(runtime)
        guard case .status? = try await helper.call(.status) else { Issue.record("no status"); return }
        guard case .busy(let changed, _) = await activate(stopping: confirmed(runs: 1)) else { Issue.record("expected busy"); return }
        #expect(changed.activeRuns == 2 && changed.sessions == 3 && changed.canStopAll)
        // A task still being captured isn't counted as running or unread, so nothing may stop yet.
        #expect(!OwnerStatus(release: "rel-a", version: "", protocolVersion: 0, pid: 1, activeRuns: 1,
                             sessions: 0, pendingWork: 1, unfetchedResults: 0).canStopAll)
        // Only connections left, no jobs: still stoppable.
        #expect(OwnerStatus(release: "rel-a", version: "", protocolVersion: 0, pid: 1, activeRuns: 0,
                            sessions: 1, pendingWork: 0, unfetchedResults: 0).canStopAll)
        guard case .busy(let untouched, _) = await activate(stopping: nil) else { Issue.record("expected busy"); return }
        #expect(untouched.activeRuns == 2 && untouched.sessions == 3 && !retired)

        #expect(await activate(stopping: changed) == .uncertain(reason: "the new server did not start listening"))
        #expect(retired)
        withExtendedLifetime((clients, helper)) {}
    }

    /// An upload between two chunks counts as pending work, so Stop Everything waits for it. An
    /// abandoned one doesn't hold it back for good.
    @Test func unfinishedUploadsPreventStopAll() async throws {
        let home = try scratch()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)
        let owner = try #require(try ServerOwner.start(runtime: runtime, home: home, release: "rel-a",
                                                       sessionTimeout: .seconds(1)))
        defer { owner.shutdown() }
        let client = try Client(runtime)
        _ = try await client.call(.hello(protocolVersion: ServerProtocol.version, workspace: .init()))
        #expect(owner.status(asking: nil).canStopAll)
        #expect(try await client.call(.upload(transfer: UUID(), chunk: Data("part".utf8))) == .ok)
        let uploading = owner.status(asking: nil)
        #expect(uploading.pendingWork == 1 && !uploading.canStopAll)
        let asking = try Client(runtime)
        guard case .status(let refused)? = try await asking.call(.stopAll(confirmed: uploading)) else {
            Issue.record("stop not refused"); return
        }
        #expect(refused.pendingWork == 1)

        try await Task.sleep(for: .milliseconds(1200))
        #expect(try await client.call(.ping) == .ok)
        let abandoned = owner.status(asking: nil)
        #expect(abandoned.pendingWork == 0 && abandoned.canStopAll)
    }

    /// A greeted session that stops pinging no longer holds back an upgrade; pinging again
    /// counts it again. Ungreeted connections (MCP helpers) always count.
    @Test func silentSessionsStopCountingAsBusy() async throws {
        let home = try scratch()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)
        let owner = try #require(try ServerOwner.start(runtime: runtime, home: home, release: "rel-a",
                                                       sessionTimeout: .milliseconds(300)))
        defer { owner.shutdown() }

        let session = try Client(runtime)
        #expect(try await session.call(.hello(protocolVersion: ServerProtocol.version, workspace: .init())) != nil)
        let helper = try Client(runtime)
        let asking = try Client(runtime)
        guard case .status(let fresh)? = try await asking.call(.status) else { Issue.record("no status"); return }
        #expect(fresh.sessions == 2)

        try await Task.sleep(for: .milliseconds(500))
        let silent = try Client(runtime)
        guard case .status(let later)? = try await silent.call(.status) else { Issue.record("no status"); return }
        #expect(later.sessions == 2)  // `helper` and `asking`; the silent session no longer counts

        #expect(try await session.call(.ping) == .ok)
        let again = try Client(runtime)
        guard case .status(let pinged)? = try await again.call(.status) else { Issue.record("no status"); return }
        #expect(pinged.sessions == 4)
        _ = helper
    }

    /// An owner that accepts but never answers is reported, not replaced.
    @Test func silentOwnerIsUncertain() async throws {
        let home = try scratch()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)
        let listener = try UnixSocket.listening(at: runtime.socketPath)
        defer { close(listener); unlink(runtime.socketPath) }
        let report = await Task.detached {
            ServerActivation.activate(runtime: runtime, release: "rel-b", executable: "/usr/bin/false", timeout: 1)
        }.value
        #expect(report.0 == .uncertain(reason: "the running server did not report its release"))
        var info = stat()
        #expect(lstat(runtime.socketPath, &info) == 0)
    }

    @Test func hostAgentProfilesRoundTripOverSocket() async throws {
        let home = try scratch()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)
        let owner = try #require(try ServerOwner.start(runtime: runtime, home: home))
        defer { owner.shutdown() }

        let client = try Client(runtime)
        defer { client.close() }
        #expect(try await client.call(.hello(protocolVersion: ServerProtocol.version, workspace: .init())) != nil)

        // Initially empty.
        #expect(try await client.call(.agentProfiles) == .agentProfiles(list: []))

        // Save two trusted host profiles and read them back.
        let work = HostAgentProfile(name: "Work", claudeConfigDir: "~/.claude-work", codexHome: "~/.codex-work")
        let personal = HostAgentProfile(name: "Personal", claudeConfigDir: "~/.claude-personal", antigravityDir: "~/.gemini-personal")
        #expect(try await client.call(.saveAgentProfiles(profiles: [work, personal], replacing: [])) == .agentProfiles(list: [work, personal]))
        #expect(try await client.call(.agentProfiles) == .agentProfiles(list: [work, personal]))

        // File is stored privately (0600) under ~/.pre/agent-profiles.json.
        var info = stat()
        let path = HostAgentProfiles.url(home: home).path
        #expect(lstat(path, &info) == 0 && info.st_mode & 0o777 == 0o600)

        // Duplicate profile names are refused.
        if case .failure(.invalidRequest)? = try await client.call(.saveAgentProfiles(profiles: [work, work], replacing: [work, personal])) {
            // expected
        } else {
            Issue.record("Expected duplicate host profile name to be rejected")
        }

        // A save based on a stale list is refused and leaves the stored profiles alone.
        #expect(try await client.call(.saveAgentProfiles(profiles: [work], replacing: [work]))
            == .failure(reason: .agentProfilesChanged))
        #expect(try await client.call(.agentProfiles) == .agentProfiles(list: [work, personal]))
    }
}

/// Blocking line client on a background thread, with a receive timeout so a dropped
/// connection reads as `nil` instead of hanging.
final class Client: @unchecked Sendable {
    private let fd: Int32
    private var buffer = Data()
    private var nextID = 0
    /// Event lines that arrived while waiting for a reply (attach replays before replying).
    private var early: [Data] = []

    init(_ runtime: RuntimeDirectory) throws {
        fd = try UnixSocket.connected(to: runtime.socketPath)
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    func close() { Darwin.close(fd) }

    func receivePlanCall() async -> ServerMessage? {
        await Task.detached { [self] in
            while true {
                if let line = LineCodec.takeLines(&buffer).first {
                    return try? JSONDecoder().decode(ServerMessage.self, from: line)
                }
                var chunk = [UInt8](repeating: 0, count: 4096)
                let count = read(fd, &chunk, chunk.count)
                guard count > 0 else { return nil }
                buffer.append(contentsOf: chunk.prefix(count))
            }
        }.value
    }

    /// Live events for `run` up to its completion, or what arrived before the connection ended.
    func readUntilFinished(_ run: ProcessRunID) async -> [ExecutionEvent] {
        await Task.detached { [self] in
            var events: [ExecutionEvent] = []
            var lines = early
            early = []
            while true {
                lines += LineCodec.takeLines(&buffer)
                defer { lines = [] }
                for data in lines {
                    guard case .event(run, _, let event)? = try? JSONDecoder().decode(ServerMessage.self, from: data) else { continue }
                    events.append(event)
                    if case .finished = event { return events }
                }
                var chunk = [UInt8](repeating: 0, count: 4096)
                let count = read(fd, &chunk, chunk.count)
                guard count > 0 else { return events }
                buffer.append(contentsOf: chunk[0..<count])
            }
        }.value
    }

    /// True when the owner closed the connection (end of stream), false on a read timeout.
    func drainsToEnd() async -> Bool {
        await Task.detached { [self] in
            var chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = read(fd, &chunk, chunk.count)
                if count == 0 { return true }
                if count < 0 { return errno == ECONNRESET }
            }
        }.value
    }

    private var instance: UUID?
    func call(_ op: ServerRequest.Operation, operationID: UUID = UUID(), owner: UUID? = nil) async throws -> ServerMessage.Reply? {
        nextID += 1
        let id = nextID
        let line = try LineCodec.encode(ServerRequest(id: id, op: op, operationID: operationID, instance: owner ?? instance))
        return await Task.detached { [self] in
            guard UnixSocket.writeAll(fd, line) else { return nil }
            while true {
                for data in LineCodec.takeLines(&buffer) {
                    if case .reply(id, let reply)? = try? JSONDecoder().decode(ServerMessage.self, from: data) {
                        if case .hello(let info) = reply { instance = info.instance }
                        return reply
                    }
                    early.append(data)
                }
                var chunk = [UInt8](repeating: 0, count: 4096)
                let count = read(fd, &chunk, chunk.count)
                guard count > 0 else { return nil }
                buffer.append(contentsOf: chunk[0..<count])
            }
        }.value
    }
}
