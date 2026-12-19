import Foundation
import PreCore

/// How a client reaches a host's account to run `ServerBootstrap`'s commands: the Mac runs
/// `/usr/bin/ssh`, the iPad an embedded SSH client. `HostConnection` speaks the bootstrap and the
/// server protocol over either, so both clients connect, install and recover the same way.
@MainActor
public protocol ServerTransport {
    /// Refuse what can't work before connecting (unusable names, a missing key).
    func validate() throws
    /// Run `command` with standard input open. Events arrive on the main actor in order, ending
    /// with exactly one `.end`.
    func start(_ command: String, onEvent: @escaping @MainActor (ServerChannelEvent) -> Void) -> any ServerChannel
    /// Run `command` with `input` on standard input to completion, within `limit`.
    func run(_ command: String, input: Data, limit: Duration) async -> ServerCommandOutput
}

/// One running remote command.
@MainActor
public protocol ServerChannel: AnyObject {
    func write(_ data: Data)
    /// End the command's session. Its `.end` follows as `.closed` unless it already ended.
    func close()
}

public enum ServerChannelEvent: Sendable {
    case stdout(Data)
    case stderr(Data)
    case end(ServerChannelEnd)
}

public enum ServerChannelEnd: Equatable, Sendable {
    /// The remote command exited with this status.
    case exited(Int32)
    /// The transport failed before or while running it: connection, host key, authentication or
    /// a lost link, already classified.
    case failed(ServerConnectError)
    /// Closed from this side.
    case closed
}

public struct ServerCommandOutput: Equatable, Sendable {
    public var stdout: String
    public var stderr: String
    public var end: ServerChannelEnd

    public init(stdout: String, stderr: String, end: ServerChannelEnd) {
        self.stdout = stdout
        self.stderr = stderr
        self.end = end
    }
}
