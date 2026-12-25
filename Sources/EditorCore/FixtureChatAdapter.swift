import Foundation

/// Replays a recorded-style transcript with delays: text deltas, a tool call and, for requests
/// that ask for a change, a reported (not real) edit, so the badge passes running → review.
public struct FixtureChatAdapter: ChatAdapter {
    public let provider = ChatProvider.fixture
    public var delay: Duration

    public init(delay: Duration = .milliseconds(60)) {
        self.delay = delay
    }

    public func events(for request: ChatTurnRequest) -> [AgentEvent] {
        let text = request.message.text
        let lowered = text.lowercased()
        let asksForChange = ["fix", "edit", "change", "add", "rename", "refactor"].contains { lowered.contains($0) }
        var events: [AgentEvent] = [
            .sessionStarted(sessionID: "fixture-session", model: "fixture", permissionMode: "read-only"),
            .turnStarted(turnID: nil),
        ]
        let reply: String
        if let help = request.help {
            reply = "From Pre Help (\(help.topicTitle) › \(help.heading)):\n\n\(help.text)"
        } else {
            let context = request.message.attachments.map(\.title)
            let seen = context.isEmpty ? "no attached context" : "the attached " + context.joined(separator: ", ")
            reply = "This is a fixture reply to “\(ChatSession.title(for: text))”, written with \(seen).\n\n"
                + "```swift\nlet answer = 42\n```\n\nSend a follow-up or press Stop to try the chat controls."
        }
        events.append(.toolStarted(AgentToolActivity(id: "fixture-read", name: "Read",
            summary: request.message.attachments.first?.title ?? "workspace summary", status: .running)))
        events.append(.toolCompleted(AgentToolActivity(id: "fixture-read", name: "Read",
            summary: request.message.attachments.first?.title ?? "workspace summary", status: .completed)))
        events += Self.chunks(reply).map { .assistantTextDelta(messageID: "fixture-reply", text: $0) }
        if asksForChange {
            events.append(.fileEdited([AgentFileEdit(path: "Fixture/Example.swift", kind: .update)]))
        }
        events.append(.turnCompleted(summary: nil, usage: AgentUsage(inputTokens: text.count / 3, outputTokens: reply.count / 3)))
        return events
    }

    /// Splits text into word-sized pieces, keeping whitespace, as a provider streams deltas.
    public static func chunks(_ text: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if character == " " || character == "\n" {
                pieces.append(current)
                current = ""
            }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    public func stream(_ request: ChatTurnRequest) -> AsyncStream<AgentEvent> {
        let events = events(for: request)
        let delay = delay
        return AsyncStream { continuation in
            let task = Task {
                for event in events {
                    try? await Task.sleep(for: delay)
                    if Task.isCancelled { break }
                    continuation.yield(event)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
