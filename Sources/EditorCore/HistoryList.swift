import Foundation

/// The segments of the History pane (Go › History, `⌘Y`): one list per kind of past item.
/// The sidebar shows only the newest few of each; History lists everything retained.
public enum HistorySegment: String, CaseIterable, Identifiable, Sendable {
    case chats, commits, terminals

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .chats: "Chats"
        case .commits: "Commits"
        case .terminals: "Terminals"
        }
    }

    /// The segment that lists `entry`, if it is a past item.
    public init?(_ entry: SmartEntry) {
        switch entry.kind {
        case .chat: self = .chats
        case .commit: self = .commits
        case .terminal where entry.id.hasPrefix(TerminalHistory.idPrefix): self = .terminals
        default: return nil
        }
    }
}

/// A commit in the History pane's log, read with `arguments(count:)`.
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

    public static func arguments(count: Int) -> [String] {
        ["log", "-\(count)", "-z", "--format=%H%x00%s%x00%an%x00%at"]
    }

    /// Parses the NUL-separated output of `arguments(count:)`.
    public static func parse(_ output: Data) -> [HistoryCommit] {
        let fields = output.split(separator: 0, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        var commits: [HistoryCommit] = []
        var index = 0
        while index + 3 < fields.count {
            let hash = fields[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if !hash.isEmpty {
                commits.append(HistoryCommit(hash: hash, subject: fields[index + 1], author: fields[index + 2],
                                             date: Date(timeIntervalSince1970: TimeInterval(fields[index + 3]) ?? 0)))
            }
            index += 4
        }
        return commits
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
