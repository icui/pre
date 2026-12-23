import Darwin
import EditorCore
import Foundation
import Testing

/// Opt-in deployment proof over real SSH (`PRE_LIVE_DEPLOY=1`, step 21) against this Mac
/// (localhost, as in `LiveLocalhostRunProof`) and a Linux host given by `PRE_LIVE_LINUX`
/// (`user@host`), `PRE_LIVE_LINUX_KEY` and `PRE_LIVE_LINUX_KNOWN_HOSTS`. Needs
/// `scripts/package-server.sh` to have filled `build/server`. It stops every `pre-server` of the
/// account on each host and replaces `~/.pre/server/versions` there. Prints `[DEPLOY]` lines.
@MainActor
@Suite("Live server deployment", .serialized)
struct LiveServerDeploy {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    nonisolated static let environment = ProcessInfo.processInfo.environment
    nonisolated static let enabled = environment["PRE_LIVE_DEPLOY"] == "1"

    struct Host: Sendable, CustomTestStringConvertible {
        let name: String
        let platform: ServerPlatform
        let destination: SSHDestination
        var testDescription: String { name }
    }

    nonisolated static var hosts: [Host] {
        guard enabled else { return [] }
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "pre-deploy-known-hosts")
        try? SSHDestination.writeLocalhostKnownHosts(to: scratch)
        var hosts = [Host(name: "localhost", platform: ServerPlatform(os: "Darwin", arch: "arm64"),
                          destination: SSHDestination(user: NSUserName(), host: "localhost",
                                                      identityFile: NSHomeDirectory() + "/.ssh/pre_localhost_ed25519",
                                                      knownHostsFile: scratch.path))]
        if let target = environment["PRE_LIVE_LINUX"], let at = target.firstIndex(of: "@"),
           let key = environment["PRE_LIVE_LINUX_KEY"], let known = environment["PRE_LIVE_LINUX_KNOWN_HOSTS"] {
            hosts.append(Host(name: "linux", platform: ServerPlatform(os: "Linux", arch: "x86_64"),
                              destination: SSHDestination(user: String(target[..<at]), host: String(target[target.index(after: at)...]),
                                                          identityFile: key, knownHostsFile: known)))
        }
        return hosts
    }

    private func log(_ host: Host, _ text: String) { print("[DEPLOY] \(host.name): \(text)") }

    @discardableResult
    private func shell(_ host: Host, _ command: String, stdin: Data? = nil) async -> ProcessOutput {
        await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/ssh", arguments: host.destination.arguments(running: command),
                                                      stdin: stdin), timeout: 60)
    }

    /// A second build of the same artifacts with different digests: re-signed on macOS, padded on
    /// Linux (an ELF ignores trailing bytes).
    static func variant(of artifacts: ServerArtifacts) async throws -> ServerArtifacts {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().appending(path: "pre-variant-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var entries: [ServerArtifact] = []
        for artifact in artifacts.manifest.artifacts {
            let target = folder.appending(path: artifact.file)
            try FileManager.default.copyItem(at: artifacts.folder.appending(path: artifact.file), to: target)
            if artifact.platform.os == "Darwin" {
                let output = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/codesign", arguments: [
                    "--force", "--sign", "-", "--identifier", "dev.ccui.pre.server.variant", target.path]), timeout: 60)
                #expect(output.outcome.isSuccess)
            } else {
                let handle = try FileHandle(forWritingTo: target)
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(repeating: 0, count: 16))
                try handle.close()
            }
            let data = try Data(contentsOf: target)
            let sha = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/shasum", arguments: ["-a", "256", target.path]), timeout: 30)
                .stdoutText.split(separator: " ").first.map(String.init) ?? ""
            entries.append(ServerArtifact(platform: artifact.platform, file: artifact.file, sha256: sha, size: data.count,
                                          release: ServerManifest.installID(version: artifacts.manifest.version, sha256: sha)))
        }
        let manifest = ServerManifest(version: artifacts.manifest.version, protocolVersion: artifacts.manifest.protocolVersion, artifacts: entries)
        try JSONEncoder().encode(manifest).write(to: folder.appending(path: ServerManifest.fileName))
        return try ServerArtifacts(folder: folder)
    }

    private func open(_ host: Host, _ artifacts: ServerArtifacts, _ workspace: Identity<Workspace> = .init(),
                      stages: inout [String]) async throws -> HostConnection {
        var seen: [String] = []
        defer { stages = seen }
        return try await HostConnection.open(host.destination, artifacts: artifacts, workspace: workspace) { stage in
            switch stage {
            case .connecting: seen.append("connect")
            case .installing(let artifact): seen.append("install \(artifact.release)")
            case .starting: seen.append("start")
            }
        }
    }

    private func expectError(_ body: () async throws -> Void) async -> ServerConnectError? {
        do { try await body(); Issue.record("expected an error"); return nil } catch let error as ServerConnectError {
            return error
        } catch { Issue.record("unexpected \(error)"); return nil }
    }

    private func alive(_ host: Host, _ pid: Int32) async -> Bool {
        await shell(host, "kill -0 \(pid)").outcome.isSuccess
    }

    @Test(.enabled(if: enabled), arguments: hosts)
    func deploy(_ host: Host) async throws {
        let clock = ContinuousClock()
        let packaged = try ServerArtifacts(folder: Self.repoRoot.appending(path: "build/server"))
        let a = try #require(packaged.manifest.artifact(for: host.platform))
        let other = try await Self.variant(of: packaged)
        let b = try #require(other.manifest.artifact(for: host.platform))
        let uname = await shell(host, "uname -sm").stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(uname == "\(host.platform.os) \(host.platform.arch)")
        log(host, "\(uname); A=\(a.release) (\(a.size) B), B=\(b.release)")
        await shell(host, "pkill -x pre-server; sleep 0.5; rm -rf .pre/server/versions; true")

        // Clean install, then reuse with the owner still running.
        var stages: [String] = []
        var start = clock.now
        var first = try await open(host, packaged, stages: &stages)
        #expect(stages == ["connect", "install \(a.release)", "connect", "start"])
        let info = try #require(first.info)
        #expect(info.release == a.release && info.protocolVersion == ServerProtocol.version)
        log(host, "clean install + start in \(clock.now - start); capabilities \(info.capabilities), pid \(info.pid)")
        first.close()
        start = clock.now
        first = try await open(host, packaged, stages: &stages)
        #expect(stages == ["connect", "start"] && first.info?.pid == info.pid)
        log(host, "reuse in \(clock.now - start)")
        first.close()

        // A damaged installed copy is replaced; the owner keeps running.
        await shell(host, "f=.pre/server/versions/\(a.release)/pre-server; cp $f $f.bad && echo x >> $f.bad && mv -f $f.bad $f")
        first = try await open(host, packaged, stages: &stages)
        #expect(stages == ["connect", "install \(a.release)", "connect", "start"] && first.info?.pid == info.pid)
        first.close()
        log(host, "damaged copy reinstalled")

        // Unsupported: the manifest without this host's pair.
        let foreign = try ServerArtifacts(folder: packaged.folder, manifest: ServerManifest(
            version: packaged.manifest.version, protocolVersion: packaged.manifest.protocolVersion,
            artifacts: packaged.manifest.artifacts.filter { $0.platform != host.platform }))
        let unsupported = await expectError { _ = try await open(host, foreign, stages: &stages) }
        #expect(unsupported == .unsupportedPlatform(host.platform.description))

        // MCP from the same installation, with no separate pre-mcp.
        let mcpInput = Data("""
            {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"live","version":"1"}}}
            {"jsonrpc":"2.0","method":"notifications/initialized"}
            {"jsonrpc":"2.0","id":2,"method":"tools/list"}

            """.utf8)
        let mcp = await shell(host, ServerBootstrap.connectCommand(packaged.manifest, entry: "mcp"), stdin: mcpInput)
        let mcpLines = mcp.stdoutText.split(separator: "\n").map(String.init)
        #expect(mcpLines.count == 3, "\(mcp.stdoutText) \(mcp.stderrText)")
        #expect(mcpLines.first.map { $0.hasPrefix(ServerBootstrap.probePrefix) } == true)
        #expect(mcpLines.dropFirst().first?.contains("\"serverInfo\":{\"name\":\"pre\",\"version\":\"\(a.release)\"}") == true)
        #expect(mcpLines.last == #"{"id":2,"jsonrpc":"2.0","result":{"tools":[]}}"#)
        let preMCP = await shell(host, "command -v pre-mcp || echo none").stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        log(host, "mcp initialize ok; pre-mcp on host PATH: \(preMCP)")

        // Two projects share the installation and owner; removing one leaves the other running.
        let w1 = Identity<Workspace>(), w2 = Identity<Workspace>()
        let one = try await open(host, packaged, w1, stages: &stages)
        let two = try await open(host, packaged, w2, stages: &stages)
        #expect(one.info?.pid == info.pid && two.info?.pid == info.pid)
        _ = try? await one.call(.haves)
        _ = try? await two.call(.haves)
        var running: ProcessRunID?
        // Both hosts take transfers into their own checkouts; only macOS runs tasks so far.
        let repo = try await tinyRepository()
        let baseline = try await GitTransfer.capture(try await GitTransfer.preview(workspace: repo))
        let sentOne = try await one.send(baseline, project: "deploy-one", root: repo)
        let second = try await two.send(baseline, project: "deploy-two", root: repo)
        let tree = Worktree(workspace: w2, host: .init())
        _ = try await two.prepare(tree, baseline: baseline)
        if two.info?.capabilities.contains(.task) == true {
            guard case .run(let started) = try await two.call(.start(worktree: tree, task: RemoteTaskSpec(argv: ["/bin/sleep", "8"]))) else {
                Issue.record("no run"); return
            }
            running = started.run.id
        }
        one.close()
        let removed = await shell(host, "test -d '\(sentOne.project.path)' && rm -rf '\(sentOne.project.path)' && echo removed")
        #expect(removed.stdoutText == "removed\n")
        guard case .runs(let runs) = try await two.call(.runs) else { Issue.record("no runs"); return }
        #expect(runs.count == (running == nil ? 0 : 1) && runs.allSatisfy { $0.outcome == nil })
        #expect(await shell(host, "test -x .pre/server/versions/\(a.release)/pre-server").outcome.isSuccess)
        log(host, "two projects on one owner; removing one left the other \(running == nil ? "connected" : "running")")

        // Busy: another release finds work and leaves the owner alone.
        let busy = await expectError { _ = try await open(host, other, stages: &stages) }
        guard case .busy(let owner, let requested)? = busy else { Issue.record("expected busy, got \(String(describing: busy))"); return }
        #expect(owner.release == a.release && requested == b.release && owner.pid == info.pid && owner.isBusy)
        #expect(stages.contains("install \(b.release)"))
        #expect(await alive(host, info.pid))
        #expect(try await two.call(.runs) != .ok)
        log(host, "busy mismatch refused: \(busy!.description)")

        // Uncertain: a stopped owner is reported, never replaced.
        two.close()
        await shell(host, "rm -rf '\(second.project.path)' '\(second.project.path)-worktrees'; true")
        if let running {
            // Finished with nobody attached: its unfetched result still holds the owner.
            try await Task.sleep(for: .seconds(8))
            let held = await expectError { _ = try await open(host, other, stages: &stages) }
            guard case .busy(let owner, _)? = held, owner.unfetchedResults == 1, owner.activeRuns == 0, owner.sessions == 0 else {
                Issue.record("expected an unfetched result to hold the owner, got \(String(describing: held))"); return
            }
            let back = try await open(host, packaged, w2, stages: &stages)
            guard case .result = try await back.call(.retrieve(run: running)) else { Issue.record("no result"); return }
            back.close()
            log(host, "finished, unfetched result held the upgrade until fetched")
        }
        await shell(host, "kill -STOP \(info.pid)")
        // Cancel while the bridge waits on it: the attempt ends and its ssh goes at once.
        let cancelling = ReconnectController<HostConnection>(
            connect: { try await HostConnection.open(host.destination, artifacts: other, workspace: .init()) },
            discard: { $0.close() },
            classify: { $0 as? ServerConnectError ?? .closed("\($0)") })
        cancelling.start()
        try await Task.sleep(for: .seconds(1.5))
        cancelling.cancel()
        try await Task.sleep(for: .milliseconds(500))
        let leftover = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/pgrep",
                                                                     arguments: ["-f", ServerBootstrap.probePrefix]), timeout: 10)
        #expect(cancelling.state == .cancelled && leftover.stdoutText.isEmpty, "ssh left running: \(leftover.stdoutText)")
        log(host, "cancel during activation ended the attempt and its ssh")
        start = clock.now
        let uncertain = await expectError { _ = try await open(host, other, stages: &stages) }
        await shell(host, "kill -CONT \(info.pid)")
        if case .uncertain = uncertain {} else { Issue.record("expected uncertain, got \(String(describing: uncertain))") }
        #expect(await alive(host, info.pid))
        log(host, "stopped owner reported uncertain after \(clock.now - start), left running")
        // Let it notice the abandoned status request before judging it idle.
        try await Task.sleep(for: .seconds(1))

        // Idle upgrade: the old owner retires and the new release starts.
        start = clock.now
        let upgraded = try await open(host, other, stages: &stages)
        #expect(upgraded.info?.release == b.release && upgraded.info?.pid != info.pid)
        #expect(!(await alive(host, info.pid)))
        upgraded.close()
        log(host, "idle upgrade to B in \(clock.now - start)")

        // Activation is serialized: two clients downgrading at once share one new owner.
        try await Task.sleep(for: .milliseconds(300))
        async let x = HostConnection.open(host.destination, artifacts: packaged, workspace: .init())
        async let y = HostConnection.open(host.destination, artifacts: packaged, workspace: .init())
        let (cx, cy) = try await (x, y)
        #expect(cx.info?.pid == cy.info?.pid && cx.info?.release == a.release)
        cx.close(); cy.close()
        let owners = await shell(host, "pgrep -x pre-server | wc -l").stdoutText.trimmingCharacters(in: .whitespaces)
        log(host, "concurrent activation shared pid \(cx.info?.pid ?? 0); pre-server processes now: \(owners.trimmingCharacters(in: .newlines))")

        // Permanent SSH errors stop the controller; a refused port retries with backoff.
        guard case .manual(let user, let hostName, _, let identity) = host.destination.address,
              case .only(let known) = host.destination.knownHosts else { return }
        let wrongHost = SSHDestination(user: user, host: hostName, identityFile: identity, knownHostsFile: "/dev/null")
        let key = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "pre-wrong-\(UUID().uuidString.prefix(6))")
        _ = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/ssh-keygen", arguments: ["-q", "-t", "ed25519", "-N", "", "-f", key.path]), timeout: 30)
        let wrongKey = SSHDestination(user: user, host: hostName, identityFile: key.path, knownHostsFile: known)
        let refused = SSHDestination(user: user, host: hostName, port: 1, identityFile: identity, knownHostsFile: known)
        for (name, destination, expected) in [("changed host", wrongHost, "stopped"), ("wrong key", wrongKey, "stopped"),
                                              ("refused port", refused, "waiting")] where host.name == "localhost" || name != "refused port" {
            let controller = ReconnectController<HostConnection>(
                connect: { try await HostConnection.open(destination, artifacts: packaged, workspace: .init()) },
                discard: { $0.close() },
                classify: { $0 as? ServerConnectError ?? .closed("\($0)") })
            controller.start()
            for _ in 0..<300 {
                if case .connecting = controller.state { try await Task.sleep(for: .milliseconds(50)); continue }
                break
            }
            let state = controller.state
            controller.cancel()
            switch (expected, state) {
            case ("stopped", .stopped(let error)): log(host, "\(name): stopped, \(error)")
            case ("waiting", .waiting(_, let delay, let error)): log(host, "\(name): retrying in \(delay), \(error)")
            default: Issue.record("\(name): expected \(expected), got \(state)")
            }
        }

        // Leave nothing running and only the packaged release installed.
        await shell(host, "pkill -x pre-server; rm -rf .pre/server/versions/\(b.release); true")
    }

    private func tinyRepository() async throws -> URL {
        let repo = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().appending(path: "pre-tiny-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        for args in [["init", "-q"], ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "init"]] {
            let output = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/git", arguments: args, workingDirectory: repo), timeout: 30)
            #expect(output.outcome.isSuccess)
        }
        try Data("one\n".utf8).write(to: repo.appending(path: "file.txt"))
        let add = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/git", arguments: ["add", "file.txt"], workingDirectory: repo), timeout: 30)
        #expect(add.outcome.isSuccess)
        return repo
    }
}
