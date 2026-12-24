import Darwin
import EditorCore
import Foundation
import Testing

/// Opt-in recovery checks over real SSH: this Mac's localhost (`PRE_LIVE_SSH=1`, needs Remote Login
/// and the key `~/.ssh/pre_localhost_ed25519` authorized for localhost) or a trusted alias
/// (`PRE_LIVE_HOSTS=1`). `scripts/package-server.sh` must have packaged `build/server`. Drops SSH
/// after a prepared worktree and after a finished run, and prints `[RECOVERY]` timings.
@MainActor
@Suite("Live recovery", .serialized)
struct LiveRecovery {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    nonisolated static let enabled = ProcessInfo.processInfo.environment["PRE_LIVE_SSH"] == "1"

    private let scratch: URL
    private let destination: SSHDestination

    init() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appending(path: "pre-recovery-\(UUID().uuidString.prefix(8))")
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

    @discardableResult
    private func sh(_ args: String..., in folder: URL? = nil) async throws -> String {
        let output = await ProcessRunner.shared.run(ProcessRequest(executable: args[0], arguments: Array(args.dropFirst()),
                                                                   workingDirectory: folder), timeout: 120)
        guard output.outcome.isSuccess else { throw GitSnapshot.Failure.git(output.stderrText) }
        return output.stdoutText
    }

    private func tree(_ workspace: Identity<Workspace>) -> Worktree {
        Worktree(workspace: workspace, host: .init())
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
        try await exerciseRecovery(destination, remote: false)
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
            guard output.outcome.isSuccess else { throw GitSnapshot.Failure.git(output.stderrText) }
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
                _ = try await fresh.call(.stop(run: started.run.id))
            }
        }
    }

    /// Remove a host checkout these checks made (it runs on this account) and its registration.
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
