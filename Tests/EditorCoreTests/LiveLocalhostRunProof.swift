import Darwin
import EditorCore
import Foundation
import Testing

/// Opt-in proof over real localhost SSH (`PRE_LIVE_SSH=1`, step 38). Needs Remote Login, the
/// key `~/.ssh/pre_localhost_ed25519` authorized for localhost, and `scripts/package-server.sh`
/// having packaged `build/server`. Sends a snapshot, disconnects while a fixture run edits a file,
/// reattaches, reviews and applies; then rejection and a concurrent local edit. Prints
/// `[PROOF]` timing and byte lines on a clone of this repository.
@MainActor
@Suite("Live localhost run proof", .serialized)
struct LiveLocalhostRunProof {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    nonisolated static let enabled = ProcessInfo.processInfo.environment["PRE_LIVE_SSH"] == "1"

    private let scratch: URL
    private let destination: SSHDestination

    init() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appending(path: "pre-proof-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let knownHosts = scratch.appending(path: "known_hosts")
        if Self.enabled { try SSHDestination.writeLocalhostKnownHosts(to: knownHosts) }
        destination = SSHDestination(
            user: NSUserName(), host: "localhost",
            identityFile: NSHomeDirectory() + "/.ssh/pre_localhost_ed25519",
            knownHostsFile: knownHosts.path)
    }

    /// What `scripts/package-server.sh` packaged.
    static func artifacts() throws -> ServerArtifacts {
        try ServerArtifacts(folder: repoRoot.appending(path: "build/server"))
    }

    /// A disposable clone of this repository: representative history, files and size.
    private func cloneRepository() async throws -> URL {
        let repo = scratch.appending(path: "repo-\(UUID().uuidString.prefix(6))")
        try await sh("git", "clone", "--quiet", "--no-hardlinks", Self.repoRoot.path, repo.path)
        return repo
    }

    @discardableResult
    private func sh(_ args: String..., in folder: URL? = nil) async throws -> String {
        let output = await ProcessRunner.shared.run(ProcessRequest(executable: args[0], arguments: Array(args.dropFirst()),
                                                                   workingDirectory: folder), timeout: 120)
        guard output.outcome.isSuccess else { throw SnapshotTransfer.Failure.git(output.stderrText) }
        return output.stdoutText
    }

    private func append(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    private func tree(_ workspace: Identity<Workspace>) -> Worktree {
        Worktree(workspace: workspace, host: .init())
    }

    /// Fixture: wait, then append a line to `file` in the host checkout.
    private static func fixture(_ file: String, wait: Double) -> [String] {
        ["/bin/sh", "-c", "echo started; sleep \(wait); printf 'Edited on the host by the run.\\n' >> \"$1\"; echo done", "sh", file]
    }

    private func waitForFinish(_ connection: HostConnection, run: ProcessRunID) async throws -> [ExecutionEvent] {
        var events: [ExecutionEvent] = []
        var finished = false
        connection.onEvent = { id, event in
            guard id == run else { return }
            events.append(event)
            if case .finished = event { finished = true }
        }
        let info = try await connection.call(.attach(run: run))
        let deadline = Date().addingTimeInterval(30)
        while !finished, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        _ = info
        return events
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(5)))
    func applyAfterReconnectThenRejectAndConcurrentEdit() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        let repo = try await cloneRepository()
        let file = "DESIGN.md"
        let fileURL = repo.appending(path: file)
        let workspace = Identity<Workspace>()

        // Content changed after the preview, with the same M status, is refused.
        try append("Previewed.\n", to: fileURL)
        let stale = try await GitTransfer.preview(workspace: repo)
        try append("Edited after the preview.\n", to: fileURL)
        await #expect(throws: SnapshotTransfer.Failure.refused("Files changed after the preview. Preview again.")) {
            try await GitTransfer.capture(stale)
        }

        // Approve one tracked edit.
        try append("Local edit before the run.\n", to: fileURL)
        let plan = try await GitTransfer.preview(workspace: repo)
        #expect(plan.unstaged == [GitTransfer.Change(status: "M", path: file)] && plan.staged.isEmpty)
        let snapshot = try await GitTransfer.capture(plan)
        #expect(try await SnapshotTransfer.state(repo) == plan.state)

        var connection = try await HostConnection.open(destination, artifacts: try Self.artifacts(), workspace: workspace)
        let project = try await connection.send(snapshot, project: "pre", root: repo).project
        defer { Self.forget(project) }
        let worktree = tree(workspace)
        _ = try await connection.prepare(worktree, baseline: snapshot)
        let key = UUID()
        guard case .run(let started) = try await connection.call(.start(worktree: worktree, task: RemoteTaskSpec(argv: Self.fixture(file, wait: 2))), operationID: key) else {
            Issue.record("start failed"); return
        }
        // Disconnect while it runs. A retried start on the same checkout never runs twice.
        connection.close()
        try await Task.sleep(for: .milliseconds(300))
        connection = try await HostConnection.open(destination, artifacts: try Self.artifacts(), workspace: workspace)
        #expect(try await connection.call(.lookup(operation: key)) == .run(info: started))
        guard case .runs(let listed) = try await connection.call(.runs) else { Issue.record("runs"); return }
        #expect(listed.map(\.run.id) == [started.run.id])

        let events = try await waitForFinish(connection, run: started.run.id)
        let output = events.compactMap { if case .output(.stdout, let data) = $0 { String(decoding: data, as: UTF8.self) } else { nil } }.joined()
        #expect(output == "started\ndone\n")
        #expect(events.last == .finished(.exited(0)))

        let result = try await connection.retrieveResult(started.run.id, root: repo)
        let patch = try await SnapshotTransfer.patch(result, root: repo)
        #expect(patch.contains("+Edited on the host by the run."))
        #expect(!patch.contains("+Local edit before the run."))
        guard case .ready = try await SnapshotTransfer.check(result, baseline: snapshot, root: repo) else {
            Issue.record("expected ready"); return
        }
        #expect(try await SnapshotTransfer.apply(result, baseline: snapshot, root: repo) == [file])
        let applied = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(applied.hasSuffix("Local edit before the run.\nEdited on the host by the run.\n"))
        #expect(applied.components(separatedBy: "Edited on the host by the run.").count == 2)
        #expect(try await SnapshotTransfer.check(result, baseline: snapshot, root: repo) == .alreadyApplied)
        await #expect(throws: SnapshotTransfer.Failure.self) { try await SnapshotTransfer.apply(result, baseline: snapshot, root: repo) }
        // No index, HEAD, branch, tag, remote or remote-configuration change.
        #expect(try await SnapshotTransfer.state(repo) == plan.state)

        // Rejection: nothing written, private refs dropped.
        let rejectPlan = try await GitTransfer.preview(workspace: repo)
        let rejectSnapshot = try await GitTransfer.capture(rejectPlan)
        let rejectBytes = try await connection.send(rejectSnapshot, project: "pre", root: repo).bytes
        let rejectTree = tree(workspace)
        _ = try await connection.prepare(rejectTree, baseline: rejectSnapshot)
        guard case .run(let rejectRun) = try await connection.call(.start(worktree: rejectTree, task: RemoteTaskSpec(argv: Self.fixture(file, wait: 0.2)))) else {
            Issue.record("start failed"); return
        }
        _ = try await waitForFinish(connection, run: rejectRun.run.id)
        let rejected = try await connection.retrieveResult(rejectRun.run.id, root: repo)
        let before = try Data(contentsOf: fileURL)
        await SnapshotTransfer.release(run: rejectRun.run.id, baseline: rejectSnapshot, root: repo)
        #expect(try Data(contentsOf: fileURL) == before)
        #expect(try await sh("git", "for-each-ref", SnapshotTransfer.resultRef(rejectRun.run.id), in: repo).isEmpty)
        _ = rejected
        print("[PROOF] incremental snapshot after apply: \(rejectBytes) bytes")

        // A concurrent local edit: refused, both versions kept.
        let racePlan = try await GitTransfer.preview(workspace: repo)
        let raceSnapshot = try await GitTransfer.capture(racePlan)
        _ = try await connection.send(raceSnapshot, project: "pre", root: repo).bytes
        let raceTree = tree(workspace)
        _ = try await connection.prepare(raceTree, baseline: raceSnapshot)
        guard case .run(let raceRun) = try await connection.call(.start(worktree: raceTree, task: RemoteTaskSpec(argv: Self.fixture(file, wait: 1)))) else {
            Issue.record("start failed"); return
        }
        try append("Concurrent local edit.\n", to: fileURL)
        _ = try await waitForFinish(connection, run: raceRun.run.id)
        let raced = try await connection.retrieveResult(raceRun.run.id, root: repo)
        guard case .changedBase(let reasons) = try await SnapshotTransfer.check(raced, baseline: raceSnapshot, root: repo) else {
            Issue.record("expected changed base"); return
        }
        #expect(reasons == ["\(file) changed locally since the snapshot."])
        let local = try Data(contentsOf: fileURL)
        await #expect(throws: SnapshotTransfer.Failure.self) { try await SnapshotTransfer.apply(raced, baseline: raceSnapshot, root: repo) }
        #expect(try Data(contentsOf: fileURL) == local)
        #expect(String(decoding: local, as: UTF8.self).hasSuffix("Concurrent local edit.\n"))
        #expect(try await sh("git", "rev-parse", SnapshotTransfer.resultRef(raceRun.run.id), in: repo)
            .hasPrefix(raced.result.value))
        #expect(try await sh("git", "show", "\(raced.result.value):\(file)", in: repo)
            .hasSuffix("Edited on the host by the run.\n"))
        #expect(try await SnapshotTransfer.state(repo) == plan.state)
        connection.close()
    }

    /// Cold: a new workspace, so the host has no objects. Warm: the same workspace again, with
    /// its previous snapshot as a base and the SSH and owner already started once.
    @Test(.enabled(if: enabled), .timeLimit(.minutes(10)))
    func baselineTimings() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        let repo = try await cloneRepository()
        let files = try await sh("git", "ls-files", in: repo).split(separator: "\n").count
        let size = try await sh("git", "count-objects", "-vH", in: repo)
            .split(separator: "\n").first { $0.hasPrefix("size-pack") } ?? ""
        print("[PROOF] checkout: \(files) tracked files, \(size)")

        for edit in [false, true] {
            let workspace = Identity<Workspace>()
            for temperature in ["cold", "warm"] {
                if edit { try append("Edit \(temperature).\n", to: repo.appending(path: "DESIGN.md")) }
                let clock = ContinuousClock()
                var marks: [(String, Duration)] = []
                var last = clock.now
                func mark(_ name: String) { let now = clock.now; marks.append((name, now - last)); last = now }

                let plan = try await GitTransfer.preview(workspace: repo); mark("preview")
                let snapshot = try await GitTransfer.capture(plan); mark("capture")
                let connection = try await HostConnection.open(destination, artifacts: try Self.artifacts(), workspace: workspace); mark("connect")
                let report = try await connection.send(snapshot, project: "pre", root: repo); mark("transfer")
                let bundle = report.bytes
                let worktree = tree(workspace)
                _ = try await connection.prepare(worktree, baseline: snapshot); mark("prepare")
                guard case .run(let run) = try await connection.call(.start(worktree: worktree, task: RemoteTaskSpec(argv: ["/usr/bin/true"]))) else {
                    Issue.record("start failed"); return
                }
                _ = try await waitForFinish(connection, run: run.run.id); mark("run")
                let result = try await connection.retrieveResult(run.run.id, root: repo); mark("retrieve")
                _ = try await SnapshotTransfer.check(result, baseline: snapshot, root: repo); mark("check")
                let total = marks.reduce(Duration.zero) { $0 + $1.1 }
                let phases = marks.map { "\($0.0) \(Self.ms($0.1))" }.joined(separator: ", ")
                print("[PROOF] \(edit ? "one-file edit" : "unchanged") \(temperature): total \(Self.ms(total)); \(phases); "
                      + "bundle \(bundle) B, result \(result.bundle.count) B, ssh sent \(connection.bytesSent) B, "
                      + "received \(connection.bytesReceived) B")
                connection.close()
                await SnapshotTransfer.release(run: run.run.id, baseline: snapshot, root: repo)
                if temperature == "warm" { Self.forget(report.project) }
            }
        }
    }

    /// Close real SSH after the owner prepared the copy, before delivering its reply.
    private final class LosingTransport: ServerTransport {
        let ssh: OpenSSHTransport
        weak var channel: (any ServerChannel)?
        var dropped: ContinuousClock.Instant?
        var transientFailures = 0
        var pendingReplies = 0
        var droppedLookup = false

        init(_ destination: SSHDestination) { ssh = OpenSSHTransport(destination) }

        func validate() throws {
            try ssh.validate()
            if dropped != nil, transientFailures > 0 {
                transientFailures -= 1
                throw ServerConnectError.closed("fixture outage")
            }
        }

        func run(_ command: String, input: Data, limit: Duration) async -> ServerCommandOutput {
            await ssh.run(command, input: input, limit: limit)
        }

        func start(_ command: String, onEvent: @escaping @MainActor (ServerChannelEvent) -> Void) -> any ServerChannel {
            var buffer = Data()
            let stream = ssh.start(command) { [weak self] event in
                if let self, dropped == nil || pendingReplies > 0, case .stdout(let data) = event {
                    buffer.append(data)
                    for line in LineCodec.takeLines(&buffer) {
                        if case .reply(let id, .prepared)? = try? JSONDecoder().decode(ServerMessage.self, from: line) {
                            if dropped != nil {
                                // Lose an in-flight lookup halfway through the pending replies.
                                if pendingReplies == 5, !droppedLookup {
                                    droppedLookup = true
                                    channel?.close()
                                    return
                                }
                                pendingReplies -= 1
                                onEvent(.stdout(try! LineCodec.encode(ServerMessage.reply(id: id, reply: .pending))))
                                continue
                            }
                            dropped = .now
                            channel?.close()
                            return
                        }
                        onEvent(.stdout(line + Data([10])))
                    }
                } else { onEvent(event) }
            }
            channel = stream
            return stream
        }
    }

    @Test(.enabled(if: enabled))
    func lostPreparationReply() async throws {
        if let value = ProcessInfo.processInfo.environment["PRE_RECOVERY_RELAY_PORT"] {
            let port = try #require(Int(value))
            let keys = scratch.appending(path: "known_hosts")
            let hosts = try String(contentsOf: keys, encoding: .utf8)
                .replacingOccurrences(of: "localhost,127.0.0.1,::1 ", with: "[127.0.0.1]:\(port) ")
            try Data(hosts.utf8).write(to: keys)
            let relay = SSHDestination(user: NSUserName(), host: "127.0.0.1", port: port,
                                       identityFile: NSHomeDirectory() + "/.ssh/pre_localhost_ed25519",
                                       knownHostsFile: keys.path)
            try await exerciseRecovery(relay, remote: false)
        } else {
            try await exerciseRecovery(destination, remote: false)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PRE_LIVE_HOSTS"] == "1"))
    func lanPreparationReply() async throws {
        let alias = ProcessInfo.processInfo.environment["PRE_LIVE_ALIAS"] ?? "nuc"
        let host = SSHDestination(address: .alias(alias), knownHosts: .system(trusted: scratch.appending(path: "trusted").path))
        try await exerciseRecovery(host, remote: true)
    }

    private func exerciseRecovery(_ destination: SSHDestination, remote: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        let repo = scratch.appending(path: "tiny")
        try await sh("git", "init", "-q", repo.path)
        try Data("approved".utf8).write(to: repo.appending(path: "sample"))
        try await sh("git", "add", "sample", in: repo)
        try await sh("git", "-c", "user.name=Pre", "-c", "user.email=pre@example.org", "commit", "-qm", "fixture", in: repo)
        let baseline = try await GitTransfer.capture(GitTransfer.preview(workspace: repo))
        func remoteCommand(_ command: String) async throws -> String {
            let request = ProcessRequest(executable: "/usr/bin/ssh", arguments: destination.arguments(running: command))
            let output = await ProcessRunner.shared.run(request, timeout: 30)
            guard output.outcome.isSuccess else { throw SnapshotTransfer.Failure.git(output.stderrText) }
            return output.stdoutText
        }
        // Keep three timing samples, then exceed both former retry limits with short delays.
        for trial in 0..<4 {
            let workspace = Identity<Workspace>()
            let transport = LosingTransport(destination)
            var policy = ReconnectPolicy()
            if trial == 3 {
                transport.transientFailures = 5
                transport.pendingReplies = 10
                policy.maximumDelay = .milliseconds(10)
            }
            let connection = try await HostConnection.open(over: transport, artifacts: Self.artifacts(),
                                                           workspace: workspace, policy: policy)
            var recovery: [Bool] = []
            connection.onRecovery = { recovery.append($0) }
            defer { connection.close() }
            let name = "pre-recovery-\(workspace.value.uuidString)"
            let project = try await connection.send(baseline, project: name, root: repo).project
            try #require(project.created && project.path.hasSuffix("/" + name))

            func cleanup() async throws {
                guard remote else { Self.forget(project); return }
                // Only the UUID generated here is interpolated into the remote command.
                _ = try await remoteCommand("""
                python3 - <<'PYTHON'
                import json, pathlib, shutil
                home = pathlib.Path.home()
                path = home / 'Pre Workspaces' / '\(name)'
                registry = home / '.pre/workspaces.json'
                data = json.loads(registry.read_text())
                data['projects'] = [e for e in data['projects'] if e['path'] != str(path)]
                shutil.rmtree(path)
                trees = pathlib.Path(str(path) + '-worktrees')
                if trees.exists(): shutil.rmtree(trees)
                temp = registry.with_name('\(name).tmp')
                temp.write_text(json.dumps(data, indent=2, sort_keys=True))
                temp.replace(registry)
                PYTHON
                """)
            }
            do { try await verify() }
            catch { try await cleanup(); throw error }
            try await cleanup()

            func verify() async throws {
                let checkout = tree(workspace)
                let path = try await connection.prepare(checkout, baseline: baseline).path
                let elapsed = try #require(transport.dropped).duration(to: .now)
                #expect(recovery == [true, false])
                #expect(transport.droppedLookup == (trial == 3))
                #expect(transport.transientFailures == 0 && transport.pendingReplies == 0)
                if trial < 3 { print("[RECOVERY] lost prepare to confirmed path", Self.ms(elapsed)) }
                #expect(try await connection.worktrees().count == 1)
                if remote {
                    let quoted = path.replacingOccurrences(of: "'", with: "'\\''")
                    #expect(try await remoteCommand("cat '\(quoted)/sample'") == "approved")
                } else {
                    #expect(try String(contentsOfFile: path + "/sample", encoding: .utf8) == "approved")
                }
                if trial == 3 { return }
                if remote && connection.info?.capabilities.contains(.task) != true {
                    print("[RECOVERY] transfer only, host does not advertise task execution")
                    return
                }
                guard case .run(let started) = try await connection.call(.start(worktree: checkout, task: RemoteTaskSpec(argv: ["/bin/echo", "done"]))) else {
                    Issue.record("start failed"); return
                }
                _ = try await connection.resume(started.run, after: 0)
                for _ in 0..<100 where connection.cursors[started.run.id] != 2 {
                    try await Task.sleep(for: .milliseconds(10))
                }
                let cursor = try #require(connection.cursors[started.run.id])
                #expect(cursor == 2)
                transport.channel?.close()
                for _ in 0..<100 where connection.isOpen { try await Task.sleep(for: .milliseconds(10)) }
                #expect(!connection.isOpen)
                let start = ContinuousClock.now
                let fresh = try await connection.reconnect()
                defer { fresh.close() }
                var repeated = false
                fresh.onEvent = { _, _ in repeated = true }
                let state = try await fresh.resume(started.run, after: cursor)
                print("[RECOVERY] SSH reconnect to run state", Self.ms(start.duration(to: .now)))
                #expect(!repeated && !state.gap && state.outcome == .exited(0))
                _ = try await fresh.call(.retrieve(run: started.run.id))
            }
        }
    }

    /// Remove a host checkout this proof made (it runs on this account) and its registration.
    static func forget(_ project: HostProject) {
        try? FileManager.default.removeItem(atPath: project.path)
        try? FileManager.default.removeItem(atPath: project.path + "-worktrees")
        let registry = URL(fileURLWithPath: NSHomeDirectory() + "/.pre/workspaces.json")
        guard let data = try? Data(contentsOf: registry),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let projects = object["projects"] as? [[String: Any]] else { return }
        object["projects"] = projects.filter { $0["path"] as? String != project.path }
        if let updated = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
            try? updated.write(to: registry, options: .atomic)
        }
    }

    private static func ms(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        return "\(seconds * 1000 + attoseconds / 1_000_000_000_000_000) ms"
    }
}
