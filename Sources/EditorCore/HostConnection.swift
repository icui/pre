import Foundation

/// Where to reach Pre Server over SSH. Host keys come only from `knownHostsFile`; the user's
/// own `~/.ssh/config` and known hosts are not read.
public struct SSHDestination: Equatable, Sendable {
    public var user: String
    public var host: String
    public var port: Int
    public var identityFile: String
    public var knownHostsFile: String
    /// Absolute path of `pre-server` on the host.
    public var serverPath: String

    public init(user: String, host: String, port: Int = 22, identityFile: String, knownHostsFile: String, serverPath: String) {
        self.user = user
        self.host = host
        self.port = port
        self.identityFile = identityFile
        self.knownHostsFile = knownHostsFile
        self.serverPath = serverPath
    }

    /// `ssh` arguments that refuse unknown or changed host keys, never prompt and forward nothing.
    public var arguments: [String] {
        [
            "-F", "/dev/null", "-T", "-x", "-a",
            "-o", "BatchMode=yes",
            "-o", "IdentitiesOnly=yes", "-i", identityFile,
            // ssh splits this option's value on whitespace (it takes several files) unless quoted.
            "-o", "UserKnownHostsFile=\"\(knownHostsFile)\"", "-o", "GlobalKnownHostsFile=/dev/null",
            "-o", "StrictHostKeyChecking=yes", "-o", "UpdateHostKeys=no",
            "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15",
            "-p", String(port), "\(user)@\(host)",
            "--", Self.quoted(serverPath) + " bridge"
        ]
    }

    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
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
    public var onEvent: ((ProcessRunID, ExecutionEvent) -> Void)?
    /// Called once when the SSH process ends, with its last error output.
    public var onClose: ((String) -> Void)?

    private var process: ProcessRun?
    private var buffer = Data()
    private var stderr = Data()
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<ServerMessage.Reply, Error>] = [:]

    private init() {}

    public static func open(_ destination: SSHDestination, workspace: Identity<Workspace>) async throws -> HostConnection {
        let connection = HostConnection()
        let request = ProcessRequest(executable: "/usr/bin/ssh", arguments: destination.arguments,
                                     keepsStdinOpen: true, terminationGracePeriod: 1)
        connection.process = ProcessRunner.shared.startRaw(request) { [weak connection] stream, data in
            DispatchQueue.main.async { connection?.receive(stream, data) }
        } onFinished: { [weak connection] outcome in
            DispatchQueue.main.async { connection?.finished(outcome) }
        }
        let reply = try await connection.call(.hello(protocolVersion: ServerProtocol.version, workspace: workspace))
        guard case .hello(let info) = reply else {
            connection.close()
            throw HostConnectionError.unexpected("\(reply)")
        }
        connection.info = info
        return connection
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
        for line in LineCodec.takeLines(&buffer) where !line.isEmpty {
            guard let message = try? JSONDecoder().decode(ServerMessage.self, from: line) else { continue }
            switch message {
            case .reply(let id, let reply): pending.removeValue(forKey: id)?.resume(returning: reply)
            case .event(let run, let event): onEvent?(run, event)
            }
        }
    }

    private func finished(_ outcome: ProcessOutcome) {
        guard isOpen else { return }
        isOpen = false
        let detail = lastError.isEmpty ? "ssh ended: \(outcome)" : lastError
        for continuation in pending.values { continuation.resume(throwing: HostConnectionError.closed(detail)) }
        pending = [:]
        onClose?(detail)
    }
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
