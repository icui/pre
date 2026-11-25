import Foundation

public struct GuideTopic: Identifiable {
    public let id: URL
    public let title: String
    public let blocks: [Block]

    static let commandPrefix = "help."
    public var commandID: String { Self.commandPrefix + id.deletingPathExtension().lastPathComponent }
    public let headings: [String]
    private let searchableText: String

    public func score(_ query: String) -> Int? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.split(whereSeparator: { $0.isWhitespace })
        let explicit = words.first?.lowercased() == "help"
        let term = explicit ? words.dropFirst().joined(separator: " ") : trimmed
        let bonus = explicit ? 1200 : 0
        if let titleScore = CommandRegistry.score(term, in: title) { return titleScore + bonus }
        if headings.contains(where: { $0.localizedCaseInsensitiveContains(term) }) { return 550 + bonus }
        return searchableText.localizedCaseInsensitiveContains(term) ? 50 + bonus : nil
    }

    public struct Block {
        public let kind: PresentationIntent.Kind
        public let text: AttributedString
    }

    public init(url: URL) throws {
        let source = try String(contentsOf: url, encoding: .utf8)
        let article = try AttributedString(markdown: source)
        searchableText = String(article.characters)
        headings = source.components(separatedBy: .newlines).filter { $0.hasPrefix("## ") }.map { String($0.dropFirst(3)) }
        id = url
        title = String(source.prefix(while: { !$0.isNewline }).dropFirst(2))
        blocks = article.runs[\.presentationIntent].compactMap { intent, range in
            guard let kind = intent?.components.first?.kind else { return nil }
            return Block(kind: kind, text: AttributedString(article[range]))
        }
    }
}
