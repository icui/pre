import Foundation

/// Unique identifier for a single process launch so a late exit from an earlier run
/// cannot overwrite a newer run's state.
public struct ProcessRunID: Codable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UUID

    public init(_ rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue.uuidString }
}

/// Output stream produced by a child process.
public enum ProcessStream: Codable, Equatable, Sendable {
    case stdout
    case stderr
}

/// Final outcome of a launched process.
public enum ProcessOutcome: Codable, Equatable, Sendable {
    case exited(Int32)
    case signaled(Int32)
    case cancelled
    case failedToLaunch(String)
    case exitStatusUnavailable(String)

    public var isSuccess: Bool { self == .exited(0) }
    public var isCancelled: Bool { self == .cancelled }

    public var exitCode: Int32? {
        if case .exited(let code) = self { return code }
        return nil
    }
}

/// Lifecycle state of a process run, exposed so smart-entry badges can reflect it.
public enum ProcessRunState: Codable, Equatable, Sendable {
    case running
    case finished(ProcessOutcome)

    public var isRunning: Bool { self == .running }

    public var outcome: ProcessOutcome? {
        if case .finished(let outcome) = self { return outcome }
        return nil
    }
}
