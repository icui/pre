import Foundation

/// Newline-delimited JSON over the owner socket (and the bridge's standard input and output).
/// The operation set is closed: run management and Git snapshot exchange for this session's
/// workspace. There is no file read, write or listing.
public enum ServerProtocol {
    public static let version = 2
    public static let serverVersion = "0.2.0-dev"
    /// Largest `upload` chunk and `retrieve` bundle, so every line stays under the owner's 4 MB limit.
    public static let maxChunk = 1024 * 1024
}

/// A full Git object ID in lowercase hex.
public struct CommitID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let value: String

    public init(_ value: String) throws {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard [40, 64].contains(text.utf8.count), text.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else {
            throw ExecutionError.invalidPath(value)
        }
        self.value = text
    }

    public init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }

    public var description: String { value }
}

/// One connection is one session for one workspace. `hello` binds it; every later request
/// is checked against that workspace.
public struct ServerRequest: Codable, Equatable, Sendable {
    public let id: Int
    public let op: Operation

    public enum Operation: Codable, Equatable, Sendable {
        case hello(protocolVersion: Int, workspace: Identity<Workspace>)
        /// Snapshot and result commits the host already stores for this workspace, so the
        /// client can send only missing objects.
        case haves
        /// Append up to `ServerProtocol.maxChunk` bytes of a Git bundle to a pending transfer.
        case upload(transfer: UUID, chunk: Data)
        /// Verify and import a finished transfer. `snapshot` must be one of the bundle's refs.
        case importSnapshot(transfer: UUID, snapshot: CommitID)
        /// Check out an imported snapshot into a new isolated checkout for `worktree`.
        case prepare(worktree: Worktree, snapshot: CommitID)
        /// Start a noninteractive task in the worktree's prepared checkout. `argv[0]` must be
        /// an absolute executable path. A checkout holds at most one run.
        case start(worktree: Worktree, argv: [String])
        /// Runs in this session's workspace.
        case runs
        /// Replay retained output, then stream live events for this run on this connection.
        case attach(run: ProcessRunID)
        case detach(run: ProcessRunID)
        case stop(run: ProcessRunID)
        /// The result the host captured when the run ended, as a bundle relative to its snapshot.
        case retrieve(run: ProcessRunID)
    }

    public init(id: Int, op: Operation) {
        self.id = id
        self.op = op
    }
}

public struct ServerInfo: Codable, Equatable, Sendable {
    public let version: String
    public let protocolVersion: Int
    public let capabilities: [RunKind]
    public let pid: Int32

    public init(version: String, protocolVersion: Int, capabilities: [RunKind], pid: Int32) {
        self.version = version
        self.protocolVersion = protocolVersion
        self.capabilities = capabilities
        self.pid = pid
    }
}

public struct RunInfo: Codable, Equatable, Sendable {
    public let run: ExecutionRun
    public let outcome: ProcessOutcome?

    public init(run: ExecutionRun, outcome: ProcessOutcome?) {
        self.run = run
        self.outcome = outcome
    }
}

/// A run's captured result: a commit whose parent is the snapshot it started from.
public struct RunResult: Codable, Equatable, Sendable {
    public let snapshot: CommitID
    public let result: CommitID
    /// `git bundle` holding `result` and everything missing relative to `snapshot`.
    public let bundle: Data

    public init(snapshot: CommitID, result: CommitID, bundle: Data) {
        self.snapshot = snapshot
        self.result = result
        self.bundle = bundle
    }
}

public enum ServerFailure: Error, Codable, Equatable, Sendable {
    case helloRequired
    case alreadyGreeted
    case unsupportedProtocol(version: Int)
    /// A run that does not exist or belongs to another workspace. The two are indistinguishable.
    case unknownRun(run: ProcessRunID)
    case wrongWorkspace
    /// This connection already streams the run.
    case alreadyAttached(run: ProcessRunID)
    case unsupported(kind: RunKind)
    case invalidRequest(message: String)
    /// No prepared checkout for this worktree.
    case notPrepared
    /// The worktree already has a checkout or a run; a retried request never starts a second one.
    case worktreeInUse
    /// The run has not finished, or its result could not be captured.
    case noResult(message: String)
    case git(message: String)
}

public enum ServerMessage: Codable, Equatable, Sendable {
    case reply(id: Int, reply: Reply)
    case event(run: ProcessRunID, event: ExecutionEvent)

    public enum Reply: Codable, Equatable, Sendable {
        case hello(info: ServerInfo)
        case run(info: RunInfo)
        case runs(list: [RunInfo])
        case commits(list: [CommitID])
        case result(RunResult)
        case ok
        case failure(reason: ServerFailure)
    }
}

public enum LineCodec {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    /// Split complete lines off `buffer`, leaving any partial line behind.
    public static func takeLines(_ buffer: inout Data) -> [Data] {
        var lines: [Data] = []
        var start = buffer.startIndex
        while let newline = buffer[start...].firstIndex(of: 0x0A) {
            lines.append(buffer[start..<newline])
            start = buffer.index(after: newline)
        }
        if start > buffer.startIndex { buffer = Data(buffer[start...]) }
        return lines
    }
}
