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
    public func passage(for question: String, minimumDistinctWords: Int = 2) -> HelpPassage? {
        passages(for: question, limit: 1, minimumDistinctWords: minimumDistinctWords).first
    }

    /// Up to `limit` best matching Guide sections for `question`, highest score first.
    /// A section needs a question word in its heading or topic title and `minimumDistinctWords`
    /// different question words in all. Chats need 2, so one shared word ("Why does this async
    /// task hang?") attaches nothing; the input box's answer needs 1, since the model must also
    /// confirm the section answers it. Among eligible sections, heading words score 3 and every
    /// word the text uses scores 1.
    public func passages(for question: String, limit: Int = 2, minimumDistinctWords: Int = 2) -> [HelpPassage] {
        guard limit > 0, Self.asksAboutPre(question) else { return [] }
        let words = Self.words(question)
        guard !words.isEmpty else { return [] }
        var scored: [(score: Int, index: Int, section: Section)] = []
        for (index, section) in sections.enumerated() {
            let headingHits = words.intersection(section.headingWords)
            guard !headingHits.isEmpty else { continue }
            // A heading word the section's text also uses counts again, so the section that
            // explains it beats a topic introduction that only shares the title.
            let bodyHits = words.intersection(section.bodyWords)
            guard headingHits.union(bodyHits).count >= minimumDistinctWords else { continue }
            let score = headingHits.count * 3 + bodyHits.count
            scored.append((score, index, section))
        }
        guard !scored.isEmpty else { return [] }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }
        return scored.prefix(limit).map { item in
            let text = item.section.text.count > Self.passageLimit
                ? String(item.section.text.prefix(Self.passageLimit)) + "\n…"
                : item.section.text
            return HelpPassage(topicID: item.section.topicID, topicTitle: item.section.topicTitle,
                               heading: item.section.heading, text: text)
        }
    }

    /// Imperative action verbs that indicate a command/setting/task request rather than a User Guide question.
    private static let actionVerbPrefixes: Set<String> = [
        "build", "run", "open", "set", "make", "turn", "commit", "toggle",
        "find", "search", "create", "new", "close", "delete", "start", "stop", "switch", "change"
    ]

    /// Only a question ("how do I…", "where is…", a `?`) or a message naming Pre asks how Pre
    /// works. An instruction such as "Plan a notes app with editing and search" or "build pre"
    /// shares words with the Guide's headings but is an action request, not a help question.
    static func asksAboutPre(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("?") { return true }
        let tokenList = trimmed.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        guard let first = tokenList.first else { return false }
        let tokens = Set(tokenList)
        // An instruction ("build pre") still asks about Pre when it has a question word.
        if actionVerbPrefixes.contains(first) {
            return !tokens.isDisjoint(with: ["how", "where", "why", "what", "which"])
        }
        return !tokens.isDisjoint(with: ["how", "where", "why", "what", "which", "can", "does", "pre"])
    }

    static let stopWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "by", "can", "do", "does", "for", "from", "how", "i", "in",
        "into", "is", "it", "its", "me", "my", "of", "on", "or", "so", "that", "the", "their", "then", "this",
        "to", "use", "using", "want", "what", "when", "where", "which", "why", "with", "you", "your", "should",
        "would", "could", "get", "make", "set", "up", "one", "new", "file", "files", "code", "write", "function",
        "pre",
    ]

    /// Lowercased content words with a plural `s` dropped, so “tasks” matches “task”.
    static func words(_ text: String) -> Set<String> {
        var result: Set<String> = []
        for raw in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            var word = String(raw)
            // Check stop words before dropping the `s`, or "this" and "does" become content words.
            guard !stopWords.contains(word) else { continue }
            if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { word.removeLast() }
            guard word.count > 1, !stopWords.contains(word) else { continue }
            result.insert(word)
        }
        return result
    }
}

/// A question about Pre and the top Guide section(s) chosen for it by `HelpContextSelector`.
public struct HelpAnswerRequest: Equatable, Hashable, Sendable {
    public var question: String
    /// One or two ranked User Guide sections (non-empty).
    public var passages: [HelpPassage]
    /// Primary (highest-ranked) Guide section.
    public var passage: HelpPassage { passages[0] }

    public init(question: String, passage: HelpPassage) {
        self.question = question
        self.passages = [passage]
    }

    public init?(question: String, passages: [HelpPassage]) {
        guard !passages.isEmpty else { return nil }
        self.question = question
        self.passages = Array(passages.prefix(2))
    }

    public var cacheKey: String {
        let passageKey = passages.map { $0.topicID + "|" + $0.heading }.joined(separator: ";")
        return question.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() + "|" + passageKey
    }
}

extension HelpPassage: Hashable {}

/// A short answer to a question about Pre, grounded in one User Guide section.
public struct HelpAnswer: Equatable, Hashable, Sendable {
    public var question: String
    /// Inline Markdown, a few sentences at most.
    public var text: String
    public var passage: HelpPassage

    public init(question: String, text: String, passage: HelpPassage) {
        self.question = question
        self.text = text
        self.passage = passage
    }

    /// Longest answer shown, in characters.
    public static let maxLength = 420

    /// Trims a model's answer and drops an empty one, so only something worth reading is shown.
    public static func validated(
        _ raw: String,
        answered: Bool,
        for request: HelpAnswerRequest,
        selectedPassage: HelpPassage? = nil
    ) -> HelpAnswer? {
        guard answered else { return nil }
        var text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 8 else { return nil }
        if text.count > maxLength {
            let prefix = String(text.prefix(maxLength))
            // End on the last full sentence when there is one.
            if let end = prefix.lastIndex(where: { ".!?".contains($0) }), prefix.distance(from: prefix.startIndex, to: end) > maxLength / 2 {
                text = String(prefix[...end])
            } else {
                text = prefix.trimmingCharacters(in: .whitespaces) + "…"
            }
        }
        return HelpAnswer(question: request.question, text: text, passage: selectedPassage ?? request.passage)
    }
}
