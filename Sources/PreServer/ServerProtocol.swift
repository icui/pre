import Foundation
import PreExecution

/// Newline-delimited JSON over the owner socket (and the bridge's standard input and output).
/// The operation set is closed: run management only, no file reads, writes or listings.
public enum ServerProtocol {
    public static let version = 1
    public static let serverVersion = "0.1.0-dev"
}

/// One connection is one session for one workspace. `hello` binds it; every later request
/// is checked against that workspace.
public struct ServerRequest: Codable, Equatable, Sendable {
    public let id: Int
    public let op: Operation

    public enum Operation: Codable, Equatable, Sendable {
        case hello(protocolVersion: Int, workspace: Identity<Workspace>)
        /// Start a noninteractive task. `argv[0]` must be an absolute executable path.
        case start(worktree: Worktree, argv: [String])
        /// Runs in this session's workspace.
        case runs
        /// Replay retained output, then stream live events for this run on this connection.
        case attach(run: ProcessRunID)
        case detach(run: ProcessRunID)
        case stop(run: ProcessRunID)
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
}

public struct RunInfo: Codable, Equatable, Sendable {
    public let run: ExecutionRun
    public let outcome: ProcessOutcome?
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
}

public enum ServerMessage: Codable, Equatable, Sendable {
    case reply(id: Int, reply: Reply)
    case event(run: ProcessRunID, event: ExecutionEvent)

    public enum Reply: Codable, Equatable, Sendable {
        case hello(info: ServerInfo)
        case run(info: RunInfo)
        case runs(list: [RunInfo])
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
        while let newline = buffer.firstIndex(of: 0x0A) {
            lines.append(buffer[buffer.startIndex..<newline])
            buffer = Data(buffer[buffer.index(after: newline)...])
        }
        return lines
    }
}
