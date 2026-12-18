import Foundation
import PreCore

/// Parameters for launching an external executable directly without a shell string.
public struct ProcessRequest: Equatable, Sendable {
    public var executable: String
    public var arguments: [String]
    public var workingDirectory: URL?
    /// Base environment. When `nil`, inherits `ProcessInfo.processInfo.environment`.
    public var environment: [String: String]?
    /// Per-run environment additions applied on top of `environment`.
    public var environmentAdditions: [String: String]
    /// Bytes written to stdin before closing it. When `nil`, stdin is connected to `/dev/null`.
    public var stdin: Data?
    /// Keeps stdin open after `stdin` is written so the caller can send more with
    /// `ProcessRun.writeStdin(_:)` (an agent's control protocol) and close it with `closeStdin()`.
    public var keepsStdinOpen: Bool
    /// Grace period between `SIGTERM` and `SIGKILL` during process-group cancellation.
    public var terminationGracePeriod: TimeInterval

    public init(
        executable: String,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        environment: [String: String]? = nil,
        environmentAdditions: [String: String] = [:],
        stdin: Data? = nil,
        keepsStdinOpen: Bool = false,
        terminationGracePeriod: TimeInterval = 2.0
    ) {
        self.keepsStdinOpen = keepsStdinOpen
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.environmentAdditions = environmentAdditions
        self.stdin = stdin
        self.terminationGracePeriod = terminationGracePeriod
    }

    public func mergedEnvironment() -> [String: String] {
        var result = environment ?? ProcessInfo.processInfo.environment
        for (key, value) in environmentAdditions {
            result[key] = value
        }
        return result
    }
}

/// Incremental event delivered on the main actor for a streaming process run.
public struct ProcessEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case line(ProcessStream, String)
        case finished(ProcessOutcome)
    }

    public let runID: ProcessRunID
    public let kind: Kind

    public init(runID: ProcessRunID, kind: Kind) {
        self.runID = runID
        self.kind = kind
    }
}

/// Buffered result of running a process to completion.
public struct ProcessOutput: Equatable, Sendable {
    public let runID: ProcessRunID
    public let stdout: Data
    public let stderr: Data
    public let outcome: ProcessOutcome

    public init(runID: ProcessRunID, stdout: Data, stderr: Data, outcome: ProcessOutcome) {
        self.runID = runID
        self.stdout = stdout
        self.stderr = stderr
        self.outcome = outcome
    }

    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrText: String { String(decoding: stderr, as: UTF8.self) }

    public var stdoutLines: [String] { Self.splitLines(stdout) }
    public var stderrLines: [String] { Self.splitLines(stderr) }

    private static func splitLines(_ data: Data) -> [String] {
        var decoder = LineStreamDecoder()
        var lines = decoder.append(data)
        if let tail = decoder.finish() {
            lines.append(tail)
        }
        return lines
    }
}

/// Incrementally splits raw byte chunks into UTF-8 lines, preserving split multi-byte
/// characters across chunks, stripping `\r` before `\n`, decoding invalid UTF-8 lossily,
/// and emitting a trailing partial line on `finish()`.
public struct LineStreamDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ chunk: Data) -> [String] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)
        var lines: [String] = []
        var lineStart = buffer.startIndex
        let lf: UInt8 = 0x0A
        let cr: UInt8 = 0x0D

        while let newlineIndex = buffer[lineStart...].firstIndex(of: lf) {
            var lineEnd = newlineIndex
            if lineEnd > lineStart && buffer[buffer.index(before: lineEnd)] == cr {
                lineEnd = buffer.index(before: lineEnd)
            }
            lines.append(String(decoding: buffer[lineStart..<lineEnd], as: UTF8.self))
            lineStart = buffer.index(after: newlineIndex)
        }

        if lineStart > buffer.startIndex {
            buffer = Data(buffer[lineStart...])
        }
        return lines
    }

    public mutating func finish() -> String? {
        guard !buffer.isEmpty else { return nil }
        let line = String(decoding: buffer, as: UTF8.self)
        buffer.removeAll(keepingCapacity: false)
        return line
    }
}
