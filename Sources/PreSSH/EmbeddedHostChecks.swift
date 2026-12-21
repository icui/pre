import CryptoKit
import Foundation
import PreCore
import PreHostClient

/// Temporary (docs/TEMPORARY.md): step 23's live checks of the embedded SSH client against a real
/// host, shared by the iPad simulator probe (`-PreiPadHostProbe`) and the Mac's opt-in test
/// (`PRE_LIVE_EMBEDDED=1`). Mirrors step 22's Mac checks: unknown and changed host keys, refused
/// and missing keys, a missing remote command, reconnect, a busy mismatch held by an open session,
/// idle upgrade and cancel. Scenario names match `recovery.json`, so the observed error kinds can
/// be compared with what OpenSSH produced on the Mac. Stops every `pre-server` of the account.
@MainActor
public enum EmbeddedHostChecks {
    public struct Host: Codable, Sendable {
        public var name: String
        public var user: String
        public var host: String
        public var port: Int
        /// `Darwin/arm64` or `Linux/x86_64`.
        public var platform: String

        public init(name: String, user: String, host: String, port: Int = 22, platform: String) {
            self.name = name
            self.user = user
            self.host = host
            self.port = port
            self.platform = platform
        }
    }

    public struct Check: Codable, Sendable {
        public var name: String
        public var ok: Bool
        public var detail: String
    }

    public struct Report: Codable, Sendable {
        public var host: String
        public var checks: [Check] = []
        /// Scenario name from `recovery.json` → the error kind observed.
        public var scenarios: [String: String] = [:]
        public var offeredFingerprints: [String] = []
        public var platform: String?
        public var release: String?
        public var version: String?
        public var capabilities: [String]?
        public var ok: Bool { checks.allSatisfy(\.ok) }
    }

    /// `unknownHostKey`, `hostIdentity`, … as `recovery.json` names them.
    public static func kind(_ error: ServerConnectError) -> String {
        switch error {
        case .unknownHostKey: "unknownHostKey"
        case .hostIdentity: "hostIdentity"
        case .authentication: "authentication"
        case .unsupportedPlatform: "unsupportedPlatform"
        case .incompatible: "incompatible"
        case .damagedArtifact: "damagedArtifact"
        case .serverFailed: "serverFailed"
        case .busy: "busy"
        case .uncertain: "uncertain"
        case .network: "network"
        case .stalled: "stalled"
        case .uploadTimedOut: "uploadTimedOut"
        case .closed: "closed"
        }
    }

    static func controller(_ destination: EmbeddedSSHDestination, _ artifacts: ServerArtifacts,
                           workspace: Identity<Workspace> = .init()) -> ReconnectController<HostConnection> {
        let owner = Owner()
        let controller = ReconnectController<HostConnection>(
            connect: {
                let connection = try await HostConnection.open(over: EmbeddedSSHTransport(destination), artifacts: artifacts, workspace: workspace)
                connection.onClose = { detail in owner.controller?.connectionLost(HostConnectionError.closed(detail)) }
                return connection
            },
            discard: { $0.onClose = nil; $0.close() },
            classify: { error in
                if let error = error as? ServerConnectError { return error }
                if case HostConnectionError.closed(let detail) = error { return .closed(detail) }
                return .incompatible("\(error)")
            })
        owner.controller = controller
        return controller
    }

    @MainActor
    private final class Owner {
        weak var controller: ReconnectController<HostConnection>?
    }

    static func settle(_ controller: ReconnectController<HostConnection>, seconds: Double = 40) async -> ReconnectController<HostConnection>.State {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if case .connecting = controller.state { try? await Task.sleep(for: .milliseconds(50)); continue }
            return controller.state
        }
        return controller.state
    }

    static func drop(_ controller: ReconnectController<HostConnection>) {
        if let connection = controller.connection { connection.onClose = nil; connection.close() }
        controller.cancel()
    }

    static func stateError(_ state: ReconnectController<HostConnection>.State) -> ServerConnectError? {
        switch state {
        case .stopped(let error), .needsRetry(let error), .waiting(_, _, let error): error
        default: nil
        }
    }

    /// Run every check against `host`. `trusted` is a scratch known-hosts file the checks own;
    /// `variant` is another build of `artifacts` (different digests) for the busy mismatch.
    public static func run(_ host: Host, key: SSHClientKey, artifacts: ServerArtifacts, variant: ServerArtifacts,
                           scratch: URL, log: @escaping (String) -> Void) async -> Report {
        var report = Report(host: host.name)
        func check(_ name: String, _ ok: Bool, _ detail: String) {
            report.checks.append(Check(name: name, ok: ok, detail: detail))
            log("[\(host.name)] \(ok ? "PASS" : "FAIL") \(name): \(detail)")
        }
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let trusted = KnownHostsFile(url: scratch.appending(path: "known_hosts_\(host.name)"))
        try? FileManager.default.removeItem(at: trusted.url)
        func destination(key: SSHClientKey? = key, trusted: KnownHostsFile = trusted, port: Int? = nil) -> EmbeddedSSHDestination {
            EmbeddedSSHDestination(user: host.user, host: host.host, port: port ?? host.port, key: key, trustedKeys: trusted)
        }
        let clock = ContinuousClock()

        // Unknown key: refused before any credential, then fetched for the person to check.
        let unknown = controller(destination(), artifacts)
        unknown.start()
        let unknownState = await settle(unknown)
        let unknownKind = stateError(unknownState).map(kind) ?? "\(unknownState)"
        report.scenarios["unknown host key"] = unknownKind
        check("unknown host key stops", unknownKind == "unknownHostKey" && isStopped(unknownState), "\(unknownState)")
        do {
            let offer = try await EmbeddedSSHTransport.fetchHostKey(user: host.user, host: host.host, port: host.port)
            report.offeredFingerprints = offer.fingerprints
            try trusted.trust(offer)
            check("fetch and trust host key", true, offer.fingerprints.joined(separator: ", "))
        } catch {
            check("fetch and trust host key", false, "\(error)")
            return report
        }

        // Changed key: another key filed under this host's name in Pre's file.
        let wrongTrusted = KnownHostsFile(url: scratch.appending(path: "known_hosts_wrong_\(host.name)"))
        let impostor = SSHClientKey(Curve25519.Signing.PrivateKey()).publicKeyLine.split(separator: " ")
        try? Data("\(HostAddress.keyName(host.host, port: host.port)) \(impostor[0]) \(impostor[1])\n".utf8).write(to: wrongTrusted.url)
        let changed = controller(destination(trusted: wrongTrusted), artifacts)
        changed.start()
        let changedState = await settle(changed)
        let changedKind = stateError(changedState).map(kind) ?? "\(changedState)"
        report.scenarios["changed host key"] = changedKind
        check("changed host key fails closed", changedKind == "hostIdentity" && isStopped(changedState), "\(changedState)")

        // Refused and missing keys stop without retrying.
        let refused = controller(destination(key: SSHClientKey(Curve25519.Signing.PrivateKey())), artifacts)
        refused.start()
        let refusedState = await settle(refused)
        let refusedKind = stateError(refusedState).map(kind) ?? "\(refusedState)"
        report.scenarios["key refused"] = refusedKind
        check("refused key stops", refusedKind == "authentication" && isStopped(refusedState), "\(refusedState)")
        let missing = controller(destination(key: nil), artifacts)
        missing.start()
        let missingState = await settle(missing)
        check("missing key stops", stateError(missingState).map(kind) == "authentication" && isStopped(missingState), "\(missingState)")

        // A remote command that doesn't exist: its exit status, classified the shared way.
        let transport = EmbeddedSSHTransport(destination())
        let absent = await transport.run("/nonexistent/pre-check", input: Data(), limit: .seconds(30))
        if case .exited(let status) = absent.end {
            let absentKind = kind(.remoteExit(status, stderr: absent.stderr))
            report.scenarios["remote command missing"] = absentKind
            check("missing remote command", status == 127 && absentKind == "incompatible", "exit \(status): \(absent.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        } else {
            check("missing remote command", false, "\(absent.end)")
        }

        _ = await transport.run("pkill -x pre-server; sleep 0.5; true", input: Data(), limit: .seconds(30))
        func owners() async -> [String] {
            await transport.run("pgrep -f \"^[^ ]*/pre-server serve$\"; true", input: Data(), limit: .seconds(30))
                .stdout.split(separator: "\n").map(String.init)
        }

        // Connect (installing when needed), then lose the session: reconnects to the same owner.
        let a = controller(destination(), artifacts)
        var start = clock.now
        a.start()
        let aState = await settle(a, seconds: 120)
        guard aState == .connected, let info = a.connection?.info else {
            check("connect", false, "\(aState)")
            return report
        }
        report.scenarios["ready"] = "ready"
        report.platform = a.connection?.artifact?.platform.description
        report.release = info.release
        report.version = info.version
        report.capabilities = info.capabilities.map { "\($0)" }
        check("connect", report.platform == host.platform,
              "\(clock.now - start) · \(report.platform ?? "?") · \(info.release) pid \(info.pid) · capabilities \(info.capabilities)")
        _ = await transport.run("pkill -f \"pre-server bridge\"; true", input: Data(), limit: .seconds(30))
        start = clock.now
        try? await Task.sleep(for: .milliseconds(200))
        let again = await settle(a)
        check("reconnect after losing the session", again == .connected && a.connection?.info?.pid == info.pid,
              "\(again) pid \(a.connection?.info?.pid ?? -1) in \(clock.now - start)")

        // Busy mismatch: A's open session holds the owner; B waits for Retry; nothing replaced.
        let b = controller(destination(), variant)
        b.start()
        let bState = await settle(b)
        if case .needsRetry(.busy(let owner, _)) = bState {
            report.scenarios["busy other release"] = "busy"
            check("busy other release waits for Retry", owner.pid == info.pid && owner.sessions >= 1,
                  "owner \(owner.release) pid \(owner.pid) sessions \(owner.sessions)")
        } else {
            report.scenarios["busy other release"] = stateError(bState).map(kind) ?? "\(bState)"
            check("busy other release waits for Retry", false, "\(bState)")
        }
        var stillAnswers = false
        if case .runs = try? await a.connection?.call(.runs) { stillAnswers = true }
        let during = await owners()
        check("held session still answers, one owner", stillAnswers && during == [String(info.pid)], "owners \(during)")

        // Idle upgrade once A disconnects, through Retry.
        drop(a)
        try? await Task.sleep(for: .milliseconds(300))
        start = clock.now
        b.retry()
        let upgradedState = await settle(b, seconds: 120)
        let upgraded = b.connection?.info
        let after = await owners()
        check("idle upgrade through Retry", upgradedState == .connected && upgraded.map { $0.pid != info.pid && $0.release != info.release } == true
              && after == upgraded.map { [String($0.pid)] }, "\(upgradedState) in \(clock.now - start) to \(upgraded?.release ?? "?") pid \(upgraded?.pid ?? -1); owners \(after)")
        drop(b)

        // Cancel during an attempt ends it at once.
        try? await Task.sleep(for: .milliseconds(300))
        let c = controller(destination(), artifacts)
        c.start()
        try? await Task.sleep(for: .milliseconds(40))
        c.cancel()
        try? await Task.sleep(for: .milliseconds(500))
        let leftover = await transport.run("pgrep -f \"\(ServerBootstrap.probePrefix)\" | grep -v $$; true", input: Data(), limit: .seconds(30))
        check("cancel ends the attempt", c.state == .cancelled, "\(c.state); bootstrap shells left: \(leftover.stdout.split(separator: "\n").count)")
        drop(c)

        // Leave the packaged release installed and running nowhere.
        let restore = controller(destination(), artifacts)
        restore.start()
        let restored = await settle(restore, seconds: 120)
        check("downgrade back to the packaged release", restored == .connected, "\(restored)")
        drop(restore)
        if let release = variant.manifest.artifacts.first(where: { $0.platform.description == host.platform })?.release {
            _ = await transport.run("pkill -x pre-server; rm -rf .pre/server/versions/\(release); true", input: Data(), limit: .seconds(30))
        }
        return report
    }

    /// Host-independent network failures: a refused port, an unroutable address, an unknown name.
    public static func network(user: String, refusedHost: String, key: SSHClientKey, artifacts: ServerArtifacts,
                               scratch: URL, log: @escaping (String) -> Void) async -> Report {
        var report = Report(host: "network")
        let trusted = KnownHostsFile(url: scratch.appending(path: "known_hosts_network"))
        for (name, host, port) in [("connection refused", refusedHost, 1), ("connect timeout", "10.255.255.1", 22),
                                   ("name not resolved", "nonexistent.invalid", 22)] {
            let controller = controller(EmbeddedSSHDestination(user: user, host: host, port: port, key: key, trustedKeys: trusted), artifacts)
            controller.start()
            let state = await settle(controller, seconds: 30)
            controller.cancel()
            let observed = stateError(state).map(kind) ?? "\(state)"
            report.scenarios[name] = observed
            var waiting = false
            if case .waiting = state { waiting = true }
            let detail = stateError(state)?.description ?? "\(state)"
            report.checks.append(Check(name: name, ok: observed == "network" && waiting, detail: detail))
            log("[network] \(observed == "network" && waiting ? "PASS" : "FAIL") \(name): \(detail)")
        }
        return report
    }

    private static func isStopped(_ state: ReconnectController<HostConnection>.State) -> Bool {
        if case .stopped = state { return true }
        return false
    }
}
