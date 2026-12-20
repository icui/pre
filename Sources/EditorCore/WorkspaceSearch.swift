import Foundation

/// One folder root searched by Find in Files (the window's main folder or a reference folder).
public struct SearchRoot: Equatable, Hashable, Sendable, Codable {
    public let url: URL
    public let label: String
    public let isMainFolder: Bool

    public init(url: URL, label: String? = nil, isMainFolder: Bool = false) {
        let canonical = FileNode.canonical(url)
        self.url = canonical
        self.label = label ?? canonical.lastPathComponent
        self.isMainFolder = isMainFolder
    }
}

/// Content category filter for Find in Files and AFM3 search plans.
public enum SearchContentScope: String, Equatable, Hashable, Sendable, Codable, CaseIterable {
    case all
    case code
    case tests
    case docs

    public var displayName: String {
        switch self {
        case .all: return "All Files"
        case .code: return "Code"
        case .tests: return "Tests"
        case .docs: return "Docs"
        }
    }

    public func matches(relativePath: String) -> Bool {
        switch self {
        case .all:
            return true
        case .docs:
            return Self.isDocPath(relativePath)
        case .tests:
            return Self.isTestPath(relativePath)
        case .code:
            return !Self.isDocPath(relativePath) && !Self.isTestPath(relativePath)
        }
    }

    /// Deterministic relevance tier for search plans:
    /// implementation/source files (0) before tests (1) before documentation (2).
    static func relevanceTier(for relativePath: String) -> Int {
        if isDocPath(relativePath) { return 2 }
        if isTestPath(relativePath) { return 1 }
        return 0
    }

    private static let docExtensions: Set<String> = ["md", "markdown", "txt", "rst", "adoc"]
    private static let docBasenamePrefixes = ["readme", "changelog", "license", "contributing", "agents"]

    private static func isDocPath(_ relativePath: String) -> Bool {
        let lower = relativePath.lowercased()
        let components = lower.split(separator: "/")
        if components.contains("docs") || components.contains("doc") {
            return true
        }
        guard let last = components.last else { return false }
        let name = String(last)
        if let dot = name.lastIndex(of: ".") {
            let ext = String(name[name.index(after: dot)...])
            if docExtensions.contains(ext) { return true }
        }
        return docBasenamePrefixes.contains { name.hasPrefix($0) }
    }

    private static func isTestPath(_ relativePath: String) -> Bool {
        let lower = relativePath.lowercased()
        let components = lower.split(separator: "/")
        if components.dropLast().contains(where: { $0 == "tests" || $0 == "test" || $0 == "__tests__" || $0 == "specs" }) {
            return true
        }
        guard let last = components.last else { return false }
        let name = String(last)
        let stem: String
        if let dot = name.lastIndex(of: ".") {
            stem = String(name[..<dot])
        } else {
            stem = name
        }
        return stem.hasSuffix("tests")
            || stem.hasSuffix("test")
            || stem.hasSuffix("_test")
            || stem.hasSuffix(".test")
            || stem.hasSuffix("spec")
            || stem.hasSuffix(".spec")
            || stem.hasPrefix("test_")
    }
}

/// Git-based file scope filter for Find in Files and AFM3 search plans.
public enum SearchGitScope: String, Equatable, Hashable, Sendable, Codable, CaseIterable {
    case all
    case modified
    case recent

    public var displayName: String {
        switch self {
        case .all: return "All Files"
        case .modified: return "Modified in Git"
        case .recent: return "Recently Changed"
        }
    }
}

/// One structured search clause inside a multi-clause search plan.
public struct SearchPlanClause: Equatable, Hashable, Sendable, Codable {
    public enum ToolKind: String, Equatable, Hashable, Sendable, Codable, CaseIterable {
        /// Plain literal text search.
        case text
        /// Regular expression search.
        case regex
        /// Symbol or declaration definition search.
        case symbol
        /// File path / filename keyword search.
        case path
        /// File-level AND: all whitespace-separated terms must appear in the same file.
        case coOccurring
    }

    public let tool: ToolKind
    public let query: String
    public let isCaseSensitive: Bool
    public let isWholeWord: Bool

    public init(
        tool: ToolKind,
        query: String,
        isCaseSensitive: Bool = false,
        isWholeWord: Bool = false
    ) {
        self.tool = tool
        self.query = query
        self.isCaseSensitive = isCaseSensitive
        self.isWholeWord = isWholeWord
    }

    public var badgeLabel: String {
        switch tool {
        case .text: return query
        case .regex: return "/\(query)/"
        case .symbol: return "symbol: \(query)"
        case .path: return "path: \(query)"
        case .coOccurring: return "all: \(query)"
        }
    }
}

/// A multi-clause local search plan executed in parallel and merged by file.
public struct SearchPlan: Equatable, Hashable, Sendable, Codable {
    public var clauses: [SearchPlanClause]
    public var includeGlobs: [String]
    public var excludeGlobs: [String]
    public var contentScope: SearchContentScope
    public var gitScope: SearchGitScope
    public var respectGitignore: Bool
    public var maxFileSizeBytes: Int
    public var maxMatchesPerFile: Int
    public var maxTotalMatches: Int

    public init(
        clauses: [SearchPlanClause],
        includeGlobs: [String] = [],
        excludeGlobs: [String] = [],
        contentScope: SearchContentScope = .all,
        gitScope: SearchGitScope = .all,
        respectGitignore: Bool = true,
        maxFileSizeBytes: Int = SearchQuery.defaultMaxFileSizeBytes,
        maxMatchesPerFile: Int = SearchQuery.defaultMaxMatchesPerFile,
        maxTotalMatches: Int = SearchQuery.defaultMaxTotalMatches
    ) {
        self.clauses = clauses
        self.includeGlobs = includeGlobs
        self.excludeGlobs = excludeGlobs
        self.contentScope = contentScope
        self.gitScope = gitScope
        self.respectGitignore = respectGitignore
        self.maxFileSizeBytes = max(1, maxFileSizeBytes)
        self.maxMatchesPerFile = max(1, maxMatchesPerFile)
        self.maxTotalMatches = max(1, maxTotalMatches)
    }
}

/// User-edited query and options for workspace-wide Find in Files.
public struct SearchQuery: Equatable, Hashable, Sendable, Codable {
    public var pattern: String
    public var isRegex: Bool
    public var isCaseSensitive: Bool
    public var isWholeWord: Bool
    public var symbolsOnly: Bool
    public var contentScope: SearchContentScope
    public var gitScope: SearchGitScope
    public var includeGlobs: [String]
    public var excludeGlobs: [String]
    public var respectGitignore: Bool
    public var maxFileSizeBytes: Int
    public var maxMatchesPerFile: Int
    public var maxTotalMatches: Int

    public static let defaultMaxFileSizeBytes = 2 * 1024 * 1024 // 2 MiB
    public static let defaultMaxMatchesPerFile = 500
    public static let defaultMaxTotalMatches = 10_000

    public init(
        pattern: String = "",
        isRegex: Bool = false,
        isCaseSensitive: Bool = false,
        isWholeWord: Bool = false,
        symbolsOnly: Bool = false,
        contentScope: SearchContentScope = .all,
        gitScope: SearchGitScope = .all,
        includeGlobs: [String] = [],
        excludeGlobs: [String] = [],
        respectGitignore: Bool = true,
        maxFileSizeBytes: Int = defaultMaxFileSizeBytes,
        maxMatchesPerFile: Int = defaultMaxMatchesPerFile,
        maxTotalMatches: Int = defaultMaxTotalMatches
    ) {
        self.pattern = pattern
        self.isRegex = isRegex
        self.isCaseSensitive = isCaseSensitive
        self.isWholeWord = isWholeWord
        self.symbolsOnly = symbolsOnly
        self.contentScope = contentScope
        self.gitScope = gitScope
        self.includeGlobs = includeGlobs
        self.excludeGlobs = excludeGlobs
        self.respectGitignore = respectGitignore
        self.maxFileSizeBytes = max(1, maxFileSizeBytes)
        self.maxMatchesPerFile = max(1, maxMatchesPerFile)
        self.maxTotalMatches = max(1, maxTotalMatches)
    }

    /// Splits a comma- or semicolon-separated glob field while preserving `{a,b}` brace groups.
    public static func parseGlobs(_ raw: String) -> [String] {
        var result: [String] = []
        var current = ""
        var braceDepth = 0
        for ch in raw {
            if ch == "{" {
                braceDepth += 1
                current.append(ch)
            } else if ch == "}" {
                braceDepth = max(0, braceDepth - 1)
                current.append(ch)
            } else if (ch == "," || ch == ";") && braceDepth == 0 {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { result.append(trimmed) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { result.append(trimmed) }
        return result
    }
}

/// One match inside a file, with 1-based line and UTF-16 column matching `LineIndex`.
public struct SearchMatch: Identifiable, Equatable, Hashable, Sendable, Codable {
    public var id: String { "\(line):\(column):\(utf16Length)" }
    /// 1-based line number.
    public let line: Int
    /// 1-based UTF-16 column on `line`.
    public let column: Int
    /// UTF-16 length of the matched text.
    public let utf16Length: Int
    /// Display snippet (leading whitespace trimmed and windowed around the match for long lines).
    public let previewText: String
    /// UTF-16 offset of the match inside `previewText`.
    public let previewMatchStart: Int
    /// UTF-16 length of the match inside `previewText`.
    public let previewMatchLength: Int
    /// Optional trimmed preceding line for context (and bounded AFM3 input).
    public let contextBefore: String?
    /// Optional trimmed following line for context (and bounded AFM3 input).
    public let contextAfter: String?

    public init(
        line: Int,
        column: Int,
        utf16Length: Int,
        previewText: String,
        previewMatchStart: Int,
        previewMatchLength: Int,
        contextBefore: String? = nil,
        contextAfter: String? = nil
    ) {
        self.line = line
        self.column = column
        self.utf16Length = utf16Length
        self.previewText = previewText
        self.previewMatchStart = previewMatchStart
        self.previewMatchLength = previewMatchLength
        self.contextBefore = contextBefore
        self.contextAfter = contextAfter
    }
}

/// All matches found in a single file, streamed to the UI as each file completes.
public struct SearchFileResult: Identifiable, Equatable, Hashable, Sendable, Codable {
    public var id: URL { fileURL }
    public let rootURL: URL
    public let rootLabel: String
    public let fileURL: URL
    public let relativePath: String
    public let matches: [SearchMatch]
    public let wasTruncated: Bool

    public init(
        rootURL: URL,
        rootLabel: String,
        fileURL: URL,
        relativePath: String,
        matches: [SearchMatch],
        wasTruncated: Bool = false
    ) {
        self.rootURL = FileNode.canonical(rootURL)
        self.rootLabel = rootLabel
        self.fileURL = FileNode.canonical(fileURL)
        self.relativePath = relativePath
        self.matches = matches
        self.wasTruncated = wasTruncated
    }

    public var fileName: String { fileURL.lastPathComponent }

    /// Parent directory relative to `rootURL`, or `nil` for files directly in the root.
    public var relativeDirectory: String? {
        guard let slash = relativePath.lastIndex(of: "/") else { return nil }
        let dir = String(relativePath[..<slash])
        return dir.isEmpty ? nil : dir
    }
}

/// A match in the displayed order of the result groups.
public struct SearchTarget: Identifiable, Sendable {
    public let file: SearchFileResult
    public let match: SearchMatch
    public var id: String { "\(file.fileURL.path)#\(match.id)" }

    public init(file: SearchFileResult, match: SearchMatch) {
        self.file = file
        self.match = match
    }

    /// Concurrent scans can finish in a different order. Keep surviving groups in place.
    /// If the selected match disappeared, anchor just before it so Next continues from there.
    public static func refreshed(_ incoming: [SearchFileResult], replacing old: [SearchFileResult],
                                 selected: String?, collapsed: Set<URL> = []) -> (files: [SearchFileResult], selection: String?) {
        var byURL = Dictionary(uniqueKeysWithValues: incoming.map { ($0.fileURL, $0) })
        var files = old.compactMap { byURL.removeValue(forKey: $0.fileURL) }
        files.append(contentsOf: incoming.filter { byURL[$0.fileURL] != nil })
        guard let selected else { return (files, nil) }
        let surviving = Set(files.flatMap { file in file.matches.map { SearchTarget(file: file, match: $0).id } })
        if surviving.contains(selected) { return (files, selected) }
        var previous: String?
        for file in old {
            for match in file.matches {
                let id = SearchTarget(file: file, match: match).id
                if id == selected { return (files, previous) }
                if !collapsed.contains(file.fileURL), surviving.contains(id) { previous = id }
            }
        }
        return (files, nil)
    }

    /// Walk the displayed order, wrapping at either end.
    public static func adjacent(in results: [SearchFileResult], collapsed: Set<URL> = [],
                                current: String?, backwards: Bool) -> SearchTarget? {
        var first: SearchTarget?
        var previous: SearchTarget?
        for file in results where !collapsed.contains(file.fileURL) {
            for match in file.matches {
                let target = SearchTarget(file: file, match: match)
                if first == nil { first = target }
                if backwards {
                    if target.id == current, let previous { return previous }
                } else if previous?.id == current { return target }
                previous = target
            }
        }
        return backwards ? previous : first
    }
}

public struct SearchSummary: Equatable, Sendable, Codable {
    public let filesMatched: Int
    public let totalMatches: Int
    public let filesScanned: Int
    public let skippedBinaryFiles: Int
    public var statusLabel: String {
        let skipped = unavailableItems == 0 ? "" : " · \(unavailableItems) unavailable"
        if totalMatches == 0 {
            return "No matches" + skipped
        }
        let matchWord = totalMatches == 1 ? "match" : "matches"
        let fileWord = filesMatched == 1 ? "file" : "files"
        let suffix = wasTruncated ? "+" : ""
        return "\(totalMatches)\(suffix) \(matchWord) in \(filesMatched) \(fileWord)" + skipped
    }

    public let unavailableItems: Int
    public let skippedLargeFiles: Int
    public let wasTruncated: Bool
    public let durationMilliseconds: Double
    public let timeToFirstResultMilliseconds: Double?

    public init(
        filesMatched: Int,
        totalMatches: Int,
        filesScanned: Int,
        skippedBinaryFiles: Int,
        skippedLargeFiles: Int,
        unavailableItems: Int = 0,
        wasTruncated: Bool,
        durationMilliseconds: Double,
        timeToFirstResultMilliseconds: Double?
    ) {
        self.filesMatched = filesMatched
        self.totalMatches = totalMatches
        self.filesScanned = filesScanned
        self.skippedBinaryFiles = skippedBinaryFiles
        self.unavailableItems = unavailableItems
        self.skippedLargeFiles = skippedLargeFiles
        self.wasTruncated = wasTruncated
        self.durationMilliseconds = durationMilliseconds
        self.timeToFirstResultMilliseconds = timeToFirstResultMilliseconds
    }
}

public enum SearchError: Error, Equatable, Sendable {
    case invalidRegex(String)

    public var message: String {
        switch self {
        case .invalidRegex(let detail):
            return detail.isEmpty ? "Invalid regular expression." : "Invalid regular expression: \(detail)"
        }
    }
}

public enum SearchStreamEvent: Equatable, Sendable {
    case fileMatched(SearchFileResult)
    case progress(filesScanned: Int)
    case finished(SearchSummary)
    case failed(SearchError)
}

// MARK: - Step 16/25 AFM3 Hooks (search proposals)

/// Hook for Step 16/25 (AFM3): a structured search plan proposed from a natural-language question,
/// displayed in Find so the user can edit or run it before anything executes.
public struct SearchQueryProposal: Equatable, Sendable, Codable {
    public let question: String
    public let proposedQuery: SearchQuery
    public let clauses: [SearchPlanClause]
    public let explanation: String

    public init(
        question: String,
        proposedQuery: SearchQuery,
        clauses: [SearchPlanClause] = [],
        explanation: String
    ) {
        self.question = question
        self.proposedQuery = proposedQuery
        self.clauses = clauses
        self.explanation = explanation
    }

    /// Executable multi-clause plan derived from `clauses` (or a single clause from `proposedQuery`).
    public var searchPlan: SearchPlan {
        let effectiveClauses: [SearchPlanClause]
        if !clauses.isEmpty {
            effectiveClauses = clauses
        } else {
            let tool: SearchPlanClause.ToolKind = proposedQuery.symbolsOnly
                ? .symbol
                : (proposedQuery.isRegex ? .regex : .text)
            effectiveClauses = [
                SearchPlanClause(
                    tool: tool,
                    query: proposedQuery.pattern,
                    isCaseSensitive: proposedQuery.isCaseSensitive,
                    isWholeWord: proposedQuery.isWholeWord
                )
            ]
        }
        return SearchPlan(
            clauses: effectiveClauses,
            includeGlobs: proposedQuery.includeGlobs,
            excludeGlobs: proposedQuery.excludeGlobs,
            contentScope: proposedQuery.contentScope,
            gitScope: proposedQuery.gitScope,
            respectGitignore: proposedQuery.respectGitignore,
            maxFileSizeBytes: proposedQuery.maxFileSizeBytes,
            maxMatchesPerFile: proposedQuery.maxMatchesPerFile,
            maxTotalMatches: proposedQuery.maxTotalMatches
        )
    }
}

// MARK: - Glob Matching

/// Compiled path glob supporting `*`, `**`, `?`, `[abc]`/`[!a]`, `{a,b}`, leading `/` anchoring,
/// and trailing `/` directory matching.
public struct GlobMatcher: Sendable {
    private let regexes: [NSRegularExpression]

    public init?(pattern: String, caseSensitive: Bool = true) {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = Self.expandBraces(trimmed, limit: 64)
        var compiled: [NSRegularExpression] = []
        let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        for item in expanded {
            let regexString = Self.globToRegex(item)
            guard let regex = try? NSRegularExpression(pattern: regexString, options: options) else { return nil }
            compiled.append(regex)
        }
        self.regexes = compiled
    }

    public func matches(_ relativePath: String) -> Bool {
        let normalized = Self.normalizePath(relativePath)
        let range = NSRange(location: 0, length: (normalized as NSString).length)
        return regexes.contains { $0.firstMatch(in: normalized, options: [], range: range) != nil }
    }

    private static func normalizePath(_ path: String) -> String {
        var p = path
        while p.hasPrefix("./") { p.removeFirst(2) }
        while p.hasPrefix("/") { p.removeFirst() }
        return p
    }

    private static func expandBraces(_ pattern: String, limit: Int) -> [String] {
        var queue = [pattern]
        var expanded: [String] = []
        while let next = queue.first, expanded.count < limit {
            queue.removeFirst()
            guard let open = next.firstIndex(of: "{") else {
                expanded.append(next)
                continue
            }
            var depth = 0
            var close: String.Index?
            var commaIndices: [String.Index] = []
            var idx = open
            while idx < next.endIndex {
                let ch = next[idx]
                if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        close = idx
                        break
                    }
                } else if ch == "," && depth == 1 {
                    commaIndices.append(idx)
                }
                idx = next.index(after: idx)
            }
            guard let close, !commaIndices.isEmpty else {
                expanded.append(next)
                continue
            }
            let prefix = String(next[..<open])
            let suffix = String(next[next.index(after: close)...])
            var parts: [String] = []
            var partStart = next.index(after: open)
            for comma in commaIndices {
                parts.append(String(next[partStart..<comma]))
                partStart = next.index(after: comma)
            }
            parts.append(String(next[partStart..<close]))
            for part in parts where queue.count + expanded.count < limit {
                queue.append(prefix + part + suffix)
            }
        }
        if !queue.isEmpty { expanded.append(contentsOf: queue.prefix(max(0, limit - expanded.count))) }
        return expanded
    }

    private static func globToRegex(_ raw: String) -> String {
        var pattern = raw
        while pattern.hasPrefix("./") { pattern.removeFirst(2) }
        let anchored = pattern.hasPrefix("/")
        if anchored { pattern.removeFirst() }
        let trailingSlash = pattern.hasSuffix("/")
        if trailingSlash { pattern.removeLast() }

        let hasSlash = pattern.contains("/")
        let body = translatePattern(pattern)

        if trailingSlash {
            if anchored || hasSlash {
                return "^\(body)/.*$"
            } else {
                return "^(?:.+/)?\(body)/.*$"
            }
        }
        if anchored || hasSlash {
            return "^\(body)$"
        }
        // Basename pattern (e.g. "*.swift", "README.md") matches at root or in any subdirectory.
        return "^(?:.+/)?\(body)$"
    }

    private static func translatePattern(_ pattern: String) -> String {
        let chars = Array(pattern)
        var out = ""
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "*" {
                if i + 1 < chars.count && chars[i + 1] == "*" {
                    // `**`
                    let prevIsSlash = i > 0 && chars[i - 1] == "/"
                    let nextIsSlash = i + 2 < chars.count && chars[i + 2] == "/"
                    if i == 0 && nextIsSlash {
                        out += "(?:.+/)?"
                        i += 3
                    } else if prevIsSlash && nextIsSlash {
                        // Already emitted `/` for `prevIsSlash`; replace with `(?:/|/.+/)` by removing last `/`
                        if out.hasSuffix("/") { out.removeLast() }
                        out += "(?:/|/.+/)"
                        i += 3
                    } else if prevIsSlash && i + 2 == chars.count {
                        if out.hasSuffix("/") { out.removeLast() }
                        out += "(?:/.*)?"
                        i += 2
                    } else {
                        out += ".*"
                        i += 2
                    }
                } else {
                    out += "[^/]*"
                    i += 1
                }
            } else if c == "?" {
                out += "[^/]"
                i += 1
            } else if c == "[" {
                if let closeIdx = chars[(i + 1)...].firstIndex(of: "]") {
                    var inner = String(chars[(i + 1)..<closeIdx])
                    if inner.hasPrefix("!") {
                        inner = "^" + inner.dropFirst()
                    }
                    out += "[\(inner)]"
                    i = closeIdx + 1
                } else {
                    out += "\\["
                    i += 1
                }
            } else if "\\.+^$|(){}".contains(c) {
                out += "\\\(c)"
                i += 1
            } else {
                out.append(c)
                i += 1
            }
        }
        return out
    }
}

// MARK: - Fallback .gitignore Filter (for non-Git folders)

/// Lightweight `.gitignore` matcher used during directory walks outside a Git repository.
struct GitIgnoreFilter: Sendable {
    struct Rule: Sendable {
        let basePrefix: String // "" for root, or "sub/dir/"
        let isNegated: Bool
        let directoryOnly: Bool
        let matcher: GlobMatcher
    }

    private(set) var rules: [Rule] = []

    init(rules: [Rule] = []) {
        self.rules = rules
    }

    mutating func addRules(from contents: String, relativeDirectory: String) {
        let prefix = relativeDirectory.isEmpty ? "" : (relativeDirectory.hasSuffix("/") ? relativeDirectory : relativeDirectory + "/")
        for rawLine in contents.split(whereSeparator: \.isNewline) {
            var line = String(rawLine)
            if line.hasSuffix("\r") { line.removeLast() }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            var isNegated = false
            if line.hasPrefix("\\#") || line.hasPrefix("\\!") {
                line.removeFirst()
            } else if line.hasPrefix("!") {
                isNegated = true
                line.removeFirst()
            }
            var dirOnly = false
            if line.hasSuffix("/") {
                dirOnly = true
                line.removeLast()
            }
            guard !line.isEmpty else { continue }
            guard let matcher = GlobMatcher(pattern: line, caseSensitive: true) else { continue }
            rules.append(Rule(basePrefix: prefix, isNegated: isNegated, directoryOnly: dirOnly, matcher: matcher))
        }
    }

    func isIgnored(relativePath: String, isDirectory: Bool) -> Bool {
        var ignored = false
        for rule in rules {
            if rule.directoryOnly && !isDirectory { continue }
            let candidate: String
            if rule.basePrefix.isEmpty {
                candidate = relativePath
            } else if relativePath.hasPrefix(rule.basePrefix) {
                candidate = String(relativePath.dropFirst(rule.basePrefix.count))
            } else {
                continue
            }
            if rule.matcher.matches(candidate) {
                ignored = !rule.isNegated
            }
        }
        return ignored
    }
}

// MARK: - Search Engine

public enum WorkspaceSearchEngine {
    /// Path components always skipped even when `.gitignore` is disabled.
    public static let alwaysExcludedComponents: Set<String> = [".git", PreFolder.name, ".DS_Store"]

    /// Streams workspace search results grouped by file, cancelling promptly when the consumer
    /// cancels the stream or its enclosing `Task`.
    public static func search(
        query: SearchQuery,
        roots: [SearchRoot],
        openFileOverrides: [URL: String] = [:],
        gitExecutable: String? = "/usr/bin/git",
        environment: [String: String]? = nil
    ) -> AsyncStream<SearchStreamEvent> {
        stream(openFileOverrides) { overrides, yield in
            await runSearch(query: query, roots: roots, openFileOverrides: overrides,
                            gitExecutable: gitExecutable, environment: environment, yield: yield)
        }
    }

    /// Streams results of a multi-clause `SearchPlan`, executing all clauses across the workspace's
    /// candidate files, merging and deduplicating hits per file, and ordering stronger multi-clause
    /// or symbol/path hits first.
    public static func searchPlan(
        plan: SearchPlan,
        roots: [SearchRoot],
        openFileOverrides: [URL: String] = [:],
        gitExecutable: String? = "/usr/bin/git",
        environment: [String: String]? = nil
    ) -> AsyncStream<SearchStreamEvent> {
        stream(openFileOverrides) { overrides, yield in
            await runSearchPlan(plan: plan, roots: roots, openFileOverrides: overrides,
                            gitExecutable: gitExecutable, environment: environment, yield: yield)
        }
    }

    private static func stream(
        _ openFileOverrides: [URL: String],
        run: @escaping @Sendable ([URL: String], @Sendable (SearchStreamEvent) -> Void) async -> Void
    ) -> AsyncStream<SearchStreamEvent> {
        AsyncStream { continuation in
            let worker = Task.detached(priority: .userInitiated) {
                let overrides = Dictionary(uniqueKeysWithValues: openFileOverrides.map {
                    (FileNode.canonical($0.key), $0.value)
                })
                await run(overrides) { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in worker.cancel() }
        }
    }

    /// Reads a strictly bounded slice of real lines from a workspace file (for read-only inspection
    /// or search refinement without blowing on-device context budgets).
    public static func readBoundedLines(
        fileURL: URL,
        startLine: Int = 1,
        maxLines: Int = 40,
        maxCharacters: Int = 2000,
        overrideText: String? = nil
    ) -> [String] {
        let text: String
        if let overrideText {
            text = overrideText
        } else {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isPackageKey, .fileSizeKey])
            guard values?.isRegularFile == true, values?.isPackage != true else { return [] }
            if let size = values?.fileSize, size > SearchQuery.defaultMaxFileSizeBytes { return [] }
            guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe),
                  data.count <= SearchQuery.defaultMaxFileSizeBytes,
                  let decoded = TextFile.decodeForSearch(data) else {
                return []
            }
            text = decoded
        }

        let nsText = text as NSString
        let ranges = computeLineRanges(in: nsText)
        guard !ranges.isEmpty else { return [] }
        let clampedStart = max(1, min(startLine, ranges.count)) - 1
        let clampedEnd = min(ranges.count, clampedStart + max(1, maxLines))

        var output: [String] = []
        var usedChars = 0
        for idx in clampedStart..<clampedEnd {
            let raw = nsText.substring(with: ranges[idx])
            let trimmed = raw.count > 160 ? String(raw.prefix(160)) + "…" : raw
            let formatted = "L\(idx + 1): \(trimmed)"
            if usedChars + formatted.count > maxCharacters && !output.isEmpty {
                break
            }
            output.append(formatted)
            usedChars += formatted.count + 1
        }
        return output
    }

    /// One searchable workspace file (same discovery and ignore rules as Find in Files).
    public struct ListedFile: Equatable, Hashable, Sendable {
        public let rootURL: URL
        public let fileURL: URL
        public let relativePath: String
    }

    /// Lists the files Find in Files would search, for grounding model prompts in real names.
    public static func listFiles(
        roots: [SearchRoot],
        respectGitignore: Bool = true,
        gitExecutable: String? = "/usr/bin/git",
        environment: [String: String]? = nil
    ) async -> [ListedFile] {
        await discoverCandidates(
            roots: roots,
            includeGlobs: [],
            excludeGlobs: [],
            contentScope: .all,
            gitScope: .all,
            respectGitignore: respectGitignore,
            gitExecutable: gitExecutable,
            environment: environment
        ).files.map { ListedFile(rootURL: $0.root.url, fileURL: $0.fileURL, relativePath: $0.relativePath) }
    }

    /// Lightweight, language-agnostic check for whether a line declares a symbol/type/function.
    public static func isSymbolDeclarationLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("//") || trimmed.hasPrefix("/*") || trimmed.hasPrefix("*")
            || trimmed.hasPrefix("#") || trimmed.hasPrefix("--") || trimmed.hasPrefix("<!--") {
            return false
        }
        // Strip leading attributes like `@MainActor`, `@Published`, `@objc`, etc.
        var rest = trimmed[...]
        while rest.hasPrefix("@") {
            guard let space = rest.firstIndex(where: { $0.isWhitespace }) else { return false }
            rest = rest[space...].drop(while: { $0.isWhitespace })
        }
        let tokens = rest.split(whereSeparator: { $0.isWhitespace || $0 == "(" || $0 == "<" || $0 == ":" })
        guard !tokens.isEmpty else { return false }

        let modifiers: Set<Substring> = [
            "public", "private", "fileprivate", "internal", "open", "package",
            "static", "class", "final", "override", "mutating", "nonmutating",
            "async", "indirect", "nonisolated", "isolated", "convenience", "required",
            "export", "default", "declare", "abstract", "readonly", "const", "virtual",
            "inline", "extern", "pub", "unsafe", "sealed", "data", "suspend", "lazy", "weak", "unowned"
        ]
        let keywords: Set<Substring> = [
            "func", "struct", "class", "enum", "protocol", "actor", "extension",
            "typealias", "associatedtype", "macro", "init", "subscript",
            "def", "fn", "trait", "impl", "mod",
            "function", "interface", "type", "namespace", "module",
            "var", "let", "const", "case"
        ]

        var idx = 0
        while idx < tokens.count && idx < 5 {
            let tok = tokens[idx]
            if keywords.contains(tok) {
                // Avoid matching `class func` twice on `class` if `class` is a modifier,
                // or standalone `let x = ...` when it's clearly a local call? Keep `var`/`let`/`const`
                // since top-level/property definitions are legitimate symbol hits.
                return true
            }
            if modifiers.contains(tok) {
                idx += 1
                continue
            }
            break
        }
        return false
    }

    /// Synchronous single-file search helper (also used directly in unit tests).
    public static func searchText(
        _ text: String,
        matcher: CompiledMatcher,
        maxMatches: Int = SearchQuery.defaultMaxMatchesPerFile
    ) -> (matches: [SearchMatch], wasTruncated: Bool) {
        let nsText = text as NSString
        guard nsText.length > 0 else { return ([], false) }
        // Fast whole-file prefilter: skip files with zero matches without scanning line breaks.
        guard matcher.hasAnyMatch(in: text, nsText: nsText) else { return ([], false) }

        let lineRanges = computeLineRanges(in: nsText)
        var matches: [SearchMatch] = []
        var wasTruncated = false

        for (index, lineRange) in lineRanges.enumerated() {
            if matches.count >= maxMatches {
                wasTruncated = true
                break
            }
            guard lineRange.length > 0 else { continue }
            let rawMatches = matcher.matches(in: text, nsText: nsText, lineRange: lineRange)
            guard !rawMatches.isEmpty else { continue }

            let lineText = nsText.substring(with: lineRange)
            if matcher.symbolsOnly && !isSymbolDeclarationLine(lineText) { continue }
            let beforeText: String? = index > 0 ? trimmedContextLine(nsText.substring(with: lineRanges[index - 1])) : nil
            let afterText: String? = index + 1 < lineRanges.count ? trimmedContextLine(nsText.substring(with: lineRanges[index + 1])) : nil

            for range in rawMatches {
                if matches.count >= maxMatches {
                    wasTruncated = true
                    break
                }
                let localStart = range.location - lineRange.location
                let preview = buildPreview(line: lineText, matchStart: localStart, matchLength: range.length)
                matches.append(SearchMatch(
                    line: index + 1,
                    column: localStart + 1,
                    utf16Length: range.length,
                    previewText: preview.text,
                    previewMatchStart: preview.matchStart,
                    previewMatchLength: preview.matchLength,
                    contextBefore: beforeText,
                    contextAfter: afterText
                ))
            }
        }
        return (matches, wasTruncated)
    }

    // MARK: - Compiled Matcher

    public struct CompiledMatcher: Sendable {
        private let pattern: String
        private let isRegex: Bool
        private let isCaseSensitive: Bool
        private let isWholeWord: Bool
        public let symbolsOnly: Bool
        private let regex: NSRegularExpression?

        public init(query: SearchQuery) throws {
            self.pattern = query.pattern
            self.isRegex = query.isRegex
            self.isCaseSensitive = query.isCaseSensitive
            self.isWholeWord = query.isWholeWord
            self.symbolsOnly = query.symbolsOnly

            if query.isRegex {
                let effectivePattern = query.isWholeWord ? "(?:\\b(?:\(query.pattern))\\b)" : query.pattern
                var options: NSRegularExpression.Options = [.anchorsMatchLines]
                if !query.isCaseSensitive { options.insert(.caseInsensitive) }
                do {
                    self.regex = try NSRegularExpression(pattern: effectivePattern, options: options)
                } catch {
                    throw SearchError.invalidRegex(error.localizedDescription)
                }
            } else {
                self.regex = nil
            }
        }

        func hasAnyMatch(in text: String, nsText: NSString) -> Bool {
            if let regex {
                return regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: nsText.length)) != nil
            }
            let options: NSString.CompareOptions = isCaseSensitive ? [] : [.caseInsensitive]
            return nsText.range(of: pattern, options: options).location != NSNotFound
        }

        func matches(in text: String, nsText: NSString, lineRange: NSRange) -> [NSRange] {
            if let regex {
                return regex.matches(in: text, options: [], range: lineRange)
                    .map(\.range)
                    .filter { $0.length > 0 }
            }
            let options: NSString.CompareOptions = isCaseSensitive ? [] : [.caseInsensitive]
            var results: [NSRange] = []
            var cursor = lineRange.location
            let lineEnd = NSMaxRange(lineRange)
            while cursor < lineEnd {
                let searchRange = NSRange(location: cursor, length: lineEnd - cursor)
                let found = nsText.range(of: pattern, options: options, range: searchRange)
                guard found.location != NSNotFound, found.length > 0 else { break }
                if !isWholeWord || satisfiesWholeWord(nsText: nsText, lineRange: lineRange, match: found) {
                    results.append(found)
                }
                cursor = max(cursor + 1, NSMaxRange(found))
            }
            return results
        }

        private func satisfiesWholeWord(nsText: NSString, lineRange: NSRange, match: NSRange) -> Bool {
            let lineStart = lineRange.location
            let lineEnd = NSMaxRange(lineRange)
            let firstIsWord = Self.isWordUnit(nsText.character(at: match.location))
            let lastIsWord = Self.isWordUnit(nsText.character(at: NSMaxRange(match) - 1))

            let beforeIsWord = match.location > lineStart && Self.isWordUnit(nsText.character(at: match.location - 1))
            let afterIsWord = NSMaxRange(match) < lineEnd && Self.isWordUnit(nsText.character(at: NSMaxRange(match)))

            // Exact `\b` word-boundary semantics on both ends:
            // word char next to non-word char (or line boundary).
            return (beforeIsWord != firstIsWord) && (afterIsWord != lastIsWord)
        }

        private static func isWordUnit(_ unit: unichar) -> Bool {
            if unit == 0x5F { return true } // '_'
            if (unit >= 0x30 && unit <= 0x39) || (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A) {
                return true
            }
            guard let scalar = UnicodeScalar(unit) else { return false }
            return CharacterSet.alphanumerics.contains(scalar)
        }
    }

    // MARK: - Search Orchestration

    private struct CandidateFile: Sendable {
        let root: SearchRoot
        let fileURL: URL
        let relativePath: String
    }

    private enum ScanOutcome: Sendable {
        case matched(SearchFileResult)
        case noMatch
        case skippedBinary
        case skippedLarge
        case unreadable
    }

    private static func runSearch(
        query: SearchQuery,
        roots: [SearchRoot],
        openFileOverrides: [URL: String],
        gitExecutable: String?,
        environment: [String: String]?,
        yield: @Sendable (SearchStreamEvent) -> Void
    ) async {
        let clock = ContinuousClock()
        let startInstant = clock.now

        guard !query.pattern.isEmpty, !roots.isEmpty else {
            yield(.finished(SearchSummary(
                filesMatched: 0, totalMatches: 0, filesScanned: 0,
                skippedBinaryFiles: 0, skippedLargeFiles: 0,
                wasTruncated: false, durationMilliseconds: 0,
                timeToFirstResultMilliseconds: nil
            )))
            return
        }

        let matcher: CompiledMatcher
        do {
            matcher = try CompiledMatcher(query: query)
        } catch let error as SearchError {
            yield(.failed(error))
            return
        } catch {
            yield(.failed(.invalidRegex(error.localizedDescription)))
            return
        }

        let (candidates, inaccessible) = await discoverCandidates(
            roots: roots,
            includeGlobs: query.includeGlobs,
            excludeGlobs: query.excludeGlobs,
            contentScope: query.contentScope,
            gitScope: query.gitScope,
            respectGitignore: query.respectGitignore,
            gitExecutable: gitExecutable,
            environment: environment
        )

        if Task.isCancelled { return }

        var filesMatched = 0
        var totalMatches = 0
        var filesScanned = 0
        var skippedBinary = 0
        var skippedLarge = 0
        var unavailable = inaccessible
        var wasTruncated = false
        var firstResultMs: Double?

        let concurrency = max(2, min(ProcessInfo.processInfo.activeProcessorCount, 8))
        var nextIndex = 0

        await withTaskGroup(of: ScanOutcome.self) { group in
            func enqueueNext() {
                guard !Task.isCancelled, !wasTruncated, nextIndex < candidates.count else { return }
                let candidate = candidates[nextIndex]
                nextIndex += 1
                let overrideText = openFileOverrides[candidate.fileURL]
                group.addTask {
                    scanFile(
                        candidate: candidate,
                        matcher: matcher,
                        maxFileSizeBytes: query.maxFileSizeBytes,
                        maxMatchesPerFile: query.maxMatchesPerFile,
                        overrideText: overrideText
                    )
                }
            }

            for _ in 0..<min(concurrency, candidates.count) {
                enqueueNext()
            }

            while let outcome = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    return
                }
                filesScanned += 1
                switch outcome {
                case .matched(var result):
                    if totalMatches + result.matches.count > query.maxTotalMatches {
                        let allowed = max(0, query.maxTotalMatches - totalMatches)
                        if allowed > 0 {
                            result = SearchFileResult(
                                rootURL: result.rootURL,
                                rootLabel: result.rootLabel,
                                fileURL: result.fileURL,
                                relativePath: result.relativePath,
                                matches: Array(result.matches.prefix(allowed)),
                                wasTruncated: true
                            )
                            filesMatched += 1
                            totalMatches += result.matches.count
                            if firstResultMs == nil { firstResultMs = elapsedMilliseconds(since: startInstant, clock: clock) }
                            yield(.fileMatched(result))
                        }
                        wasTruncated = true
                        group.cancelAll()
                    } else {
                        filesMatched += 1
                        totalMatches += result.matches.count
                        if firstResultMs == nil { firstResultMs = elapsedMilliseconds(since: startInstant, clock: clock) }
                        yield(.fileMatched(result))
                    }
                case .skippedBinary:
                    skippedBinary += 1
                case .skippedLarge:
                    skippedLarge += 1
                case .unreadable:
                    unavailable += 1
                case .noMatch:
                    break
                }

                if filesScanned.isMultiple(of: 100) {
                    yield(.progress(filesScanned: filesScanned))
                }
                enqueueNext()
            }
        }

        if Task.isCancelled { return }

        let elapsedMs = elapsedMilliseconds(since: startInstant, clock: clock)
        yield(.finished(SearchSummary(
            filesMatched: filesMatched,
            totalMatches: totalMatches,
            filesScanned: filesScanned,
            skippedBinaryFiles: skippedBinary,
            skippedLargeFiles: skippedLarge,
            unavailableItems: unavailable,
            wasTruncated: wasTruncated,
            durationMilliseconds: elapsedMs,
            timeToFirstResultMilliseconds: firstResultMs
        )))
    }

    private static func scanFile(
        candidate: CandidateFile,
        matcher: CompiledMatcher,
        maxFileSizeBytes: Int,
        maxMatchesPerFile: Int,
        overrideText: String?
    ) -> ScanOutcome {
        if Task.isCancelled { return .noMatch }
        let text: String
        if let overrideText {
            text = overrideText
        } else {
            let values = try? candidate.fileURL.resourceValues(forKeys: [.isRegularFileKey, .isPackageKey, .fileSizeKey])
            guard values?.isRegularFile == true, values?.isPackage != true else { return .unreadable }
            if let size = values?.fileSize, size > maxFileSizeBytes {
                return .skippedLarge
            }
            guard let data = try? CoordinatedFiles.searchData(candidate.fileURL) else {
                return .unreadable
            }
            if data.count > maxFileSizeBytes {
                return .skippedLarge
            }
            guard let decoded = TextFile.decodeForSearch(data) else {
                return .skippedBinary
            }
            text = decoded
        }

        if Task.isCancelled { return .noMatch }
        let (matches, wasTruncated) = searchText(text, matcher: matcher, maxMatches: maxMatchesPerFile)
        guard !matches.isEmpty else { return .noMatch }
        return .matched(SearchFileResult(
            rootURL: candidate.root.url,
            rootLabel: candidate.root.label,
            fileURL: candidate.fileURL,
            relativePath: candidate.relativePath,
            matches: matches,
            wasTruncated: wasTruncated
        ))
    }

    // MARK: - Multi-Clause Search Plan Execution

    private enum CompiledClause: Sendable {
        case textOrRegex(CompiledMatcher)
        case symbol(CompiledMatcher)
        case path(tokens: [String], glob: GlobMatcher?)
        case coOccurring(terms: [String], isCaseSensitive: Bool)
    }

    private struct PlanFileHit: Sendable {
        let result: SearchFileResult
        let fileTier: Int
        let matchedClauseCount: Int
        let hasSymbolMatch: Bool
        let hasPathMatch: Bool
        let hasNonCommentMatch: Bool
    }

    private enum PlanScanOutcome: Sendable {
        case matched(PlanFileHit)
        case noMatch
        case skippedBinary
        case skippedLarge
        case unreadable
    }

    private static func compileClauses(_ clauses: [SearchPlanClause]) -> [CompiledClause] {
        var compiled: [CompiledClause] = []
        for clause in clauses {
            let trimmed = clause.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            switch clause.tool {
            case .text:
                let q = SearchQuery(pattern: trimmed, isRegex: false, isCaseSensitive: clause.isCaseSensitive, isWholeWord: clause.isWholeWord)
                if let m = try? CompiledMatcher(query: q) { compiled.append(.textOrRegex(m)) }
            case .regex:
                let q = SearchQuery(pattern: trimmed, isRegex: true, isCaseSensitive: clause.isCaseSensitive, isWholeWord: clause.isWholeWord)
                if let m = try? CompiledMatcher(query: q) {
                    compiled.append(.textOrRegex(m))
                } else {
                    let fallback = SearchQuery(pattern: trimmed, isRegex: false, isCaseSensitive: clause.isCaseSensitive, isWholeWord: clause.isWholeWord)
                    if let m = try? CompiledMatcher(query: fallback) { compiled.append(.textOrRegex(m)) }
                }
            case .symbol:
                let isRegex = trimmed.contains("|") || trimmed.contains(".*")
                let q = SearchQuery(pattern: trimmed, isRegex: isRegex, isCaseSensitive: clause.isCaseSensitive, isWholeWord: !isRegex && clause.isWholeWord, symbolsOnly: true)
                if let m = try? CompiledMatcher(query: q) {
                    compiled.append(.symbol(m))
                } else {
                    let fallback = SearchQuery(pattern: trimmed, isRegex: false, isCaseSensitive: clause.isCaseSensitive, isWholeWord: clause.isWholeWord, symbolsOnly: true)
                    if let m = try? CompiledMatcher(query: fallback) { compiled.append(.symbol(m)) }
                }
            case .path:
                let hasGlobChars = trimmed.contains("*") || trimmed.contains("?") || trimmed.contains("{")
                let glob = hasGlobChars ? GlobMatcher(pattern: trimmed, caseSensitive: false) : nil
                let tokens = trimmed
                    .lowercased()
                    .split(whereSeparator: { $0.isWhitespace || $0 == "/" || $0 == "," })
                    .map(String.init)
                    .filter { !$0.isEmpty }
                if glob != nil || !tokens.isEmpty {
                    compiled.append(.path(tokens: tokens, glob: glob))
                }
            case .coOccurring:
                let terms = trimmed
                    .split(whereSeparator: { $0.isWhitespace || $0 == "," })
                    .map(String.init)
                    .filter { $0.count >= 2 }
                var seen = Set<String>()
                let unique = terms.filter { seen.insert($0.lowercased()).inserted }
                if unique.count >= 2 {
                    compiled.append(.coOccurring(terms: Array(unique.prefix(5)), isCaseSensitive: clause.isCaseSensitive))
                } else if let single = unique.first {
                    let q = SearchQuery(pattern: single, isRegex: false, isCaseSensitive: clause.isCaseSensitive, isWholeWord: clause.isWholeWord)
                    if let m = try? CompiledMatcher(query: q) { compiled.append(.textOrRegex(m)) }
                }
            }
        }
        return compiled
    }

    private static func runSearchPlan(
        plan: SearchPlan,
        roots: [SearchRoot],
        openFileOverrides: [URL: String],
        gitExecutable: String?,
        environment: [String: String]?,
        yield: @Sendable (SearchStreamEvent) -> Void
    ) async {
        let clock = ContinuousClock()
        let startInstant = clock.now
        let compiled = compileClauses(plan.clauses)

        guard !compiled.isEmpty, !roots.isEmpty else {
            yield(.finished(SearchSummary(
                filesMatched: 0, totalMatches: 0, filesScanned: 0,
                skippedBinaryFiles: 0, skippedLargeFiles: 0,
                wasTruncated: false, durationMilliseconds: 0,
                timeToFirstResultMilliseconds: nil
            )))
            return
        }

        let (candidates, inaccessible) = await discoverCandidates(
            roots: roots,
            includeGlobs: plan.includeGlobs,
            excludeGlobs: plan.excludeGlobs,
            contentScope: plan.contentScope,
            gitScope: plan.gitScope,
            respectGitignore: plan.respectGitignore,
            gitExecutable: gitExecutable,
            environment: environment
        )
        if Task.isCancelled { return }

        var hits: [PlanFileHit] = []
        var filesScanned = 0
        var skippedBinary = 0
        var skippedLarge = 0
        var unavailable = inaccessible

        let concurrency = max(2, min(ProcessInfo.processInfo.activeProcessorCount, 8))
        var nextIndex = 0

        await withTaskGroup(of: PlanScanOutcome.self) { group in
            func enqueueNext() {
                guard !Task.isCancelled, nextIndex < candidates.count else { return }
                let candidate = candidates[nextIndex]
                nextIndex += 1
                let overrideText = openFileOverrides[candidate.fileURL]
                group.addTask {
                    scanFileForPlan(
                        candidate: candidate,
                        clauses: compiled,
                        maxFileSizeBytes: plan.maxFileSizeBytes,
                        maxMatchesPerFile: plan.maxMatchesPerFile,
                        overrideText: overrideText
                    )
                }
            }

            for _ in 0..<min(concurrency, candidates.count) {
                enqueueNext()
            }

            while let outcome = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    return
                }
                filesScanned += 1
                switch outcome {
                case .matched(let hit):
                    hits.append(hit)
                case .skippedBinary:
                    skippedBinary += 1
                case .skippedLarge:
                    skippedLarge += 1
                case .unreadable:
                    unavailable += 1
                case .noMatch:
                    break
                }
                if filesScanned.isMultiple(of: 100) {
                    yield(.progress(filesScanned: filesScanned))
                }
                enqueueNext()
            }
        }

        if Task.isCancelled { return }

        // Deterministic relevance order: code before tests before docs, then multi-clause,
        // symbol/path, and non-comment hits first.
        hits.sort { lhs, rhs in
            if lhs.fileTier != rhs.fileTier {
                return lhs.fileTier < rhs.fileTier
            }
            if lhs.matchedClauseCount != rhs.matchedClauseCount {
                return lhs.matchedClauseCount > rhs.matchedClauseCount
            }
            if lhs.hasSymbolMatch != rhs.hasSymbolMatch {
                return lhs.hasSymbolMatch && !rhs.hasSymbolMatch
            }
            if lhs.hasPathMatch != rhs.hasPathMatch {
                return lhs.hasPathMatch && !rhs.hasPathMatch
            }
            if lhs.hasNonCommentMatch != rhs.hasNonCommentMatch {
                return lhs.hasNonCommentMatch && !rhs.hasNonCommentMatch
            }
            let lhsScore = min(lhs.result.matches.count, 10)
            let rhsScore = min(rhs.result.matches.count, 10)
            if lhsScore != rhsScore {
                return lhsScore > rhsScore
            }
            return lhs.result.relativePath.localizedStandardCompare(rhs.result.relativePath) == .orderedAscending
        }

        var filesMatched = 0
        var totalMatches = 0
        var wasTruncated = false
        var firstResultMs: Double?

        for hit in hits {
            if Task.isCancelled { return }
            var result = hit.result
            if totalMatches + result.matches.count > plan.maxTotalMatches {
                let allowed = max(0, plan.maxTotalMatches - totalMatches)
                if allowed > 0 {
                    result = SearchFileResult(
                        rootURL: result.rootURL,
                        rootLabel: result.rootLabel,
                        fileURL: result.fileURL,
                        relativePath: result.relativePath,
                        matches: Array(result.matches.prefix(allowed)),
                        wasTruncated: true
                    )
                    filesMatched += 1
                    totalMatches += result.matches.count
                    if firstResultMs == nil { firstResultMs = elapsedMilliseconds(since: startInstant, clock: clock) }
                    yield(.fileMatched(result))
                }
                wasTruncated = true
                break
            }
            filesMatched += 1
            totalMatches += result.matches.count
            if firstResultMs == nil { firstResultMs = elapsedMilliseconds(since: startInstant, clock: clock) }
            yield(.fileMatched(result))
        }

        let elapsedMs = elapsedMilliseconds(since: startInstant, clock: clock)
        yield(.finished(SearchSummary(
            filesMatched: filesMatched,
            totalMatches: totalMatches,
            filesScanned: filesScanned,
            skippedBinaryFiles: skippedBinary,
            skippedLargeFiles: skippedLarge,
            unavailableItems: unavailable,
            wasTruncated: wasTruncated,
            durationMilliseconds: elapsedMs,
            timeToFirstResultMilliseconds: firstResultMs
        )))
    }

    private static func scanFileForPlan(
        candidate: CandidateFile,
        clauses: [CompiledClause],
        maxFileSizeBytes: Int,
        maxMatchesPerFile: Int,
        overrideText: String?
    ) -> PlanScanOutcome {
        if Task.isCancelled { return .noMatch }

        let loweredPath = candidate.relativePath.lowercased()
        var pathClauseHits = 0
        var needsContentScan = false
        for clause in clauses {
            switch clause {
            case .path(let tokens, let glob):
                let matchesGlob = glob?.matches(candidate.relativePath) ?? false
                let matchesTokens = !tokens.isEmpty && tokens.allSatisfy { loweredPath.contains($0) }
                if matchesGlob || matchesTokens {
                    pathClauseHits += 1
                }
            case .textOrRegex, .symbol, .coOccurring:
                needsContentScan = true
            }
        }

        if pathClauseHits == 0 && !needsContentScan {
            return .noMatch
        }

        let text: String
        if let overrideText {
            text = overrideText
        } else {
            let values = try? candidate.fileURL.resourceValues(forKeys: [.isRegularFileKey, .isPackageKey, .fileSizeKey])
            guard values?.isRegularFile == true, values?.isPackage != true else { return .unreadable }
            if let size = values?.fileSize, size > maxFileSizeBytes {
                return .skippedLarge
            }
            guard let data = try? CoordinatedFiles.searchData(candidate.fileURL) else {
                return .unreadable
            }
            if data.count > maxFileSizeBytes {
                return .skippedLarge
            }
            guard let decoded = TextFile.decodeForSearch(data) else {
                return .skippedBinary
            }
            text = decoded
        }

        if Task.isCancelled { return .noMatch }

        var matchedClauseCount = pathClauseHits
        var hasSymbolMatch = false
        let hasPathMatch = pathClauseHits > 0
        var mergedMatches: [SearchMatch] = []
        var seenPositions = Set<String>()
        var wasTruncated = false

        func appendUnique(_ newMatches: [SearchMatch], truncated: Bool) {
            if truncated { wasTruncated = true }
            for match in newMatches {
                let key = "\(match.line):\(match.column)"
                if seenPositions.insert(key).inserted {
                    mergedMatches.append(match)
                }
            }
        }

        for clause in clauses {
            if Task.isCancelled { return .noMatch }
            switch clause {
            case .path:
                continue
            case .textOrRegex(let matcher):
                let (m, trunc) = searchText(text, matcher: matcher, maxMatches: maxMatchesPerFile)
                if !m.isEmpty {
                    matchedClauseCount += 1
                    appendUnique(m, truncated: trunc)
                }
            case .symbol(let matcher):
                let (m, trunc) = searchText(text, matcher: matcher, maxMatches: maxMatchesPerFile)
                if !m.isEmpty {
                    matchedClauseCount += 1
                    hasSymbolMatch = true
                    appendUnique(m, truncated: trunc)
                }
            case .coOccurring(let terms, let isCaseSensitive):
                let (m, trunc) = searchCoOccurring(text, terms: terms, isCaseSensitive: isCaseSensitive, maxMatches: maxMatchesPerFile)
                if !m.isEmpty {
                    matchedClauseCount += 1
                    appendUnique(m, truncated: trunc)
                }
            }
        }

        // If a path clause matched but no content clause matched, anchor to the first real declaration
        // or first non-empty line in the file so the user can jump directly to a verified line.
        if hasPathMatch && mergedMatches.isEmpty {
            if let anchor = firstAnchoredLineMatch(in: text) {
                mergedMatches.append(anchor)
            }
        }

        guard !mergedMatches.isEmpty else { return .noMatch }
        mergedMatches.sort { lhs, rhs in
            if lhs.line != rhs.line { return lhs.line < rhs.line }
            return lhs.column < rhs.column
        }
        if mergedMatches.count > maxMatchesPerFile {
            mergedMatches = Array(mergedMatches.prefix(maxMatchesPerFile))
            wasTruncated = true
        }

        let fileResult = SearchFileResult(
            rootURL: candidate.root.url,
            rootLabel: candidate.root.label,
            fileURL: candidate.fileURL,
            relativePath: candidate.relativePath,
            matches: mergedMatches,
            wasTruncated: wasTruncated
        )
        let hasNonCommentMatch = mergedMatches.contains { !isLikelyCommentLine($0.previewText) }
        return .matched(PlanFileHit(
            result: fileResult,
            fileTier: SearchContentScope.relevanceTier(for: candidate.relativePath),
            matchedClauseCount: matchedClauseCount,
            hasSymbolMatch: hasSymbolMatch,
            hasPathMatch: hasPathMatch,
            hasNonCommentMatch: hasNonCommentMatch
        ))
    }

    private static func isLikelyCommentLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("//")
            || trimmed.hasPrefix("/*")
            || trimmed.hasPrefix("*")
            || trimmed.hasPrefix("#")
            || trimmed.hasPrefix("--")
    }

    private static func searchCoOccurring(
        _ text: String,
        terms: [String],
        isCaseSensitive: Bool,
        maxMatches: Int
    ) -> (matches: [SearchMatch], wasTruncated: Bool) {
        let nsText = text as NSString
        guard nsText.length > 0, terms.count >= 2 else { return ([], false) }
        let compareOptions: NSString.CompareOptions = isCaseSensitive ? [] : [.caseInsensitive]

        // Fast whole-file prefilter: every term must occur at least once in the file.
        for term in terms {
            if nsText.range(of: term, options: compareOptions).location == NSNotFound {
                return ([], false)
            }
        }

        let lineRanges = computeLineRanges(in: nsText)
        var multiTermLineMatches: [SearchMatch] = []
        var singleTermLineMatches: [SearchMatch] = []

        for (index, lineRange) in lineRanges.enumerated() {
            guard lineRange.length > 0 else { continue }
            var firstHit: NSRange?
            var distinctTermsOnLine = 0
            for term in terms {
                let found = nsText.range(of: term, options: compareOptions, range: lineRange)
                if found.location != NSNotFound && found.length > 0 {
                    distinctTermsOnLine += 1
                    if firstHit == nil || found.location < firstHit!.location {
                        firstHit = found
                    }
                }
            }
            guard let hit = firstHit else { continue }
            let lineText = nsText.substring(with: lineRange)
            let beforeText: String? = index > 0 ? trimmedContextLine(nsText.substring(with: lineRanges[index - 1])) : nil
            let afterText: String? = index + 1 < lineRanges.count ? trimmedContextLine(nsText.substring(with: lineRanges[index + 1])) : nil
            let localStart = hit.location - lineRange.location
            let preview = buildPreview(line: lineText, matchStart: localStart, matchLength: hit.length)
            let match = SearchMatch(
                line: index + 1,
                column: localStart + 1,
                utf16Length: hit.length,
                previewText: preview.text,
                previewMatchStart: preview.matchStart,
                previewMatchLength: preview.matchLength,
                contextBefore: beforeText,
                contextAfter: afterText
            )
            if distinctTermsOnLine >= 2 {
                multiTermLineMatches.append(match)
            } else if singleTermLineMatches.count < maxMatches {
                singleTermLineMatches.append(match)
            }
        }

        // Prefer lines where multiple terms appear together, then top up with single-term lines.
        var combined = multiTermLineMatches
        let remaining = max(0, maxMatches - combined.count)
        if remaining > 0 {
            combined.append(contentsOf: singleTermLineMatches.prefix(remaining))
        }
        let truncated = (multiTermLineMatches.count + singleTermLineMatches.count) > maxMatches
        if combined.count > maxMatches {
            combined = Array(combined.prefix(maxMatches))
        }
        return (combined, truncated)
    }

    private static func firstAnchoredLineMatch(in text: String) -> SearchMatch? {
        let nsText = text as NSString
        guard nsText.length > 0 else { return nil }
        let lineRanges = computeLineRanges(in: nsText)
        var firstNonEmpty: (index: Int, line: String)?
        for (index, range) in lineRanges.prefix(80).enumerated() {
            guard range.length > 0 else { continue }
            let lineText = nsText.substring(with: range)
            let trimmed = lineText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if firstNonEmpty == nil { firstNonEmpty = (index, lineText) }
            if isSymbolDeclarationLine(lineText) {
                let preview = buildPreview(line: lineText, matchStart: 0, matchLength: 0)
                return SearchMatch(
                    line: index + 1,
                    column: 1,
                    utf16Length: 0,
                    previewText: preview.text,
                    previewMatchStart: 0,
                    previewMatchLength: 0
                )
            }
        }
        guard let fallback = firstNonEmpty else { return nil }
        let preview = buildPreview(line: fallback.line, matchStart: 0, matchLength: 0)
        return SearchMatch(
            line: fallback.index + 1,
            column: 1,
            utf16Length: 0,
            previewText: preview.text,
            previewMatchStart: 0,
            previewMatchLength: 0
        )
    }

    // MARK: - File Discovery

    private static func discoverCandidates(
        roots: [SearchRoot],
        includeGlobs: [String],
        excludeGlobs: [String],
        contentScope: SearchContentScope,
        gitScope: SearchGitScope,
        respectGitignore: Bool,
        gitExecutable: String?,
        environment: [String: String]?
    ) async -> (files: [CandidateFile], inaccessible: Int) {
        var inaccessible = 0
        let includeMatchers = includeGlobs.compactMap { GlobMatcher(pattern: $0) }
        let excludeMatchers = excludeGlobs.compactMap { GlobMatcher(pattern: $0) }

        var candidates: [CandidateFile] = []
        var seenFiles = Set<URL>()

        for root in roots {
            if Task.isCancelled { return ([], 0) }
            let gitAllowed: Set<String>? = await gitScopedPaths(
                in: root.url,
                scope: gitScope,
                gitExecutable: gitExecutable,
                environment: environment
            )
            if Task.isCancelled { return ([], 0) }
            if let gitAllowed, gitAllowed.isEmpty {
                continue
            }

            let discovered = await discoverFiles(
                in: root,
                respectGitignore: respectGitignore,
                gitExecutable: gitExecutable,
                environment: environment
            )
            if Task.isCancelled { return ([], 0) }
            inaccessible += discovered.inaccessible
            for rel in discovered.files {
                if let gitAllowed, !gitAllowed.contains(rel) {
                    continue
                }
                if !contentScope.matches(relativePath: rel) {
                    continue
                }
                if !includeMatchers.isEmpty && !includeMatchers.contains(where: { $0.matches(rel) }) {
                    continue
                }
                if excludeMatchers.contains(where: { $0.matches(rel) }) {
                    continue
                }
                let fileURL = FileNode.canonical(root.url.appending(path: rel, directoryHint: .notDirectory))
                if seenFiles.insert(fileURL).inserted {
                    candidates.append(CandidateFile(root: root, fileURL: fileURL, relativePath: rel))
                }
            }
        }
        return (candidates, inaccessible)
    }

    private static func gitScopedPaths(
        in root: URL,
        scope: SearchGitScope,
        gitExecutable: String?,
        environment: [String: String]?
    ) async -> Set<String>? {
        guard scope != .all else { return nil }
        // A Git filter admits only files Git reports; a root without Git (or where Git fails)
        // contributes nothing rather than every file.
        guard let gitPath = gitExecutable, !gitPath.isEmpty else { return [] }

        let statusRequest = ProcessRequest(
            executable: gitPath,
            arguments: ["-C", root.path, "status", "--porcelain", "-z", "-uall"],
            workingDirectory: root,
            environment: environment
        )
        let statusOutput = await ProcessRunner.shared.run(statusRequest, timeout: 10)
        guard !Task.isCancelled, statusOutput.outcome.isSuccess else { return [] }

        var paths = Set<String>()
        let chunks = statusOutput.stdout.split(separator: 0, omittingEmptySubsequences: true)
        var idx = 0
        while idx < chunks.count {
            if let entry = String(data: chunks[idx], encoding: .utf8), entry.count > 3 {
                let statusCode = entry.prefix(2)
                let rel = String(entry.dropFirst(3))
                if !rel.isEmpty { paths.insert(rel) }
                // Renamed/copied entries emit a second NUL-delimited path (the original path); skip it.
                if statusCode.contains("R") || statusCode.contains("C") {
                    idx += 1
                }
            }
            idx += 1
        }

        if scope == .recent {
            let logRequest = ProcessRequest(
                executable: gitPath,
                // `-z` prints raw, NUL-separated paths; without it Git quotes and escapes non-ASCII names.
                arguments: ["-C", root.path, "log", "-z", "-n", "20", "--name-only", "--pretty=format:"],
                workingDirectory: root,
                environment: environment
            )
            let logOutput = await ProcessRunner.shared.run(logRequest, timeout: 10)
            if !Task.isCancelled, logOutput.outcome.isSuccess {
                for chunk in logOutput.stdout.split(separator: 0, omittingEmptySubsequences: true) {
                    if let rel = String(data: chunk, encoding: .utf8), !rel.isEmpty { paths.insert(rel) }
                }
            }
        }

        // Status and log print paths from the repository root, while file discovery (`ls-files`)
        // lists them from `root`. When `root` is a subfolder of the repo, keep only its paths.
        let prefixRequest = ProcessRequest(
            executable: gitPath,
            arguments: ["-C", root.path, "rev-parse", "--show-prefix"],
            workingDirectory: root,
            environment: environment
        )
        let prefixOutput = await ProcessRunner.shared.run(prefixRequest, timeout: 10)
        let prefix = String(data: prefixOutput.stdout, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard prefixOutput.outcome.isSuccess, !prefix.isEmpty else { return paths }
        return Set(paths.compactMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil })
    }

    private static func discoverFiles(
        in root: SearchRoot,
        respectGitignore: Bool,
        gitExecutable: String?,
        environment: [String: String]?
    ) async -> (files: [String], inaccessible: Int) {
        if respectGitignore, let gitPath = gitExecutable, !gitPath.isEmpty {
            if let gitFiles = await discoverWithGit(root: root.url, gitExecutable: gitPath, environment: environment) {
                return (gitFiles, 0)
            }
        }
        return walkFiles(root: root.url, respectGitignore: respectGitignore)
    }

    private static func discoverWithGit(
        root: URL,
        gitExecutable: String,
        environment: [String: String]?
    ) async -> [String]? {
        let request = ProcessRequest(
            executable: gitExecutable,
            arguments: ["-C", root.path, "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
            workingDirectory: root,
            environment: environment
        )
        let output = await ProcessRunner.shared.run(request, timeout: 15)
        guard !Task.isCancelled, output.outcome.isSuccess else { return nil }
        var paths: [String] = []
        for chunk in output.stdout.split(separator: 0, omittingEmptySubsequences: true) {
            guard let rel = String(data: chunk, encoding: .utf8), !rel.isEmpty else { continue }
            if hasExcludedComponent(rel) { continue }
            paths.append(rel)
        }
        return paths
    }

    static func discoverWithWalk(root: URL, respectGitignore: Bool) -> [String] {
        walkFiles(root: root, respectGitignore: respectGitignore).files
    }

    private static func walkFiles(root: URL, respectGitignore: Bool) -> (files: [String], inaccessible: Int) {
        var inaccessible = 0
        let fileManager = FileManager.default
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        var rootFilter = GitIgnoreFilter()
        if respectGitignore {
            let rootIgnore = resolvedRoot.appending(path: ".gitignore", directoryHint: .notDirectory)
            if let data = try? CoordinatedFiles.searchData(rootIgnore), let content = String(data: data, encoding: .utf8) {
                rootFilter.addRules(from: content, relativeDirectory: "")
            }
        }

        var results: [String] = []
        func walk(directory: URL, relativeDir: String, filter: GitIgnoreFilter) {
            if Task.isCancelled { return }
            let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isPackageKey, .isSymbolicLinkKey]
            guard let children = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else {
                inaccessible += 1
                return
            }
            let sorted = children.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for child in sorted {
                if Task.isCancelled { return }
                let name = child.lastPathComponent
                if alwaysExcludedComponents.contains(name) { continue }
                let relPath = relativeDir.isEmpty ? name : "\(relativeDir)/\(name)"
                let values = try? child.resourceValues(forKeys: Set(keys))
                if values?.isSymbolicLink == true { continue }
                let isPackage = values?.isPackage == true
                let isDir = (values?.isDirectory == true) && !isPackage

                if respectGitignore && filter.isIgnored(relativePath: relPath, isDirectory: isDir) {
                    continue
                }
                if isDir {
                    var childFilter = filter
                    if respectGitignore {
                        let nestedIgnore = child.appending(path: ".gitignore", directoryHint: .notDirectory)
                        if let data = try? CoordinatedFiles.searchData(nestedIgnore), let content = String(data: data, encoding: .utf8) {
                            childFilter.addRules(from: content, relativeDirectory: relPath)
                        }
                    }
                    walk(directory: child, relativeDir: relPath, filter: childFilter)
                } else if values?.isRegularFile == true && !isPackage {
                    results.append(relPath)
                }
            }
        }
        walk(directory: resolvedRoot, relativeDir: "", filter: rootFilter)
        return (results, inaccessible)
    }

    public static func hasExcludedComponent(_ relativePath: String) -> Bool {
        relativePath.split(separator: "/").contains { alwaysExcludedComponents.contains(String($0)) }
    }

    // MARK: - Line Splitting & Preview Building

    /// Computes UTF-16 content ranges per line, matching `LineIndex` (`\r\n`, `\n`, lone `\r`).
    private static func computeLineRanges(in text: NSString) -> [NSRange] {
        let length = text.length
        var ranges: [NSRange] = []
        var lineStart = 0
        var i = 0
        while i < length {
            let c = text.character(at: i)
            if c == 0x0A {
                ranges.append(NSRange(location: lineStart, length: i - lineStart))
                i += 1
                lineStart = i
            } else if c == 0x0D {
                ranges.append(NSRange(location: lineStart, length: i - lineStart))
                if i + 1 < length && text.character(at: i + 1) == 0x0A {
                    i += 2
                } else {
                    i += 1
                }
                lineStart = i
            } else {
                i += 1
            }
        }
        if lineStart <= length {
            ranges.append(NSRange(location: lineStart, length: length - lineStart))
        }
        return ranges
    }

    private static func trimmedContextLine(_ raw: String, limit: Int = 160) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count <= limit { return trimmed }
        return String(trimmed.prefix(limit)) + "…"
    }

    private static func buildPreview(
        line: String,
        matchStart: Int,
        matchLength: Int,
        maxLength: Int = 180
    ) -> (text: String, matchStart: Int, matchLength: Int) {
        let nsLine = line as NSString
        let total = nsLine.length
        guard total > 0 else { return ("", 0, 0) }

        // Trim leading spaces/tabs (without ever cutting into the match itself).
        var leadingTrim = 0
        while leadingTrim < min(matchStart, total) {
            let c = nsLine.character(at: leadingTrim)
            if c == 0x20 || c == 0x09 {
                leadingTrim += 1
            } else {
                break
            }
        }

        let trimmedLength = total - leadingTrim
        let relativeMatchStart = max(0, matchStart - leadingTrim)

        if trimmedLength <= maxLength {
            let snippet = nsLine.substring(from: leadingTrim)
            let clampedLen = min(matchLength, max(0, (snippet as NSString).length - relativeMatchStart))
            return (snippet, relativeMatchStart, clampedLen)
        }

        // Window around the match on long lines, keeping surrogate pairs intact.
        let contextBefore = 40
        var windowStart = leadingTrim
        var hasPrefixEllipsis = false
        if relativeMatchStart > contextBefore {
            windowStart = leadingTrim + relativeMatchStart - contextBefore
            let composed = nsLine.rangeOfComposedCharacterSequence(at: min(windowStart, total - 1))
            windowStart = composed.location
            hasPrefixEllipsis = windowStart > leadingTrim
        }

        var windowEnd = min(total, windowStart + maxLength)
        let hasSuffixEllipsis = windowEnd < total
        if windowEnd < total && windowEnd > windowStart {
            let composed = nsLine.rangeOfComposedCharacterSequence(at: windowEnd - 1)
            if NSMaxRange(composed) > windowEnd {
                windowEnd = composed.location
            }
        }
        if windowEnd <= windowStart { windowEnd = min(total, windowStart + max(1, matchLength)) }

        var snippet = nsLine.substring(with: NSRange(location: windowStart, length: windowEnd - windowStart))
        var offsetInSnippet = matchStart - windowStart
        if hasPrefixEllipsis {
            snippet = "…" + snippet
            offsetInSnippet += 1 // "…" is 1 UTF-16 code unit (U+2026)
        }
        if hasSuffixEllipsis {
            snippet += "…"
        }
        let snippetLen = (snippet as NSString).length
        let clampedStart = max(0, min(snippetLen, offsetInSnippet))
        let clampedLen = max(0, min(snippetLen - clampedStart, matchLength))
        return (snippet, clampedStart, clampedLen)
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant, clock: ContinuousClock) -> Double {
        let elapsed = start.duration(to: clock.now)
        return Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
    }
}
