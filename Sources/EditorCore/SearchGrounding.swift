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

    public var symbols: [Symbol]
    public var paths: [String]

    public init(symbols: [Symbol] = [], paths: [String] = []) {
        self.symbols = symbols
        self.paths = paths
    }

    public static let empty = SearchVocabulary()
    public var isEmpty: Bool { symbols.isEmpty && paths.isEmpty }

    /// Compact prompt lines (empty when there is nothing to ground on).
    public var promptLines: [String] {
        var lines: [String] = []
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
        let ranked = await rankedFiles(
            for: question,
            roots: roots,
            respectGitignore: respectGitignore,
            gitExecutable: gitExecutable,
            environment: environment
        )
        let terms = SearchGrounding.terms(in: question)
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
            paths: topPaths.map(\.relativePath)
        )
    }

    /// Workspace files ranked for `question` by words in their paths and declared names.
    public func rankedFiles(
        for question: String,
        roots: [SearchRoot],
        respectGitignore: Bool = true,
        gitExecutable: String? = "/usr/bin/git",
        environment: [String: String]? = nil
    ) async -> [WorkspaceSearchEngine.ListedFile] {
        let files = Array(await WorkspaceSearchEngine.listFiles(
            roots: roots,
            respectGitignore: respectGitignore,
            gitExecutable: gitExecutable,
            environment: environment
        ).prefix(Self.maxIndexedFiles))
        if Task.isCancelled { return [] }
        refresh(files)
        return rank(files, for: question)
    }

    // MARK: - Ranking

    private func rank(_ files: [WorkspaceSearchEngine.ListedFile], for question: String) -> [WorkspaceSearchEngine.ListedFile] {
        let terms = SearchGrounding.terms(in: question)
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
