import Foundation

/// Where to reach Pre Server over SSH: an alias from the user's own `~/.ssh/config` (its host
/// name, user, port, keys, jump hosts and known hosts apply) or a manual destination that reads
/// no SSH configuration. Either way Pre forces batch mode, strict host key checking and no
/// forwarding, and never writes to `~/.ssh` itself. A jump host (`ProxyJump`) runs with the
/// user's own configuration, so its checks are theirs; the destination is still verified strictly.
public struct SSHDestination: Equatable, Sendable {
    /// Which known-hosts files verify the host.
    public enum KnownHosts: Equatable, Sendable {
        /// The user's files (from their SSH configuration, or `~/.ssh/known_hosts` for a manual
        /// destination), the system's, then Pre's own file of keys trusted in Pre.
        case system(trusted: String)
        /// Only this file (tests and the localhost proof).
        case only(String)
    }

    public var address: HostAddress
    public var knownHosts: KnownHosts

    public init(address: HostAddress, knownHosts: KnownHosts) {
        self.address = address
        self.knownHosts = knownHosts
    }

    public init(user: String, host: String, port: Int = 22, identityFile: String, knownHostsFile: String) {
        self.init(address: .manual(user: user, host: host, port: port, identityFile: identityFile), knownHosts: .only(knownHostsFile))
    }

    /// `ssh` arguments that refuse unknown or changed host keys, never prompt and forward nothing,
    /// then run `command` (one of `ServerBootstrap`'s) through the account's login shell. ssh keeps
    /// the first value it sees for an option, so `overrides` win over everything after them.
    public func arguments(running command: String, overrides: [String] = []) -> [String] {
        var arguments: [String] = []
        if case .alias = address {} else { arguments += ["-F", "/dev/null"] }
        arguments += overrides
        arguments += [
            "-T", "-x", "-a",
            "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=yes", "-o", "UpdateHostKeys=no",
            "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15",
            // From an alias's configuration: no forwards, local commands or remote command, and
            // never use a shared connection: reusing one would skip this host key check.
            "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no", "-o", "RemoteCommand=none",
            "-o", "ControlMaster=no", "-o", "ControlPath=none"
        ]
        // ssh splits these options' values on whitespace (they take several files) unless quoted.
        switch knownHosts {
        case .only(let file):
            arguments += ["-o", "UserKnownHostsFile=\"\(file)\"", "-o", "GlobalKnownHostsFile=/dev/null"]
        case .system(let trusted):
            arguments += ["-o", "GlobalKnownHostsFile=\"/etc/ssh/ssh_known_hosts\" \"/etc/ssh/ssh_known_hosts2\" \"\(trusted)\""]
        }
        switch address {
        case .alias(let alias):
            arguments += ["--", alias]
        case .manual(let user, let host, let port, let identityFile):
            arguments += ["-o", "IdentitiesOnly=yes", "-i", identityFile, "-p", String(port), "--", "\(user)@\(host)"]
        case .device(let user, let host, let port):
            // An iPad's own key; `validate` refuses it on the Mac.
            arguments += ["-o", "IdentitiesOnly=yes", "-o", "IdentityFile=none", "-p", String(port), "--", "\(user)@\(host)"]
        }
        return arguments + [command]
    }

    /// Refuse what ssh would misread or silently replace. ssh quietly falls back to `~/.ssh/id_*`
    /// when the `-i` file is missing (observed with OpenSSH on macOS 26), so a manual destination's
    /// missing key is refused here instead.
    public func validate() throws {
        switch address {
        case .alias(let alias):
            guard HostAddress.isSafeName(alias) else { throw ServerConnectError.incompatible("“\(alias)” isn't a usable SSH alias.") }
        case .manual(let user, let host, let port, let identityFile):
            guard HostAddress.isSafeName(user), HostAddress.isSafeName(host), (1...65535).contains(port) else {
                throw ServerConnectError.incompatible("\(user)@\(host):\(port) isn't a usable SSH destination.")
            }
            guard FileManager.default.isReadableFile(atPath: identityFile) else {
                throw ServerConnectError.authentication("The SSH key \(identityFile) is missing or unreadable.")
            }
        case .device:
            throw ServerConnectError.authentication("This host signs in with an iPad's own key, which this Mac doesn't have.")
        }
    }

    /// A known-hosts file for this Mac made from its own `/etc/ssh` host keys, which is how a
    /// localhost connection verifies the server without trusting the first answer.
    public static func writeLocalhostKnownHosts(to url: URL, keysIn folder: URL = URL(fileURLWithPath: "/etc/ssh")) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix("ssh_host_") && $0.hasSuffix("_key.pub") }.sorted()
        let lines = try names.map { name -> String in
            let fields = try String(contentsOf: folder.appending(path: name), encoding: .utf8).split(separator: " ")
            guard fields.count >= 2 else { throw HostConnectionError.closed("unreadable host key \(name)") }
            return "localhost,127.0.0.1,::1 \(fields[0]) \(fields[1])"
        }
        guard !lines.isEmpty else { throw HostConnectionError.closed("no host keys in \(folder.path)") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url, options: .atomic)
    }
}

/// The Mac's transport: one `/usr/bin/ssh` process per command, with `destination`'s arguments.
@MainActor
public struct OpenSSHTransport: ServerTransport {
    public let destination: SSHDestination

    public init(_ destination: SSHDestination) {
        self.destination = destination
    }

    public func validate() throws {
        try destination.validate()
    }

    public func start(_ command: String, onEvent: @escaping @MainActor (ServerChannelEvent) -> Void) -> any ServerChannel {
        OpenSSHChannel(destination.arguments(running: command), onEvent: onEvent)
    }

    public func run(_ command: String, input: Data, limit: Duration) async -> ServerCommandOutput {
        let request = ProcessRequest(executable: "/usr/bin/ssh", arguments: destination.arguments(running: command),
                                     stdin: input, terminationGracePeriod: 1)
        let seconds = Double(limit.components.seconds) + Double(limit.components.attoseconds) / 1e18
        let output = await ProcessRunner.shared.run(request, timeout: seconds)
        let end: ServerChannelEnd = switch output.outcome {
        case .exited(255): .failed(.ssh(exitStatus: 255, stderr: output.stderrText))
        case .exited(let status): .exited(status)
        // The timeout, or the caller's cancellation (which the caller checks first).
        case .cancelled: .failed(.stalled("the command took longer than \(Int(seconds)) s"))
        default: .failed(.closed("ssh ended: \(output.outcome)"))
        }
        return ServerCommandOutput(stdout: output.stdoutText, stderr: output.stderrText, end: end)
    }
}

@MainActor
private final class OpenSSHChannel: ServerChannel {
    private var process: ProcessRun?
    private var stderr = Data()

    init(_ arguments: [String], onEvent: @escaping @MainActor (ServerChannelEvent) -> Void) {
        let request = ProcessRequest(executable: "/usr/bin/ssh", arguments: arguments, keepsStdinOpen: true, terminationGracePeriod: 1)
        process = ProcessRunner.shared.startRaw(request) { [weak self] stream, data in
            DispatchQueue.main.async {
                if stream == .stdout {
                    onEvent(.stdout(data))
                } else {
                    self?.stderr.append(data)
                    onEvent(.stderr(data))
                }
            }
        } onFinished: { [weak self] outcome in
            DispatchQueue.main.async {
                let stderr = String(decoding: self?.stderr ?? Data(), as: UTF8.self)
                switch outcome {
                case .exited(255): onEvent(.end(.failed(.ssh(exitStatus: 255, stderr: stderr))))
                case .exited(let status): onEvent(.end(.exited(status)))
                case .cancelled: onEvent(.end(.closed))
                default: onEvent(.end(.failed(.closed("ssh ended: \(outcome)"))))
                }
            }
        }
    }

    func write(_ data: Data) {
        process?.writeStdin(data)
    }

    func close() {
        process?.cancel()
    }
}

extension HostConnection {
    /// Connect over the Mac's own `ssh`.
    public static func open(_ destination: SSHDestination, artifacts: ServerArtifacts, workspace: Identity<Workspace>,
                            policy: ReconnectPolicy = .init(),
                            progress: @escaping (Stage) -> Void = { _ in }) async throws -> HostConnection {
        try await open(over: OpenSSHTransport(destination), artifacts: artifacts, workspace: workspace, policy: policy, progress: progress)
    }
}

extension ServerInstaller {
    public static func install(_ artifact: ServerArtifact, data: Data, to destination: SSHDestination) async throws {
        try await install(artifact, data: data, over: OpenSSHTransport(destination))
    }
}

/// What one transfer did, for the person and for timing records.
public struct HostTransferReport: Equatable, Sendable {
    /// Bundle bytes sent (0 when the host already had every object).
    public let bytes: Int
    public let project: HostProject
}

extension HostConnection {
    /// Send the baseline's objects the host's checkout of this workspace doesn't have yet and
    /// import them there, making the checkout (named after `project`) the first time.
    public func send(_ baseline: GitBaseline, project: String, root: URL) async throws -> HostTransferReport {
        guard case .commits(let haves) = try await call(.haves) else { throw HostConnectionError.unexpected("haves") }
        let bundle = try await GitTransfer.bundle(baseline, excluding: haves, root: root) ?? Data()
        let transfer = UUID()
        var offset = 0
        while offset < bundle.count {
            let end = min(offset + ServerProtocol.maxChunk, bundle.count)
            try await call(.upload(transfer: transfer, chunk: bundle.subdata(in: offset..<end)))
            offset = end
        }
        guard case .project(let host) = try await call(.importSnapshot(transfer: transfer, baseline: baseline, size: bundle.count,
                                                                       project: project)) else {
            throw HostConnectionError.unexpected("importSnapshot")
        }
        return HostTransferReport(bytes: bundle.count, project: host)
    }

    /// Rebuild a sent baseline in a new isolated worktree on the host, verified there.
    /// Returns the worktree's path on the host.
    public func prepare(_ worktree: Worktree, baseline: GitBaseline) async throws -> String {
        guard case .prepared(let path) = try await call(.prepare(worktree: worktree, snapshot: baseline.snapshot)) else {
            throw HostConnectionError.unexpected("prepare")
        }
        return path
    }

    /// Fetch the run's captured result and import it locally under `refs/pre/results/<run>`.
    public func retrieveResult(_ run: ProcessRunID, root: URL) async throws -> RunResult {
        guard case .result(let result) = try await call(.retrieve(run: run)) else { throw HostConnectionError.unexpected("retrieve") }
        try await SnapshotTransfer.importResult(result, run: run, root: root)
        return result
    }
}
