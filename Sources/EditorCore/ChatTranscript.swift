import Foundation

/// How a chat transcript is shown: messages in order, with each run of routine
/// activity lines (tool calls, edits, approvals) folded into one collapsible group.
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
            if !run.isEmpty { items.append(.activity(run)) }
            run = []
        }
        for message in messages {
            if message.role == .activity || message.role == .approval {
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
        let edits = lines.count { $0.role == .activity && $0.text.hasPrefix("Edited ") }
        let approvals = lines.count { $0.role == .approval }
        let tools = lines.count - edits - approvals
        var parts: [String] = []
        if tools > 0 { parts.append(tools == 1 ? "1 tool call" : "\(tools) tool calls") }
        if edits > 0 { parts.append(edits == 1 ? "1 edit" : "\(edits) edits") }
        if approvals > 0 { parts.append(approvals == 1 ? "1 approval update" : "\(approvals) approval updates") }
        return parts.joined(separator: ", ")
    }

    /// Messages whose text contains `query` (ignoring case and diacritics), in transcript order.
    public static func matches(_ query: String, in messages: [ChatMessage]) -> [UUID] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        return messages.filter { $0.text.localizedStandardContains(query) }.map(\.id)
    }

    /// One user prompt in a chat, for the header's navigation outline.
    public struct PromptSummary: Identifiable, Equatable, Sendable {
        public let id: UUID
        /// 1-based turn number in the chat.
        public let index: Int
        /// Whitespace-normalized text (or attachment titles when the message has no text).
        public let text: String
        /// Titles of attachments sent with this prompt.
        public let attachmentTitles: [String]
        /// Total changed files across run reviews produced during this turn's reply.
        public let changedFileCount: Int
        /// Whether any run review produced during this turn is still unreviewed.
        public let hasUnreviewedChanges: Bool

        public init(id: UUID, index: Int, text: String, attachmentTitles: [String] = [],
                    changedFileCount: Int = 0, hasUnreviewedChanges: Bool = false) {
            self.id = id
            self.index = index
            self.text = text
            self.attachmentTitles = attachmentTitles
            self.changedFileCount = changedFileCount
            self.hasUnreviewedChanges = hasUnreviewedChanges
        }
    }

    /// User messages in transcript order, enriched with attachment titles and turn-level review stats.
    public static func prompts(in messages: [ChatMessage], reviews: [RunReview] = []) -> [PromptSummary] {
        var ownerByMessage: [UUID: UUID] = [:]
        var currentOwner: UUID?
        for message in messages {
            if message.role == .user { currentOwner = message.id }
            if let currentOwner { ownerByMessage[message.id] = currentOwner }
        }
        var reviewStats: [UUID: (files: Int, unreviewed: Bool)] = [:]
        for review in reviews {
            guard let owner = review.afterMessageID.flatMap({ ownerByMessage[$0] }) ?? currentOwner else { continue }
            var stats = reviewStats[owner] ?? (0, false)
            stats.files += review.changes.count
            stats.unreviewed = stats.unreviewed || !review.isReviewed
            reviewStats[owner] = stats
        }

        var index = 0
        return messages.compactMap { message in
            guard message.role == .user else { return nil }
            index += 1
            let collapsed = message.visibleText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let attachmentTitles = message.attachments.map(\.title)
            let text: String
            if !collapsed.isEmpty {
                text = collapsed
            } else if !attachmentTitles.isEmpty {
                text = attachmentTitles.joined(separator: ", ")
            } else {
                text = "Empty message"
            }
            let stats = reviewStats[message.id]
            return PromptSummary(
                id: message.id,
                index: index,
                text: text,
                attachmentTitles: attachmentTitles,
                changedFileCount: stats?.files ?? 0,
                hasUnreviewedChanges: stats?.unreviewed ?? false
            )
        }
    }

    /// The user prompt currently in view: the latest prompt while following the bottom,
    /// otherwise the nearest prompt at or above `topItem`.
    public static func currentPromptID(topItem: UUID?, following: Bool, in messages: [ChatMessage]) -> UUID? {
        if following {
            return messages.last(where: { $0.role == .user })?.id
        }
        let items = items(messages)
        guard let topItem, let topIndex = items.firstIndex(where: { $0.id == topItem }) else {
            return messages.last(where: { $0.role == .user })?.id
        }
        for item in items[...topIndex].reversed() where item.isPrompt {
            return item.id
        }
        return items.first(where: \.isPrompt)?.id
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
