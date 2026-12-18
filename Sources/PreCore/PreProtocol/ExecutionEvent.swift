import Foundation

/// Payload for a single run stream. PTY bytes have no separate stderr channel.
public enum ExecutionEvent: Codable, Equatable, Sendable {
    case output(ProcessStream, Data)
    case pty(Data)
    case finished(ProcessOutcome)
}
