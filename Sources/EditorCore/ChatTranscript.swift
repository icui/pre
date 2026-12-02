import Foundation

/// How a chat transcript is shown: messages in order, with each run of two or more routine
/// activity lines (tool calls, edits) folded into one collapsible group.
public enum ChatTranscriptItem: Identifiable, Equatable, Sendable {
    case message(ChatMessage)
    case activity([ChatMessage])

    /// A group takes its first line's id, so it stays the same while the run adds lines.
    public var id: UUID {
        switch self {
        case .message(let message): message.id
        case .activity(let lines): lines[0].id
        }
    }

    public var messageIDs: [UUID] {
        switch self {
        case .message(let message): [message.id]
        case .activity(let lines): lines.map(\.id)
        }
    }

    public var isPrompt: Bool {
        if case .message(let message) = self { return message.role == .user }
        return false
    }
}

public enum ChatTranscript {
    public static func items(_ messages: [ChatMessage]) -> [ChatTranscriptItem] {
        var items: [ChatTranscriptItem] = []
        var run: [ChatMessage] = []
        func flush() {
            if run.count == 1 { items.append(.message(run[0])) } else if run.count > 1 { items.append(.activity(run)) }
            run = []
        }
        for message in messages {
            if message.role == .activity {
                run.append(message)
            } else {
                flush()
                items.append(.message(message))
            }
        }
        flush()
        return items
    }

    /// "12 tool calls, 2 edits" for a collapsed group.
    public static func summary(_ lines: [ChatMessage]) -> String {
        let edits = lines.filter { $0.text.hasPrefix("Edited ") }.count
        let tools = lines.count - edits
        var parts: [String] = []
        if tools > 0 { parts.append(tools == 1 ? "1 tool call" : "\(tools) tool calls") }
        if edits > 0 { parts.append(edits == 1 ? "1 edit" : "\(edits) edits") }
        return parts.joined(separator: ", ")
    }

    /// Messages whose text contains `query` (ignoring case and diacritics), in transcript order.
    public static func matches(_ query: String, in messages: [ChatMessage]) -> [UUID] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        return messages.filter { $0.text.localizedStandardContains(query) }.map(\.id)
    }

    /// One user prompt in a chat, for the header's jump-to-prompt menu.
    public struct PromptSummary: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let title: String

        public init(id: UUID, title: String) {
            self.id = id
            self.title = title
        }
    }

    /// User messages in transcript order, each shortened to a single-line menu label.
    public static func prompts(in messages: [ChatMessage], maxLength: Int = 60) -> [PromptSummary] {
        messages.compactMap { message in
            guard message.role == .user else { return nil }
            let collapsed = message.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let source: String
            if !collapsed.isEmpty {
                source = collapsed
            } else if !message.attachments.isEmpty {
                source = message.attachments.map(\.title).joined(separator: ", ")
            } else {
                source = "Empty message"
            }
            let title = source.count > maxLength
                ? String(source.prefix(maxLength)).trimmingCharacters(in: .whitespaces) + "…"
                : source
            return PromptSummary(id: message.id, title: title)
        }
    }

    /// The prompt to scroll to from the item at the top of the view: the nearest prompt above it
    /// going back, the next prompt below it going forward. Nil when there's none that way.
    /// Without a known top (the view hasn't scrolled since it opened at the end), going back
    /// picks the last prompt.
    public static func prompt(from topItem: UUID?, forward: Bool, in items: [ChatTranscriptItem]) -> UUID? {
        let prompts = items.indices.filter { items[$0].isPrompt }
        guard !prompts.isEmpty else { return nil }
        guard let top = topItem.flatMap({ id in items.firstIndex { $0.id == id } }) else {
            return forward ? nil : items[prompts[prompts.count - 1]].id
        }
        if forward { return prompts.first { $0 > top }.map { items[$0].id } }
        return prompts.last { $0 < top }.map { items[$0].id }
    }
}
