import Foundation

/// The segments of the History pane (Go › History, `⌘Y`): one list per kind of past session.
/// The sidebar shows only the newest few of each; History lists everything retained.
public enum HistorySegment: String, CaseIterable, Identifiable, Sendable {
    case chats, terminals

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .chats: "Chats"
        case .terminals: "Terminals"
        }
    }

    /// The segment that lists `entry`, if it is a past chat or closed terminal.
    public init?(_ entry: SmartEntry) {
        switch entry.kind {
        case .chat: self = .chats
        case .terminal where entry.id.hasPrefix(TerminalHistory.idPrefix): self = .terminals
        default: return nil
        }
    }
}

/// A commit in the Changes pane's commit history (`GitService.history`).
public struct HistoryCommit: Equatable, Identifiable, Sendable {
    public let hash: String
    public let subject: String
    public let author: String
    public let date: Date

    public init(hash: String, subject: String, author: String, date: Date) {
        self.hash = hash
        self.subject = subject
        self.author = author
        self.date = date
    }

    public var id: SmartEntry.ID { "git-commit/" + hash }

    public var entry: SmartEntry {
        SmartEntry(id: id, kind: .commit, title: subject.isEmpty ? "Untitled commit" : subject)
    }

    /// How many commits the pane loads at first and adds with Load More.
    public static let pageSize = 200

    public init(_ entry: GitHistoryEntry) {
        self.init(hash: entry.id, subject: entry.subject, author: entry.author, date: entry.date)
    }
}

public enum HistoryFilter {
    /// True when every whitespace-separated word of `query` appears in one of `fields`, ignoring
    /// case and diacritics, or starts one of `prefixes` (a commit hash). An empty query matches everything.
    public static func matches(_ query: String, _ fields: [String?], prefixes: [String] = []) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let haystack = fields.compactMap { $0 }
        return words.allSatisfy { word in
            haystack.contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
                || prefixes.contains { $0.range(of: word, options: [.caseInsensitive, .anchored]) != nil }
        }
    }
}
