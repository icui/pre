import Darwin
import EditorCore
import Foundation
import Testing

/// Opt-in check of step 22's Mac transport over real SSH (`PRE_LIVE_HOSTS=1`): an SSH alias from
/// `~/.ssh/config` (`PRE_LIVE_ALIAS`, default `nuc`, Linux x86_64; `mac` is macOS arm64) and a manual localhost
/// destination verified through Pre's own trusted-keys file. Covers host key trust, changed keys,
/// missing credentials, cancellation, reconnect, another release sharing a busy owner and an
/// idle upgrade, all through `ReconnectController` as Settings › Hosts drives it. Needs
/// `build/server` from `scripts/package-server.sh`. Stops every `pre-server` of the account on
/// each host. Prints `[HOSTS]` lines.
@MainActor
@Suite("Live host connection", .serialized)
struct LiveHostConnect {
    nonisolated static let environment = ProcessInfo.processInfo.environment
    nonisolated static let enabled = environment["PRE_LIVE_HOSTS"] == "1"
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().appending(path: "pre-live-hosts")

    private func log(_ name: String, _ text: String) { print("[HOSTS] \(name): \(text)") }

    private func controller(_ destination: SSHDestination, _ artifacts: ServerArtifacts,
                            workspace: Identity<Workspace> = .init()) -> ReconnectController<HostConnection> {
        var controller: ReconnectController<HostConnection>!
        controller = ReconnectController<HostConnection>(
            connect: {
                let connection = try await HostConnection.open(destination, artifacts: artifacts, workspace: workspace)
                connection.onClose = { [weak controller] detail in controller?.connectionLost(HostConnectionError.closed(detail)) }
                return connection
            },
            discard: { $0.onClose = nil; $0.close() },
            classify: { error in
                if let error = error as? ServerConnectError { return error }
                if case HostConnectionError.closed(let detail) = error { return .closed(detail) }
                return .incompatible("\(error)")
            })
        return controller
    }

    private func settle(_ controller: ReconnectController<HostConnection>, seconds: Double = 30) async throws -> ReconnectController<HostConnection>.State {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if case .connecting = controller.state { try await Task.sleep(for: .milliseconds(50)); continue }
            return controller.state
        }
        return controller.state
    }

    private func drop(_ controller: ReconnectController<HostConnection>) {
        if let connection = controller.connection { connection.onClose = nil; connection.close() }
        controller.cancel()
    }

    @discardableResult
    private func shell(_ destination: SSHDestination, _ command: String) async -> ProcessOutput {
        await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/ssh", arguments: destination.arguments(running: command)), timeout: 60)
    }

    private func owners(_ destination: SSHDestination) async -> [String] {
        await shell(destination, "pgrep -f \"^[^ ]*/pre-server serve$\"; true").stdoutText.split(separator: "\n").map(String.init)
    }

    private func keygen() async -> URL {
        let key = Self.scratch.appending(path: "wrong-\(UUID().uuidString.prefix(6))")
        _ = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/ssh-keygen", arguments: ["-q", "-t", "ed25519", "-N", "", "-f", key.path]), timeout: 30)
        return key
    }

    @Test(.enabled(if: enabled))
    func localhostTrustThenConnect() async throws {
        try FileManager.default.createDirectory(at: Self.scratch, withIntermediateDirectories: true)
        let trusted = Self.scratch.appending(path: "known_hosts")
        try? FileManager.default.removeItem(at: trusted)
        let address = HostAddress.manual(user: NSUserName(), host: "localhost", port: 22,
                                                    identityFile: NSHomeDirectory() + "/.ssh/pre_localhost_ed25519")
        let destination = SSHDestination(address: address, knownHosts: .system(trusted: trusted.path))
        let packaged = try ServerArtifacts(folder: Self.repoRoot.appending(path: "build/server"))

        // Unknown key: refused, then fetched without credentials and checked against /etc/ssh.
        let first = controller(destination, packaged)
        first.start()
        guard case .stopped(.unknownHostKey(let detail)) = try await settle(first) else { Issue.record("expected unknown key, got \(first.state)"); return }
        log("localhost", "unknown key stopped: \(detail)")
        let offered = try await HostKeys.fetch(destination)
        let etc = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/ssh-keygen", arguments: ["-lf", "/etc/ssh/ssh_host_ed25519_key.pub"]), timeout: 10)
        let etcPrint = etc.stdoutText.split(separator: " ")[1]
        #expect(offered.fingerprints.contains { $0.hasSuffix(String(etcPrint)) }, "\(offered.fingerprints) vs \(etcPrint)")
        try HostKeys.trust(offered, in: trusted)
        let identity = try await SSHHostIdentity.resolve(address)
        #expect(await HostKeys.fingerprints(for: identity, trusted: trusted).contains { $0.hasSuffix(String(etcPrint)) })
        log("localhost", "offered \(offered.fingerprints), matches /etc/ssh; trusted")

        // Changed key: a different key filed under localhost in the trusted file.
        let wrong = await keygen()
        let wrongPub = try String(contentsOf: wrong.appendingPathExtension("pub"), encoding: .utf8).split(separator: " ")
        let wrongTrusted = Self.scratch.appending(path: "known_hosts_wrong")
        try Data("localhost \(wrongPub[0]) \(wrongPub[1])\n".utf8).write(to: wrongTrusted)
        let changed = controller(SSHDestination(address: address, knownHosts: .system(trusted: wrongTrusted.path)), packaged)
        changed.start()
        guard case .stopped(.hostIdentity) = try await settle(changed) else { Issue.record("expected changed key, got \(changed.state)"); return }
        log("localhost", "changed key stopped")

        try await exercise("localhost", destination, platform: ServerPlatform(os: "Darwin", arch: "arm64"), packaged: packaged,
                           wrongKeyAddress: .manual(user: NSUserName(), host: "localhost", port: 22, identityFile: wrong.path))

        // A refused port backs off and retries (network).
        let refused = controller(SSHDestination(address: .manual(user: NSUserName(), host: "localhost", port: 1, identityFile: NSHomeDirectory() + "/.ssh/pre_localhost_ed25519"),
                                                knownHosts: .system(trusted: trusted.path)), packaged)
        refused.start()
        guard case .waiting(_, _, .network) = try await settle(refused) else { Issue.record("expected network wait, got \(refused.state)"); return }
        refused.cancel()
        log("localhost", "refused port waits to retry")
    }

    @Test(.enabled(if: enabled))
    func aliasHost() async throws {
        let alias = Self.environment["PRE_LIVE_ALIAS"] ?? "nuc"
        try FileManager.default.createDirectory(at: Self.scratch, withIntermediateDirectories: true)
        let trusted = Self.scratch.appending(path: "known_hosts_alias")
        try? FileManager.default.removeItem(at: trusted)
        let destination = SSHDestination(address: .alias(alias), knownHosts: .system(trusted: trusted.path))
        let packaged = try ServerArtifacts(folder: Self.repoRoot.appending(path: "build/server"))
        let identity = try await SSHHostIdentity.resolve(.alias(alias))
        let prints = await HostKeys.fingerprints(for: identity, trusted: trusted)
        #expect(!prints.isEmpty)
        log(alias, "reaches \(identity.summary); keys \(prints)")

        // Changed key, for the same host as a manual destination checked only against a wrong key.
        let wrong = await keygen()
        let wrongPub = try String(contentsOf: wrong.appendingPathExtension("pub"), encoding: .utf8).split(separator: " ")
        let wrongKnown = Self.scratch.appending(path: "known_hosts_wrong_alias")
        try Data("\(identity.keyName) \(wrongPub[0]) \(wrongPub[1])\n".utf8).write(to: wrongKnown)
        let key = NSHomeDirectory() + "/.ssh/id_rsa"
        let changed = controller(SSHDestination(address: .manual(user: identity.user, host: identity.hostname, port: identity.port, identityFile: key),
                                                knownHosts: .only(wrongKnown.path)), packaged)
        changed.start()
        guard case .stopped(.hostIdentity) = try await settle(changed) else { Issue.record("expected changed key, got \(changed.state)"); return }
        log(alias, "changed key stopped")

        let uname = await shell(destination, "uname -sm").stdoutText.split(whereSeparator: \.isWhitespace).map(String.init)
        try #require(uname.count == 2)
        try await exercise(alias, destination, platform: ServerPlatform(os: uname[0], arch: uname[1]), packaged: packaged,
                           wrongKeyAddress: .manual(user: identity.user, host: identity.hostname, port: identity.port, identityFile: wrong.path),
                           knownForWrongKey: .system(trusted: trusted.path))
    }

    /// Credentials, cancellation, reconnect, busy hold and idle upgrade against one host.
    private func exercise(_ name: String, _ destination: SSHDestination, platform: ServerPlatform, packaged: ServerArtifacts,
                          wrongKeyAddress: HostAddress, knownForWrongKey: SSHDestination.KnownHosts? = nil) async throws {
        let known = knownForWrongKey ?? destination.knownHosts
        await shell(destination, "pkill -x pre-server; sleep 0.5; true")

        // Missing and refused credentials stop without retrying.
        guard case .manual(let user, let host, let port, _) = wrongKeyAddress else { return }
        let missing = controller(SSHDestination(address: .manual(user: user, host: host, port: port, identityFile: "/nonexistent/key"), knownHosts: known), packaged)
        missing.start()
        guard case .stopped(.authentication) = try await settle(missing) else { Issue.record("expected missing key, got \(missing.state)"); return }
        let refusedKey = controller(SSHDestination(address: wrongKeyAddress, knownHosts: known), packaged)
        refusedKey.start()
        guard case .stopped(.authentication(let refusal)) = try await settle(refusedKey) else { Issue.record("expected refused key, got \(refusedKey.state)"); return }
        log(name, "missing key and refused key stopped: \(refusal)")

        // Connect, then lose the session: the controller reconnects to the same owner.
        let a = controller(destination, packaged)
        let clock = ContinuousClock()
        var start = clock.now
        a.start()
        guard try await settle(a) == .connected, let info = a.connection?.info else { Issue.record("expected connected, got \(a.state)"); return }
        #expect(a.connection?.artifact?.platform == platform)
        log(name, "connected in \(clock.now - start): \(info.release) pid \(info.pid) capabilities \(info.capabilities)")
        await shell(destination, "pkill -f \"pre-server bridge\"; true")
        start = clock.now
        try await Task.sleep(for: .milliseconds(200))
        guard try await settle(a) == .connected, let again = a.connection?.info else { Issue.record("expected reconnect, got \(a.state)"); return }
        #expect(again.pid == info.pid)
        log(name, "bridge killed; reconnected to pid \(again.pid) in \(clock.now - start)")

        // Another release: A's open session holds the owner, so B uses it; nothing replaced.
        let other = try await LiveServerDeploy.variant(of: packaged)
        let b = controller(destination, other)
        b.start()
        guard try await settle(b) == .connected else { Issue.record("expected connected, got \(b.state)"); return }
        #expect(b.connection?.info?.pid == info.pid)
        guard case .runs = try await a.connection!.call(.runs) else { Issue.record("A's session broke"); return }
        let during = await owners(destination)
        #expect(during == [String(info.pid)], "owners while shared: \(during)")
        log(name, "owner shared: \(b.state); A still answers; owners \(during)")

        // Idle upgrade once both disconnect.
        drop(a)
        drop(b)
        try await Task.sleep(for: .milliseconds(300))
        start = clock.now
        let idle = controller(destination, other)
        idle.start()
        guard try await settle(idle) == .connected, let upgraded = idle.connection?.info else { Issue.record("expected upgrade, got \(idle.state)"); return }
        #expect(upgraded.pid != info.pid && upgraded.release != info.release)
        let after = await owners(destination)
        #expect(after == [String(upgraded.pid)], "owners after upgrade: \(after)")
        log(name, "idle upgrade in \(clock.now - start) to \(upgraded.release) pid \(upgraded.pid); owners \(after)")
        drop(idle)

        // Cancel during the next attempt (a busy-free downgrade back to A): ssh ends at once.
        try await Task.sleep(for: .milliseconds(300))
        let c = controller(destination, packaged)
        c.start()
        try await Task.sleep(for: .milliseconds(40))
        c.cancel()
        try await Task.sleep(for: .milliseconds(500))
        let leftover = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/pgrep", arguments: ["-f", ServerBootstrap.probePrefix]), timeout: 10)
        #expect(c.state == .cancelled && leftover.stdoutText.isEmpty, "state \(c.state); ssh left running: \(leftover.stdoutText)")
        drop(c)
        log(name, "cancel ended the attempt")

        // Leave the packaged release running nowhere and installed.
        let restore = controller(destination, packaged)
        restore.start()
        #expect(try await settle(restore) == .connected)
        drop(restore)
        await shell(destination, "pkill -x pre-server; rm -rf .pre/server/versions/\(other.manifest.artifact(for: platform)!.release); true")
    }
}
