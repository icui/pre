import Foundation

/// Real names from the workspace that look relevant to a natural-language question, sent to the
/// on-device model so it builds searches from vocabulary that exists instead of guessing it.
public struct SearchVocabulary: Equatable, Hashable, Sendable {
    public struct Symbol: Equatable, Hashable, Sendable {
        public let name: String
        public let relativePath: String

        public init(name: String, relativePath: String) {
            self.name = name
            self.relativePath = relativePath
        }
    }

    /// A question word that matched nothing in the workspace, with the workspace words it was
    /// probably meant to be ("tsks" → tasks). Several spellings when the typo is ambiguous.
    public struct Correction: Equatable, Hashable, Sendable {
        public let typed: String
        public let suggestions: [String]

        public init(typed: String, suggestions: [String]) {
            self.typed = typed
            self.suggestions = suggestions
        }
    }

    public var symbols: [Symbol]
    public var paths: [String]
    public var corrections: [Correction]

    public init(symbols: [Symbol] = [], paths: [String] = [], corrections: [Correction] = []) {
        self.symbols = symbols
        self.paths = paths
        self.corrections = corrections
    }

    public static let empty = SearchVocabulary()
    public var isEmpty: Bool { symbols.isEmpty && paths.isEmpty && corrections.isEmpty }

    /// Compact prompt lines (empty when there is nothing to ground on).
    public var promptLines: [String] {
        var lines: [String] = []
        if !corrections.isEmpty {
            let list = corrections.map { "\($0.typed) → \($0.suggestions.joined(separator: " or "))" }
            lines.append("Question words that look misspelled, with workspace spellings: \(list.joined(separator: "; "))")
        }
        if !symbols.isEmpty {
            let list = symbols.map { "\($0.name) (\(($0.relativePath as NSString).lastPathComponent))" }
            lines.append("Declared names in this workspace that may match: \(list.joined(separator: ", "))")
        }
        if !paths.isEmpty {
            lines.append("Workspace files that may match: \(paths.joined(separator: ", "))")
        }
        return lines
    }

    var cacheKey: String {
        symbols.map(\.name).joined(separator: ",") + "|" + paths.joined(separator: ",")
            + "|" + corrections.map { $0.typed + ">" + $0.suggestions.joined(separator: "/") }.joined(separator: ",")
    }
}

/// Typo tolerance without the model: a word that matches nothing is compared with words and
/// names that exist in the workspace, allowing a few single-letter edits.
public enum TypoCorrection {
    /// Edits allowed for a word of `length` letters: none below 5 (almost every short word is one
    /// edit from another), 1 up to 7 letters, 2 from 8.
    public static func maxEdits(forLength length: Int) -> Int {
        length < 5 ? 0 : (length < 8 ? 1 : 2)
    }

    /// Edit distance counting insertions, deletions, substitutions and swaps of two neighbouring
    /// letters, case-insensitive. Returns `limit + 1` as soon as the distance must exceed `limit`.
    public static func distance(_ a: String, _ b: String, limit: Int) -> Int {
        let s = Array(a.lowercased()), t = Array(b.lowercased())
        if abs(s.count - t.count) > limit { return limit + 1 }
        if s.isEmpty || t.isEmpty { return max(s.count, t.count) }
        var previous2 = [Int](repeating: 0, count: t.count + 1)
        var previous = Array(0...t.count)
        var current = [Int](repeating: 0, count: t.count + 1)
        for i in 1...s.count {
            current[0] = i
            var rowMinimum = current[0]
            for j in 1...t.count {
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                var value = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                if i > 1, j > 1, s[i - 1] == t[j - 2], s[i - 2] == t[j - 1] {
                    value = min(value, previous2[j - 2] + 1)
                }
                current[j] = value
                rowMinimum = min(rowMinimum, value)
            }
            if rowMinimum > limit { return limit + 1 }
            (previous2, previous, current) = (previous, current, previous2)
        }
        return min(previous[t.count], limit + 1)
    }

    /// The closest spellings of `word` among `candidates` (keyed by lowercased spelling, valued by
    /// how often each occurs), most frequent first. Empty when `word` is too short or nothing is
    /// within the allowed edits.
    public static func closest(to word: String, in candidates: [String: Int], maxResults: Int = 2) -> [String] {
        let lowered = word.lowercased()
        let limit = maxEdits(forLength: lowered.count)
        guard limit > 0 else { return [] }
        var best = limit + 1
        var found: [(word: String, count: Int)] = []
        for (candidate, count) in candidates where candidate != lowered {
            let d = distance(lowered, candidate, limit: min(limit, best))
            if d < best {
                best = d
                found = [(candidate, count)]
            } else if d == best, d <= limit {
                found.append((candidate, count))
            }
        }
        guard best <= limit else { return [] }
        return found
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.word < $1.word }
            .prefix(maxResults)
            .map(\.word)
    }
}

/// Deterministic, local grounding helpers: question words, identifier words and declared names.
public enum SearchGrounding {
    public struct Term: Equatable, Hashable, Sendable {
        public let word: String
        public let stem: String
    }

    private static let stopWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "by", "can", "code", "do", "does", "done", "file",
        "files", "find", "for", "from", "get", "gets", "how", "i", "in", "into", "is", "it", "its",
        "me", "of", "on", "or", "our", "show", "that", "the", "their", "there", "this", "to", "us",
        "we", "what", "when", "where", "which", "who", "why", "with", "you", "your", "logic",
        "implementation", "implemented", "happen", "happens", "work", "works", "use", "used", "using",
        "handle", "handled", "handling", "should", "would", "could", "will", "all", "any", "some"
    ]

    /// Lowercased stem used to match word forms ("parsing", "parser", "parse" → "pars").
    public static func stem(_ word: String) -> String {
        var w = word.lowercased()
        for suffix in ["ations", "ation", "ings", "ing", "ers", "er", "ed", "es", "s", "e"] {
            if w.hasSuffix(suffix), w.count - suffix.count >= 3 {
                w.removeLast(suffix.count)
                break
            }
        }
        return w
    }

    /// Meaningful words of a question, without stop words, deduplicated by stem.
    public static func terms(in question: String) -> [Term] {
        var seen = Set<String>()
        var output: [Term] = []
        for raw in identifierWords(question) {
            let word = raw.lowercased()
            guard word.count >= 2, !stopWords.contains(word), word.contains(where: \.isLetter) else { continue }
            let stemmed = stem(word)
            if seen.insert(stemmed).inserted {
                output.append(Term(word: word, stem: stemmed))
            }
        }
        return output
    }

    /// Splits text or identifiers into words at non-alphanumerics and camelCase boundaries
    /// ("ClaudeEventParser.swift" → Claude, Event, Parser, swift; "JSONDecoder" → JSON, Decoder).
    public static func identifierWords(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        let chars = Array(text)
        for (i, c) in chars.enumerated() {
            guard c.isLetter || c.isNumber else {
                if !current.isEmpty { words.append(current); current = "" }
                continue
            }
            if !current.isEmpty, let prev = current.last {
                let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
                let lowerToUpper = prev.isLowercase && c.isUppercase
                let acronymEnd = prev.isUppercase && c.isUppercase && (next?.isLowercase ?? false)
                let letterDigit = prev.isLetter != c.isLetter
                if lowerToUpper || acronymEnd || letterDigit {
                    words.append(current)
                    current = ""
                }
            }
            current.append(c)
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    /// Whether `term` matches one identifier word, by stem or (for longer stems) by prefix.
    static func matches(_ term: Term, wordStem: String) -> Bool {
        if wordStem == term.stem { return true }
        if term.stem.count >= 4 && wordStem.hasPrefix(term.stem) { return true }
        if wordStem.count >= 4 && term.stem.hasPrefix(wordStem) { return true }
        return false
    }

    /// The name a source line declares, if any (`public struct TaskDefinition {` → `TaskDefinition`).
    /// Only member-level `var`/`let`/`case` count, so local variables don't flood the vocabulary.
    public static func declaredName(in line: String) -> String? {
        guard WorkspaceSearchEngine.isSymbolDeclarationLine(line) else { return nil }
        let indent = line.prefix(while: { $0 == " " || $0 == "\t" })
        let indentWidth = indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        var rest = line.trimmingCharacters(in: .whitespaces)[...]
        while rest.hasPrefix("@") {
            guard let space = rest.firstIndex(where: { $0.isWhitespace }) else { return nil }
            rest = rest[space...].drop(while: { $0.isWhitespace })
        }
        let tokens = rest.split(whereSeparator: { $0.isWhitespace || $0 == "(" || $0 == "<" || $0 == ":" })
        let typeKeywords: Set<Substring> = [
            "func", "struct", "class", "enum", "protocol", "actor", "extension", "typealias", "macro",
            "def", "fn", "trait", "impl", "mod", "function", "interface", "type", "namespace", "module"
        ]
        let memberKeywords: Set<Substring> = ["var", "let", "const", "case"]
        for (index, token) in tokens.enumerated() where index + 1 < tokens.count {
            let isType = typeKeywords.contains(token)
            let isMember = memberKeywords.contains(token)
            guard isType || isMember else { continue }
            if isMember && indentWidth > 4 { return nil }
            let candidate = tokens[index + 1].prefix(while: { $0.isLetter || $0.isNumber || $0 == "_" })
            guard candidate.count >= 3, candidate.first?.isLetter == true else { return nil }
            return String(candidate)
        }
        return nil
    }
}

/// Per-workspace index of declared names, built lazily and reused across questions (refreshed per
/// file by modification date). Grounds Find in Files proposals, refinement and chat context ranking.
/// Ranking is by words only: on-device sentence embeddings were measured and didn't help (2026-12-04).
public actor WorkspaceNameIndex {
    public static let shared = WorkspaceNameIndex()

    private struct FileEntry {
        let modified: Date
        let size: Int
        let symbols: [String]
    }

    private static let maxIndexedFiles = 4000
    private static let maxSymbolFileBytes = 512 * 1024
    private static let codeExtensions: Set<String> = [
        "swift", "m", "mm", "h", "c", "cc", "cpp", "hpp", "rs", "go", "py", "rb", "js", "jsx", "ts",
        "tsx", "kt", "kts", "java", "scala", "cs", "php", "lua", "sh", "zig", "dart", "ex", "exs", "vue", "svelte"
    ]

    /// Files worth naming to the model: source code and text documents (not fonts, images or logs).
    private static let groundingExtensions: Set<String> = codeExtensions.union(["md", "markdown", "json", "yml", "yaml", "toml", "txt"])

    private var symbolsByURL: [URL: FileEntry] = [:]

    public init() {}

    /// Builds the index for `roots` ahead of the first question (call when Find in Files opens).
    public func prewarm(
        roots: [SearchRoot],
        respectGitignore: Bool = true,
        gitExecutable: String? = "/usr/bin/git",
        environment: [String: String]? = nil
    ) async {
        let files = await WorkspaceSearchEngine.listFiles(
            roots: roots,
            respectGitignore: respectGitignore,
            gitExecutable: gitExecutable,
            environment: environment
        )
        refresh(Array(files.prefix(Self.maxIndexedFiles)))
    }

    /// Ranks workspace files and declared names for `question`.
    public func vocabulary(
        for question: String,
        roots: [SearchRoot],
        respectGitignore: Bool = true,
        gitExecutable: String? = "/usr/bin/git",
        environment: [String: String]? = nil,
        maxSymbols: Int = 12,
        maxPaths: Int = 8
    ) async -> SearchVocabulary {
        let (ranked, terms, corrections) = await ground(
            question,
            roots: roots,
            respectGitignore: respectGitignore,
            gitExecutable: gitExecutable,
            environment: environment
        )
        let asksAboutTests = terms.contains { $0.stem.hasPrefix("test") || $0.stem.hasPrefix("spec") }
        let topPaths = Array(ranked.prefix(maxPaths))
        let fileBonus = Dictionary(
            topPaths.enumerated().map { ($0.element.relativePath, 1.0 / Double($0.offset + 2)) },
            uniquingKeysWith: { a, _ in a }
        )

        // Declared names: lexical matches anywhere, plus names in the best-ranked files.
        var scoredSymbols: [(symbol: SearchVocabulary.Symbol, score: Double)] = []
        var seenNames = Set<String>()
        for file in ranked.prefix(200) {
            guard let entry = symbolsByURL[file.fileURL] else { continue }
            let bonus = fileBonus[file.relativePath] ?? 0
            let isTestFile = SearchContentScope.tests.matches(relativePath: file.relativePath)
            for name in entry.symbols {
                let words = SearchGrounding.identifierWords(name)
                // Single lowercase words ("task", "color") add nothing; sentence-long test names are noise.
                if words.count == 1 && name.first?.isLowercase == true { continue }
                if words.count > 6 { continue }
                let wordStems = words.map(SearchGrounding.stem)
                let matched = terms.filter { term in wordStems.contains { SearchGrounding.matches(term, wordStem: $0) } }.count
                guard matched > 0 || (bonus >= 0.5 && name.first?.isUppercase == true) else { continue }
                guard seenNames.insert(name).inserted else { continue }
                let coverage = Double(matched) / Double(max(1, wordStems.count))
                var score = Double(matched) * 2 + coverage + bonus * 2
                if isTestFile && !asksAboutTests { score *= 0.5 }
                scoredSymbols.append((SearchVocabulary.Symbol(name: name, relativePath: file.relativePath), score))
            }
        }
        scoredSymbols.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.symbol.name.count < rhs.symbol.name.count
        }
        return SearchVocabulary(
            symbols: scoredSymbols.prefix(maxSymbols).map(\.symbol),
            paths: topPaths.map(\.relativePath),
            corrections: corrections
        )
    }

    /// Workspace files ranked for `question` by words in their paths and declared names
    /// (misspelled question words count as their closest workspace spelling).
    public func rankedFiles(
        for question: String,
        roots: [SearchRoot],
        respectGitignore: Bool = true,
        gitExecutable: String? = "/usr/bin/git",
        environment: [String: String]? = nil
    ) async -> [WorkspaceSearchEngine.ListedFile] {
        await ground(
            question,
            roots: roots,
            respectGitignore: respectGitignore,
            gitExecutable: gitExecutable,
            environment: environment
        ).files
    }

    /// A corrected search for a plain query that found nothing: each word of five or more letters
    /// that isn't a workspace word or name is replaced by its closest one (`TaskDefinitoin` →
    /// `TaskDefinition`, `parsr` → `parser`). A lowercase word gets a lowercase suggestion unless
    /// `caseSensitive`, which keeps the workspace spelling. Nil when nothing looks misspelled.
    public func spellingSuggestion(
        for query: String,
        caseSensitive: Bool = false,
        roots: [SearchRoot],
        respectGitignore: Bool = true,
        gitExecutable: String? = "/usr/bin/git",
        environment: [String: String]? = nil
    ) async -> String? {
        let tokens = query.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard tokens.contains(where: { $0.count >= 5 }) else { return nil }
        let files = await indexedFiles(roots: roots, respectGitignore: respectGitignore, gitExecutable: gitExecutable, environment: environment)
        if Task.isCancelled { return nil }
        var spellings: [String: (display: String, count: Int)] = [:]
        func add(_ name: String) {
            let key = name.lowercased()
            spellings[key, default: (name, 0)].count += 1
        }
        for file in files {
            let fileName = (file.relativePath as NSString).lastPathComponent
            add(fileName)
            add((fileName as NSString).deletingPathExtension)
            SearchGrounding.identifierWords(fileName).forEach(add)
            for name in symbolsByURL[file.fileURL]?.symbols ?? [] {
                add(name)
                SearchGrounding.identifierWords(name).forEach(add)
            }
        }
        let counts = spellings.mapValues(\.count)
        var changed = false
        let corrected = tokens.map { token -> String in
            guard token.count >= 5, spellings[token.lowercased()] == nil,
                  let best = TypoCorrection.closest(to: token, in: counts, maxResults: 1).first,
                  let display = spellings[best]?.display else { return token }
            changed = true
            return caseSensitive || token.contains(where: \.isUppercase) ? display : display.lowercased()
        }
        return changed ? corrected.joined(separator: " ") : nil
    }

    // MARK: - Ranking

    private func indexedFiles(
        roots: [SearchRoot],
        respectGitignore: Bool,
        gitExecutable: String?,
        environment: [String: String]?
    ) async -> [WorkspaceSearchEngine.ListedFile] {
        let files = Array(await WorkspaceSearchEngine.listFiles(
            roots: roots,
            respectGitignore: respectGitignore,
            gitExecutable: gitExecutable,
            environment: environment
        ).prefix(Self.maxIndexedFiles))
        if Task.isCancelled { return [] }
        refresh(files)
        return files
    }

    /// Ranked files, the question's terms (typos replaced by workspace spellings) and the corrections made.
    private func ground(
        _ question: String,
        roots: [SearchRoot],
        respectGitignore: Bool,
        gitExecutable: String?,
        environment: [String: String]?
    ) async -> (files: [WorkspaceSearchEngine.ListedFile], terms: [SearchGrounding.Term], corrections: [SearchVocabulary.Correction]) {
        let files = await indexedFiles(roots: roots, respectGitignore: respectGitignore, gitExecutable: gitExecutable, environment: environment)
        if Task.isCancelled { return ([], [], []) }
        let (terms, corrections) = correctedTerms(in: question, files: files)
        return (rank(files, terms: terms), terms, corrections)
    }

    /// Replaces question words that match no workspace word (by stem or prefix) with their closest
    /// workspace words, keeping words that are too short to correct or have no close match.
    private func correctedTerms(
        in question: String,
        files: [WorkspaceSearchEngine.ListedFile]
    ) -> ([SearchGrounding.Term], [SearchVocabulary.Correction]) {
        let terms = SearchGrounding.terms(in: question)
        guard terms.contains(where: { TypoCorrection.maxEdits(forLength: $0.word.count) > 0 }) else { return (terms, []) }
        var words: [String: Int] = [:]
        for file in files where Self.groundingExtensions.contains((file.relativePath as NSString).pathExtension.lowercased()) {
            for word in SearchGrounding.identifierWords(file.relativePath) where word.count >= 3 {
                words[word.lowercased(), default: 0] += 1
            }
            for name in symbolsByURL[file.fileURL]?.symbols ?? [] {
                for word in SearchGrounding.identifierWords(name) where word.count >= 3 {
                    words[word.lowercased(), default: 0] += 1
                }
            }
        }
        let stems = Set(words.keys.map(SearchGrounding.stem))
        var output: [SearchGrounding.Term] = []
        var seen = Set<String>()
        var corrections: [SearchVocabulary.Correction] = []
        for term in terms {
            let known = words[term.word] != nil || stems.contains { SearchGrounding.matches(term, wordStem: $0) }
            let suggestions = known ? [] : TypoCorrection.closest(to: term.word, in: words)
            guard !suggestions.isEmpty else {
                if seen.insert(term.stem).inserted { output.append(term) }
                continue
            }
            corrections.append(SearchVocabulary.Correction(typed: term.word, suggestions: suggestions))
            for word in suggestions {
                let corrected = SearchGrounding.Term(word: word, stem: SearchGrounding.stem(word))
                if seen.insert(corrected.stem).inserted { output.append(corrected) }
            }
        }
        return (output, corrections)
    }

    private func rank(_ files: [WorkspaceSearchEngine.ListedFile], terms: [SearchGrounding.Term]) -> [WorkspaceSearchEngine.ListedFile] {
        guard !terms.isEmpty else { return [] }

        var scored: [(file: WorkspaceSearchEngine.ListedFile, score: Double)] = []
        // `git ls-files --cached` still lists files deleted on disk but not staged; skip those.
        for file in files where Self.groundingExtensions.contains((file.relativePath as NSString).pathExtension.lowercased())
            && FileManager.default.fileExists(atPath: file.fileURL.path) {
            let pathWords = SearchGrounding.identifierWords(file.relativePath).map(SearchGrounding.stem)
            let nameWords = SearchGrounding.identifierWords((file.relativePath as NSString).lastPathComponent).map(SearchGrounding.stem)
            var score = 0.0
            for term in terms {
                if nameWords.contains(where: { SearchGrounding.matches(term, wordStem: $0) }) {
                    score += 2
                } else if pathWords.contains(where: { SearchGrounding.matches(term, wordStem: $0) }) {
                    score += 1
                }
            }
            if let symbols = symbolsByURL[file.fileURL]?.symbols, !symbols.isEmpty {
                var symbolTerms = Set<String>()
                for name in symbols {
                    for word in SearchGrounding.identifierWords(name) {
                        let s = SearchGrounding.stem(word)
                        for term in terms where SearchGrounding.matches(term, wordStem: s) {
                            symbolTerms.insert(term.stem)
                        }
                    }
                }
                score += Double(symbolTerms.count) * 0.75
            }
            if score > 0 { scored.append((file, score)) }
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.file.relativePath < rhs.file.relativePath
            }
            .map(\.file)
    }

    // MARK: - Index maintenance

    private func refresh(_ files: [WorkspaceSearchEngine.ListedFile]) {
        var live = Set<URL>()
        for file in files {
            live.insert(file.fileURL)
            let ext = (file.relativePath as NSString).pathExtension.lowercased()
            guard Self.codeExtensions.contains(ext) else { continue }
            let values = try? file.fileURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let modified = values?.contentModificationDate ?? .distantPast
            let size = values?.fileSize ?? 0
            if let entry = symbolsByURL[file.fileURL], entry.modified == modified, entry.size == size { continue }
            guard size <= Self.maxSymbolFileBytes,
                  let data = try? Data(contentsOf: file.fileURL, options: .mappedIfSafe),
                  let text = TextFile.decodeForSearch(data) else {
                symbolsByURL[file.fileURL] = FileEntry(modified: modified, size: size, symbols: [])
                continue
            }
            var symbols: [String] = []
            var seen = Set<String>()
            text.enumerateLines { line, _ in
                if let name = SearchGrounding.declaredName(in: line), seen.insert(name).inserted {
                    symbols.append(name)
                }
            }
            symbolsByURL[file.fileURL] = FileEntry(modified: modified, size: size, symbols: symbols)
        }
        // Drop deleted files of these roots only; other windows' workspaces stay indexed.
        let rootPaths = Set(files.map { $0.rootURL.path.hasSuffix("/") ? $0.rootURL.path : $0.rootURL.path + "/" })
        symbolsByURL = symbolsByURL.filter { url, _ in
            live.contains(url) || !rootPaths.contains { url.path.hasPrefix($0) }
        }
    }
}
