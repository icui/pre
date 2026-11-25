import Foundation

/// A section of the bundled Pre User Guide passed to a chat when the question is about Pre.
public struct HelpPassage: Equatable, Sendable {
    /// The topic's file name without extension (`04-terminal-and-tasks`).
    public var topicID: String
    public var topicTitle: String
    public var heading: String
    /// The section's Markdown, bounded.
    public var text: String

    public init(topicID: String, topicTitle: String, heading: String, text: String) {
        self.topicID = topicID
        self.topicTitle = topicTitle
        self.heading = heading
        self.text = text
    }
}

/// Picks the Help section that answers a question about how Pre works, deterministically and
/// without the model. The message must read as a question or name Pre, and must name something
/// in a topic's title or a section heading (tasks, settings, worktrees…), so coding questions
/// and instructions about the person's own project get no manual text.
public struct HelpContextSelector: Sendable {
    struct Section: Sendable {
        var topicID: String
        var topicTitle: String
        var heading: String
        var text: String
        var headingWords: Set<String>
        var bodyWords: Set<String>
    }

    let sections: [Section]

    /// `topics` are (file name, Markdown source) pairs from `docs/help/`.
    public init(topics: [(id: String, markdown: String)]) {
        var sections: [Section] = []
        for topic in topics {
            let lines = topic.markdown.components(separatedBy: .newlines)
            let title = lines.first.map { $0.hasPrefix("# ") ? String($0.dropFirst(2)) : $0 } ?? topic.id
            var heading = title
            var body: [String] = []
            func flush() {
                let text = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                // The topic title counts toward every section's heading words.
                let headingWords = Self.words(heading).union(Self.words(title))
                sections.append(Section(topicID: topic.id, topicTitle: title, heading: heading, text: text,
                                        headingWords: headingWords, bodyWords: Self.words(text)))
            }
            for line in lines.dropFirst() {
                if line.hasPrefix("## ") {
                    flush()
                    heading = String(line.dropFirst(3))
                    body = []
                } else {
                    body.append(line)
                }
            }
            flush()
        }
        self.sections = sections
    }

    /// Loads every `.md` file in `folder` (the bundle's `Help` folder or `docs/help`).
    public init(folder: URL) {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let topics = urls.filter { $0.pathExtension == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url in
                (try? String(contentsOf: url, encoding: .utf8)).map { (id: url.deletingPathExtension().lastPathComponent, markdown: $0) }
            }
        self.init(topics: topics)
    }

    /// Longest passage handed over, in characters.
    public static let passageLimit = 2000

    /// The best section for `question`, or nil when it isn't about Pre.
    public func passage(for question: String) -> HelpPassage? {
        guard Self.asksAboutPre(question) else { return nil }
        let words = Self.words(question)
        guard !words.isEmpty else { return nil }
        var best: (score: Int, section: Section)?
        for section in sections {
            let headingHits = words.intersection(section.headingWords)
            guard !headingHits.isEmpty else { continue }
            let bodyHits = words.intersection(section.bodyWords).subtracting(headingHits)
            let score = headingHits.count * 3 + bodyHits.count
            if score > (best?.score ?? 0) { best = (score, section) }
        }
        guard let best, best.score >= 4 else { return nil }
        let text = best.section.text.count > Self.passageLimit
            ? String(best.section.text.prefix(Self.passageLimit)) + "\n…"
            : best.section.text
        return HelpPassage(topicID: best.section.topicID, topicTitle: best.section.topicTitle,
                           heading: best.section.heading, text: text)
    }

    /// Only a question ("how do I…", "where is…", a `?`) or a message naming Pre asks how Pre
    /// works. An instruction such as "Plan a notes app with editing and search" shares words
    /// with the Guide's headings but is about the person's own project.
    static func asksAboutPre(_ text: String) -> Bool {
        if text.contains("?") { return true }
        let tokens = Set(text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        return !tokens.isDisjoint(with: ["how", "where", "why", "what", "which", "can", "does", "pre"])
    }

    static let stopWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "by", "can", "do", "does", "for", "from", "how", "i", "in",
        "into", "is", "it", "its", "me", "my", "of", "on", "or", "so", "that", "the", "their", "then", "this",
        "to", "use", "using", "want", "what", "when", "where", "which", "why", "with", "you", "your", "should",
        "would", "could", "get", "make", "set", "up", "one", "new", "file", "files", "code", "write", "function",
    ]

    /// Lowercased content words with a plural `s` dropped, so “tasks” matches “task”.
    static func words(_ text: String) -> Set<String> {
        var result: Set<String> = []
        for raw in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            var word = String(raw)
            if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { word.removeLast() }
            guard word.count > 1, !stopWords.contains(word) else { continue }
            result.insert(word)
        }
        return result
    }
}
