import Foundation

/// Payload for a single run stream. PTY bytes have no separate stderr channel.
public enum ExecutionEvent: Codable, Equatable, Sendable {
    case output(ProcessStream, Data)
    case pty(Data)
    /// One encoded `AgentEvent` of a chat turn.
    case agent(Data)
    case finished(ProcessOutcome)
}
