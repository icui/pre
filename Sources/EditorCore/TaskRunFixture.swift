import Foundation

/// A scripted task run stream for checks without a process or host: output, exits and stops
/// under named runs, including runs the client has replaced or never started. Each name maps to
/// one fresh `ProcessRunID`, so replaying the same fixture on Mac and iPad exercises the same
/// run-ID binding, truncation and stale-event rules.
///
/// ```json
/// {"steps": [
///   {"run": "first", "text": "Sources/App.swift:3:1: error: boom\n"},
///   {"run": "first", "text": "noise\n", "repeat": 5000},
///   {"run": "first", "exit": 1}
/// ]}
/// ```
public struct TaskRunFixture: Decodable, Sendable {
    public struct Step: Decodable, Sendable {
        public var run: String
        /// Output text, sent `repeat` times (default once).
        public var text: String?
        public var `repeat`: Int?
        /// Finishes the run with this exit status.
        public var exit: Int32?
        /// Finishes the run as stopped.
        public var stopped: Bool?
        /// Seconds a live replay waits before this step.
        public var pause: Double?
    }

    public var starts: [String]
    public var steps: [Step]
    public let runIDs: [String: ProcessRunID]

    private enum CodingKeys: String, CodingKey { case starts, steps }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        steps = try container.decode([Step].self, forKey: .steps)
        starts = try container.decodeIfPresent([String].self, forKey: .starts) ?? []
        var ids: [String: ProcessRunID] = [:]
        for step in steps where ids[step.run] == nil { ids[step.run] = ProcessRunID() }
        runIDs = ids
    }

    public static func load(_ url: URL) throws -> TaskRunFixture {
        try JSONDecoder().decode(TaskRunFixture.self, from: Data(contentsOf: url))
    }

    /// One step's event, with `repeat` sent as one chunk.
    public static func event(for step: Step) -> ExecutionEvent? {
        if let exit = step.exit { return .finished(.exited(exit)) }
        if step.stopped == true { return .finished(.cancelled) }
        guard let text = step.text else { return nil }
        return .output(.stdout, Data(String(repeating: text, count: max(1, step.repeat ?? 1)).utf8))
    }

    /// The steps as execution events, in order.
    public var events: [(runID: ProcessRunID, event: ExecutionEvent)] {
        steps.flatMap { step -> [(runID: ProcessRunID, event: ExecutionEvent)] in
            let id = runIDs[step.run]!
            if let exit = step.exit { return [(id, .finished(.exited(exit)))] }
            if step.stopped == true { return [(id, .finished(.cancelled))] }
            guard let text = step.text else { return [] }
            return Array(repeating: (id, .output(.stdout, Data(text.utf8))), count: max(1, step.repeat ?? 1))
        }
    }
}
