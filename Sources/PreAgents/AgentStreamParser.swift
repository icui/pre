import Foundation
import PreCore
import PreExecution

/// Stateful parser that translates one provider's stdout/stderr lines and process exit outcome
/// into provider-neutral `AgentEvent` values.
public protocol AgentStreamParser: Sendable {
    var provider: AgentProvider { get }
    mutating func parseStdoutLine(_ line: String) -> [AgentEvent]
    mutating func parseStderrLine(_ line: String) -> [AgentEvent]
    mutating func finish(outcome: ProcessOutcome) -> [AgentEvent]
}

/// Feeds arbitrary byte chunks (including fragmented JSON lines, split UTF-8, CRLF,
/// or trailing lines without a newline) through `LineStreamDecoder` into an `AgentStreamParser`.
public struct AgentStreamDecoder<Parser: AgentStreamParser>: Sendable {
    public private(set) var parser: Parser
    private var stdoutDecoder = LineStreamDecoder()
    private var stderrDecoder = LineStreamDecoder()

    public init(parser: Parser) {
        self.parser = parser
    }

    public mutating func appendStdout(_ chunk: Data) -> [AgentEvent] {
        var events: [AgentEvent] = []
        for line in stdoutDecoder.append(chunk) {
            events.append(contentsOf: parser.parseStdoutLine(line))
        }
        return events
    }

    public mutating func appendStderr(_ chunk: Data) -> [AgentEvent] {
        var events: [AgentEvent] = []
        for line in stderrDecoder.append(chunk) {
            events.append(contentsOf: parser.parseStderrLine(line))
        }
        return events
    }

    public mutating func finish(outcome: ProcessOutcome) -> [AgentEvent] {
        var events: [AgentEvent] = []
        if let trailing = stdoutDecoder.finish() {
            events.append(contentsOf: parser.parseStdoutLine(trailing))
        }
        if let trailing = stderrDecoder.finish() {
            events.append(contentsOf: parser.parseStderrLine(trailing))
        }
        events.append(contentsOf: parser.finish(outcome: outcome))
        return events
    }
}

enum AgentJSON {
    /// A JSON-RPC request id echoed back with its original type (Antigravity uses strings, Codex uses integers).
    enum JSONID: Sendable, Hashable {
        case string(String)
        case number(Int)

        var value: Any {
            switch self {
            case let .string(s): s
            case let .number(n): n
            }
        }

        var key: String {
            switch self {
            case let .string(s): s
            case let .number(n): String(n)
            }
        }
    }

    static func jsonID(_ value: Any?) -> JSONID? {
        if let s = value as? String { return .string(s) }
        if let n = value as? Int { return .number(n) }
        return nil
    }

    static func parseObject(_ line: String) -> [String: Any]? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return nil
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func string(_ dict: [String: Any], _ key: String) -> String? {
        dict[key] as? String
    }

    static func bool(_ dict: [String: Any], _ key: String) -> Bool? {
        dict[key] as? Bool
    }

    static func int(_ dict: [String: Any], _ key: String) -> Int? {
        if let value = dict[key] as? Int { return value }
        if let number = dict[key] as? NSNumber { return number.intValue }
        return nil
    }

    static func double(_ dict: [String: Any], _ key: String) -> Double? {
        if let value = dict[key] as? Double { return value }
        if let number = dict[key] as? NSNumber { return number.doubleValue }
        return nil
    }

    static func dict(_ dict: [String: Any], _ key: String) -> [String: Any]? {
        dict[key] as? [String: Any]
    }

    static func array(_ dict: [String: Any], _ key: String) -> [Any]? {
        dict[key] as? [Any]
    }

    static func stringID(_ dict: [String: Any], _ key: String) -> String? {
        if let s = dict[key] as? String { return s }
        if let i = dict[key] as? Int { return String(i) }
        if let n = dict[key] as? NSNumber { return n.stringValue }
        return nil
    }

    static func compactJSON(_ value: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return nil
        }
        return string
    }

    static func encodeLine(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        data.append(0x0A)
        return data
    }

    static func isCancellationOutcome(_ outcome: ProcessOutcome) -> Bool {
        switch outcome {
        case .cancelled:
            return true
        case .signaled(let sig):
            return sig == SIGTERM || sig == SIGINT
        default:
            return false
        }
    }
}
