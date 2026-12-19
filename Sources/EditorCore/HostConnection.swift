import CryptoKit
import Foundation

/// Where to reach Pre Server over SSH: an alias from the user's own `~/.ssh/config` (its host
/// name, user, port, keys, jump hosts and known hosts apply) or a manual destination that reads
/// no SSH configuration. Either way Pre forces batch mode, strict host key checking and no
/// forwarding, and never writes to `~/.ssh` itself. A jump host (`ProxyJump`) runs with the
/// user's own configuration, so its checks are theirs; the destination is still verified strictly.
public struct SSHDestination: Equatable, Sendable {
    public enum Address: Codable, Hashable, Sendable {
        case alias(String)
        case manual(user: String, host: String, port: Int, identityFile: String)
    }

    /// Which known-hosts files verify the host.
    public enum KnownHosts: Equatable, Sendable {
        /// The user's files (from their SSH configuration, or `~/.ssh/known_hosts` for a manual
        /// destination), the system's, then Pre's own file of keys trusted in Pre.
        case system(trusted: String)
        /// Only this file (tests and the localhost proof).
        case only(String)
    }

    public var address: Address
    public var knownHosts: KnownHosts

    public init(address: Address, knownHosts: KnownHosts) {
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
        if case .manual = address { arguments += ["-F", "/dev/null"] }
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
        }
        return arguments + [command]
    }

    /// Refuse what ssh would misread or silently replace. ssh quietly falls back to `~/.ssh/id_*`
    /// when the `-i` file is missing (observed with OpenSSH on macOS 26), so a manual destination's
    /// missing key is refused here instead.
    public func validate() throws {
        switch address {
        case .alias(let alias):
            guard Self.isSafeName(alias) else { throw ServerConnectError.incompatible("“\(alias)” isn't a usable SSH alias.") }
        case .manual(let user, let host, let port, let identityFile):
            guard Self.isSafeName(user), Self.isSafeName(host), (1...65535).contains(port) else {
                throw ServerConnectError.incompatible("\(user)@\(host):\(port) isn't a usable SSH destination.")
            }
            guard FileManager.default.isReadableFile(atPath: identityFile) else {
                throw ServerConnectError.authentication("The SSH key \(identityFile) is missing or unreadable.")
            }
        }
    }

    /// Letters, digits and `. _ - @ : % + [ ]`, not starting with `-`: never an ssh option or a
    /// shell word.
    public static func isSafeName(_ text: String) -> Bool {
        guard let first = text.utf8.first, first != UInt8(ascii: "-") else { return false }
        return text.utf8.allSatisfy { byte in
            ServerManifest.isSafeByte(byte) || "@:%+[]".utf8.contains(byte)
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

public enum HostConnectionError: Error, Equatable, LocalizedError {
    case closed(String)
    case failure(ServerFailure)
    case unexpected(String)

    public var errorDescription: String? {
        switch self {
        case .closed(let detail): "The connection to Pre Server closed. \(detail)"
        case .failure(let failure): "Pre Server refused: \(failure)"
        case .unexpected(let detail): "Unexpected reply from Pre Server: \(detail)"
        }
    }
}

/// One SSH session to Pre Server, bound to one workspace. Closing it (or losing the network)
/// leaves the server and its runs alive; a new connection reattaches by run ID.
@MainActor
public final class HostConnection {
    public private(set) var bytesSent = 0
    public private(set) var bytesReceived = 0
    public private(set) var isOpen = true
    public private(set) var info: ServerInfo?
    /// The installed server this connection runs: its platform and release.
    public private(set) var artifact: ServerArtifact?
    public var onEvent: ((ProcessRunID, ExecutionEvent) -> Void)?
    /// Called once when the SSH process ends, with its last error output.
    public var onClose: ((String) -> Void)?

    /// Stages of `open`, for progress text.
    public enum Stage: Equatable, Sendable {
        case connecting
        case installing(ServerArtifact)
        case starting
    }

    private enum Phase {
        case probe(skipped: Int)
        case activation
        case stream
    }

    private var process: ProcessRun?
    private var phase = Phase.probe(skipped: 0)
    private var manifest: ServerManifest?
    private var bootstrap: CheckedContinuation<ServerBootstrap.Probe, Error>?
    private var stalled = false
    private var buffer = Data()
    private var stderr = Data()
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<ServerMessage.Reply, Error>] = [:]

    private init() {}

    /// Connect, installing the matching packaged server first when the host lacks it, and greet
    /// for `workspace`. Throws `ServerConnectError`; see `ReconnectController` for what to do next.
    public static func open(_ destination: SSHDestination, artifacts: ServerArtifacts, workspace: Identity<Workspace>,
                            policy: ReconnectPolicy = .init(),
                            progress: @escaping (Stage) -> Void = { _ in }) async throws -> HostConnection {
        try destination.validate()
        var installed = false
        while true {
            try Task.checkCancellation()
            progress(.connecting)
            let connection = HostConnection()
            switch try await connection.bootstrap(destination, manifest: artifacts.manifest, stall: policy.stallTimeout) {
            case .unsupported(let platform):
                throw ServerConnectError.unsupportedPlatform(platform)
            case .missing(let artifact, _):
                guard !installed else {
                    throw ServerConnectError.damagedArtifact("the host's copy for \(artifact.platform) still differs after installing it")
                }
                try Task.checkCancellation()
                progress(.installing(artifact))
                try await ServerInstaller.install(artifact, data: try artifacts.data(for: artifact), to: destination)
                installed = true
            case .installed(let artifact):
                try Task.checkCancellation()
                progress(.starting)
                try await connection.greet(workspace, expecting: artifact, stall: policy.stallTimeout)
                connection.artifact = artifact
                return connection
            }
        }
    }

    /// Run the probe command; for an installed copy, wait for the bridge's activation report too.
    private func bootstrap(_ destination: SSHDestination, manifest: ServerManifest, stall: Duration) async throws -> ServerBootstrap.Probe {
        self.manifest = manifest
        let request = ProcessRequest(executable: "/usr/bin/ssh",
                                     arguments: destination.arguments(running: ServerBootstrap.connectCommand(manifest)),
                                     keepsStdinOpen: true, terminationGracePeriod: 1)
        process = ProcessRunner.shared.startRaw(request) { [weak self] stream, data in
            DispatchQueue.main.async { self?.receive(stream, data) }
        } onFinished: { [weak self] outcome in
            DispatchQueue.main.async { self?.finished(outcome) }
        }
        let watchdog = Task { [weak self] in
            try await Task.sleep(for: stall)
            self?.stall()
        }
        defer { watchdog.cancel() }
        // Cancel ends ssh at once instead of waiting for a reply or the stall limit.
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { bootstrap = $0 }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelAttempt() }
        }
    }

    private func cancelAttempt() {
        resumeBootstrap(throwing: CancellationError())
        close()
    }

    private func greet(_ workspace: Identity<Workspace>, expecting artifact: ServerArtifact, stall: Duration) async throws {
        let watchdog = Task { [weak self] in
            try await Task.sleep(for: stall)
            self?.stall()
        }
        defer { watchdog.cancel() }
        let reply: ServerMessage.Reply
        do {
            reply = try await withTaskCancellationHandler {
                try await call(.hello(protocolVersion: ServerProtocol.version, workspace: workspace))
            } onCancel: {
                Task { @MainActor [weak self] in self?.close() }
            }
        } catch {
            close()
            if Task.isCancelled { throw CancellationError() }
            if case HostConnectionError.failure(.unsupportedProtocol) = error {
                throw ServerConnectError.incompatible("the server speaks another protocol version")
            }
            if case HostConnectionError.closed(let detail) = error {
                throw stalled ? ServerConnectError.stalled("no greeting from the server") : ServerConnectError.closed(detail)
            }
            throw ServerConnectError.incompatible(error.localizedDescription)
        }
        guard case .hello(let info) = reply, info.release == artifact.release else {
            close()
            throw ServerConnectError.incompatible("the server greeted as another release")
        }
        self.info = info
    }

    private func stall() {
        guard isOpen, bootstrap != nil || !pending.isEmpty else { return }
        stalled = true
        resumeBootstrap(throwing: ServerConnectError.stalled("no answer from the host within the time limit"))
        close()
    }

    private func resumeBootstrap(with probe: ServerBootstrap.Probe) {
        bootstrap?.resume(returning: probe)
        bootstrap = nil
    }

    private func resumeBootstrap(throwing error: Error) {
        bootstrap?.resume(throwing: error)
        bootstrap = nil
    }

    /// Send one request and wait for its reply. A failure reply throws.
    @discardableResult
    public func call(_ op: ServerRequest.Operation) async throws -> ServerMessage.Reply {
        guard isOpen, let process else { throw HostConnectionError.closed(lastError) }
        nextID += 1
        let id = nextID
        let line = try LineCodec.encode(ServerRequest(id: id, op: op))
        bytesSent += line.count
        let reply = try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            process.writeStdin(line)
        }
        if case .failure(let reason) = reply { throw HostConnectionError.failure(reason) }
        return reply
    }

    /// End the SSH session. Runs keep going on the host.
    public func close() {
        process?.cancel()
    }

    private var lastError: String {
        String(decoding: stderr.suffix(2000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func receive(_ stream: ProcessStream, _ data: Data) {
        guard stream == .stdout else { stderr.append(data); return }
        bytesReceived += data.count
        buffer.append(data)
        for line in LineCodec.takeLines(&buffer) {
            switch phase {
            case .probe(let skipped):
                let text = String(decoding: line, as: UTF8.self)
                guard text.hasPrefix(ServerBootstrap.probePrefix), let manifest else {
                    // A login script's output; only so much of it.
                    phase = .probe(skipped: skipped + 1)
                    if skipped >= 50 { fail(ServerConnectError.incompatible("no bootstrap reply from the host")) }
                    continue
                }
                do {
                    let probe = try ServerBootstrap.parseProbe(text, manifest: manifest)
                    if case .installed = probe { phase = .activation; probed = probe } else { resumeBootstrap(with: probe) }
                } catch { fail(error) }
            case .activation:
                guard let report = try? JSONDecoder().decode(ActivationReport.self, from: line) else {
                    fail(ServerConnectError.incompatible("unreadable activation report"))
                    return
                }
                if let error = ServerConnectError.activation(report) { fail(error); return }
                phase = .stream
                if let probed { resumeBootstrap(with: probed) }
            case .stream:
                guard !line.isEmpty, let message = try? JSONDecoder().decode(ServerMessage.self, from: line) else { continue }
                switch message {
                case .reply(let id, let reply): pending.removeValue(forKey: id)?.resume(returning: reply)
                case .event(let run, let event): onEvent?(run, event)
                }
            }
        }
    }

    private var probed: ServerBootstrap.Probe?

    private func fail(_ error: Error) {
        resumeBootstrap(throwing: error)
        close()
    }

    private func finished(_ outcome: ProcessOutcome) {
        guard isOpen else { return }
        isOpen = false
        if bootstrap != nil {
            let error: ServerConnectError
            if case .exited(let status) = outcome {
                error = status == 0 ? .incompatible("the host ended the session without a bootstrap reply")
                    : .ssh(exitStatus: status, stderr: lastError)
            } else {
                error = .closed("ssh ended: \(outcome)")
            }
            resumeBootstrap(throwing: error)
        }
        let detail = lastError.isEmpty ? "ssh ended: \(outcome)" : lastError
        for continuation in pending.values { continuation.resume(throwing: HostConnectionError.closed(detail)) }
        pending = [:]
        onClose?(detail)
    }
}

/// Uploads one packaged server through the bootstrap's install command.
public enum ServerInstaller {
    public static func install(_ artifact: ServerArtifact, data: Data, to destination: SSHDestination) async throws {
        try destination.validate()
        let request = ProcessRequest(executable: "/usr/bin/ssh",
                                     arguments: destination.arguments(running: ServerBootstrap.installCommand(artifact)),
                                     stdin: data, terminationGracePeriod: 1)
        // Generous for slow links; a stuck upload is cancelled and counts as a stall.
        let limit = 60 + TimeInterval(data.count) / (256 * 1024)
        let output = await ProcessRunner.shared.run(request, timeout: limit)
        // Cancelling the task ends the upload's ssh; nothing is installed from a partial upload.
        try Task.checkCancellation()
        switch output.outcome {
        case .exited(255):
            throw ServerConnectError.ssh(exitStatus: 255, stderr: output.stderrText)
        case .exited(let status):
            try ServerBootstrap.checkInstall(output.stdoutText, exitStatus: status, artifact: artifact)
        case .cancelled:
            throw ServerConnectError.stalled("uploading the server took longer than \(Int(limit)) s")
        default:
            throw ServerConnectError.closed("ssh ended: \(output.outcome)")
        }
    }
}

/// The packaged servers a client carries: `manifest.json` and one executable per supported
/// platform (`scripts/package-server.sh`).
public struct ServerArtifacts: Sendable {
    public let folder: URL
    public let manifest: ServerManifest

    public init(folder: URL, manifest: ServerManifest? = nil) throws {
        self.folder = folder
        if let manifest {
            self.manifest = manifest
        } else {
            self.manifest = try ServerManifest.decode(Data(contentsOf: folder.appending(path: ServerManifest.fileName)))
        }
    }

    /// The copy inside this app (`Contents/Resources/Server`).
    public static func bundled(_ bundle: Bundle = .main) throws -> ServerArtifacts {
        guard let resources = bundle.resourceURL else { throw ServerConnectError.damagedArtifact("this app has no resources folder") }
        return try ServerArtifacts(folder: resources.appending(path: "Server"))
    }

    /// The artifact's bytes, refused unless they match the manifest.
    public func data(for artifact: ServerArtifact) throws -> Data {
        let data = try Data(contentsOf: folder.appending(path: artifact.file))
        guard data.count == artifact.size, SHA256.hash(data: data).hexString == artifact.sha256 else {
            throw ServerConnectError.damagedArtifact("the packaged server for \(artifact.platform) doesn't match its manifest")
        }
        return data
    }
}

private extension SHA256.Digest {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}

extension HostConnection {
    /// Send the objects of `snapshot` the host doesn't already have and import them there.
    /// Returns the bundle size, or 0 when the host already held the snapshot.
    public func sendSnapshot(_ snapshot: CommitID, root: URL) async throws -> Int {
        guard case .commits(let haves) = try await call(.haves) else { throw HostConnectionError.unexpected("haves") }
        guard let bundle = try await SnapshotTransfer.bundle(snapshot, excluding: haves, root: root) else { return 0 }
        let transfer = UUID()
        var offset = 0
        while offset < bundle.count {
            let end = min(offset + ServerProtocol.maxChunk, bundle.count)
            try await call(.upload(transfer: transfer, chunk: bundle.subdata(in: offset..<end)))
            offset = end
        }
        try await call(.importSnapshot(transfer: transfer, snapshot: snapshot))
        return bundle.count
    }

    /// Fetch the run's captured result and import it locally under `refs/pre/results/<run>`.
    public func retrieveResult(_ run: ProcessRunID, root: URL) async throws -> RunResult {
        guard case .result(let result) = try await call(.retrieve(run: run)) else { throw HostConnectionError.unexpected("retrieve") }
        try await SnapshotTransfer.importResult(result, run: run, root: root)
        return result
    }
}
