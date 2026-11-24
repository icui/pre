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

/// User-edited query and options for workspace-wide Find in Files.
public struct SearchQuery: Equatable, Hashable, Sendable, Codable {
    public var pattern: String
    public var isRegex: Bool
    public var isCaseSensitive: Bool
    public var isWholeWord: Bool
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

/// Summary reported when a search run completes.
public struct SearchSummary: Equatable, Sendable, Codable {
    public let filesMatched: Int
    public let totalMatches: Int
    public let filesScanned: Int
    public let skippedBinaryFiles: Int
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
        wasTruncated: Bool,
        durationMilliseconds: Double,
        timeToFirstResultMilliseconds: Double?
    ) {
        self.filesMatched = filesMatched
        self.totalMatches = totalMatches
        self.filesScanned = filesScanned
        self.skippedBinaryFiles = skippedBinaryFiles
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

// MARK: - Step 16 AFM3 Hooks (bounded context, proposals, result reordering)

/// Hook for Step 16 (AFM3): a structured search proposed from a natural-language question,
/// displayed in the Find view so the user can edit and run it before anything executes.
public struct SearchQueryProposal: Equatable, Sendable, Codable {
    public let question: String
    public let proposedQuery: SearchQuery
    public let explanation: String

    public init(question: String, proposedQuery: SearchQuery, explanation: String) {
        self.question = question
        self.proposedQuery = proposedQuery
        self.explanation = explanation
    }
}

/// Bounded per-file summary sent to AFM3 for optional result reordering (matched lines only,
/// never whole files; DESIGN.md §Intelligence).
public struct SearchModelFileSummary: Equatable, Sendable, Codable {
    public struct SampleLine: Equatable, Sendable, Codable {
        public let line: Int
        public let text: String

        public init(line: Int, text: String) {
            self.line = line
            self.text = text
        }
    }

    public let key: String
    public let relativePath: String
    public let rootLabel: String
    public let matchCount: Int
    public let sampleLines: [SampleLine]

    public init(key: String, relativePath: String, rootLabel: String, matchCount: Int, sampleLines: [SampleLine]) {
        self.key = key
        self.relativePath = relativePath
        self.rootLabel = rootLabel
        self.matchCount = matchCount
        self.sampleLines = sampleLines
    }
}

public extension SearchFileResult {
    /// Stable key matching `SearchModelReordering` across multiple roots.
    var modelKey: String { fileURL.path }

    /// Produces a compact, bounded summary of matched lines for Step 16 AFM3 reordering.
    func modelSummary(maxSamples: Int = 5, maxLineLength: Int = 120) -> SearchModelFileSummary {
        let samples = matches.prefix(max(1, maxSamples)).map { match in
            let text = match.previewText.count > maxLineLength
                ? String(match.previewText.prefix(maxLineLength)) + "…"
                : match.previewText
            return SearchModelFileSummary.SampleLine(line: match.line, text: text)
        }
        return SearchModelFileSummary(
            key: modelKey,
            relativePath: relativePath,
            rootLabel: rootLabel,
            matchCount: matches.count,
            sampleLines: Array(samples)
        )
    }
}

/// Bounded context payload exposed by Find in Files to Step 16's on-device model.
public struct SearchModelContext: Equatable, Sendable, Codable {
    public let query: SearchQuery
    public let files: [SearchModelFileSummary]

    public init(query: SearchQuery, files: [SearchModelFileSummary]) {
        self.query = query
        self.files = files
    }

    public static func build(
        query: SearchQuery,
        results: [SearchFileResult],
        maxFiles: Int = 40,
        maxSamplesPerFile: Int = 5,
        maxLineLength: Int = 120
    ) -> SearchModelContext {
        SearchModelContext(
            query: query,
            files: results.prefix(max(1, maxFiles)).map {
                $0.modelSummary(maxSamples: maxSamplesPerFile, maxLineLength: maxLineLength)
            }
        )
    }
}

/// Hook for Step 16 (AFM3): reorders existing search result files with one-line reasons.
/// Strictly reorders candidates and never invents files that aren't in `results`.
public struct SearchModelReordering: Equatable, Sendable, Codable {
    /// Ordered `SearchFileResult.modelKey` (or `relativePath`) entries from highest to lowest relevance.
    public let orderedKeys: [String]
    /// One-line explanation keyed by `modelKey` (or `relativePath`).
    public let reasons: [String: String]

    public init(orderedKeys: [String], reasons: [String: String] = [:]) {
        self.orderedKeys = orderedKeys
        self.reasons = reasons
    }

    /// Reorders `results` without inventing entries; unmentioned files stay in their original order at the end.
    public func apply(to results: [SearchFileResult]) -> [(result: SearchFileResult, reason: String?)] {
        var remaining = results
        var output: [(SearchFileResult, String?)] = []
        for key in orderedKeys {
            guard let idx = remaining.firstIndex(where: { $0.modelKey == key || $0.relativePath == key }) else { continue }
            let item = remaining.remove(at: idx)
            let reason = reasons[item.modelKey] ?? reasons[item.relativePath]
            output.append((item, reason))
        }
        for item in remaining {
            let reason = reasons[item.modelKey] ?? reasons[item.relativePath]
            output.append((item, reason))
        }
        return output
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
        let canonicalOverrides = Dictionary(uniqueKeysWithValues: openFileOverrides.map {
            (FileNode.canonical($0.key), $0.value)
        })
        return AsyncStream { continuation in
            let worker = Task.detached(priority: .userInitiated) {
                await runSearch(
                    query: query,
                    roots: roots,
                    openFileOverrides: canonicalOverrides,
                    gitExecutable: gitExecutable,
                    environment: environment,
                    yield: { continuation.yield($0) }
                )
                continuation.finish()
            }
            continuation.onTermination = { _ in
                worker.cancel()
            }
        }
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
        private let regex: NSRegularExpression?

        public init(query: SearchQuery) throws {
            self.pattern = query.pattern
            self.isRegex = query.isRegex
            self.isCaseSensitive = query.isCaseSensitive
            self.isWholeWord = query.isWholeWord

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

        let includeMatchers = query.includeGlobs.compactMap { GlobMatcher(pattern: $0) }
        let excludeMatchers = query.excludeGlobs.compactMap { GlobMatcher(pattern: $0) }

        var candidates: [CandidateFile] = []
        var seenFiles = Set<URL>()

        for root in roots {
            if Task.isCancelled { return }
            let discovered = await discoverFiles(
                in: root,
                respectGitignore: query.respectGitignore,
                gitExecutable: gitExecutable,
                environment: environment
            )
            if Task.isCancelled { return }
            for rel in discovered {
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

        if Task.isCancelled { return }

        var filesMatched = 0
        var totalMatches = 0
        var filesScanned = 0
        var skippedBinary = 0
        var skippedLarge = 0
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
                case .noMatch, .unreadable:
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
            guard let data = try? Data(contentsOf: candidate.fileURL, options: .mappedIfSafe) else {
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

    // MARK: - File Discovery

    private static func discoverFiles(
        in root: SearchRoot,
        respectGitignore: Bool,
        gitExecutable: String?,
        environment: [String: String]?
    ) async -> [String] {
        if respectGitignore, let gitPath = gitExecutable, !gitPath.isEmpty {
            if let gitFiles = await discoverWithGit(root: root.url, gitExecutable: gitPath, environment: environment) {
                return gitFiles
            }
        }
        return discoverWithWalk(root: root.url, respectGitignore: respectGitignore)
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

    private static func discoverWithWalk(root: URL, respectGitignore: Bool) -> [String] {
        let fileManager = FileManager.default
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        var rootFilter = GitIgnoreFilter()
        if respectGitignore {
            let rootIgnore = resolvedRoot.appending(path: ".gitignore", directoryHint: .notDirectory)
            if let content = try? String(contentsOf: rootIgnore, encoding: .utf8) {
                rootFilter.addRules(from: content, relativeDirectory: "")
            }
        }

        var results: [String] = []
        func walk(directory: URL, relativeDir: String, filter: GitIgnoreFilter) {
            if Task.isCancelled { return }
            let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isPackageKey, .isSymbolicLinkKey]
            guard let children = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else {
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
                        if let content = try? String(contentsOf: nestedIgnore, encoding: .utf8) {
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
        return results
    }

    private static func hasExcludedComponent(_ relativePath: String) -> Bool {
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
