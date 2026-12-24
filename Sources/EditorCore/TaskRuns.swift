import Foundation

/// A clickable `path:line[:column]` location detected in task output.
public struct DetectedOutputLink: Equatable, Hashable, Sendable {
    public let range: Range<String.Index>
    /// 0-based character offsets within the stripped line (matching terminal buffer columns).
    public let characterRange: Range<Int>
    public let rawPath: String
    public let fileURL: URL
    public let line: Int
    public let column: Int?
    public let severity: TaskProblem.Severity
    public let message: String

    public init(
        range: Range<String.Index>,
        characterRange: Range<Int>,
        rawPath: String,
        fileURL: URL,
        line: Int,
        column: Int?,
        severity: TaskProblem.Severity,
        message: String
    ) {
        self.range = range
        self.characterRange = characterRange
        self.rawPath = rawPath
        self.fileURL = fileURL
        self.line = line
        self.column = column
        self.severity = severity
        self.message = message
    }
}

/// One problem collected from task output for the window's Problems list and future agents.
public struct TaskProblem: Identifiable, Equatable, Hashable, Codable, Sendable {
    public enum Severity: String, Equatable, Hashable, Codable, Sendable, CaseIterable {
        case error
        case warning
        case info

        public var rank: Int {
            switch self {
            case .error: 0
            case .warning: 1
            case .info: 2
            }
        }
    }

    public let id: String
    public let taskRunID: SmartEntry.ID
    public let taskLabel: String
    public let fileURL: URL
    public let displayPath: String
    public let line: Int
    public let column: Int?
    public let severity: Severity
    public let message: String
    public let rawLine: String
    /// True when the local file has changed since this run's baseline snapshot, so `line`/`column`
    /// may have shifted and must not be applied silently.
    public var isStale: Bool

    public init(
        id: String,
        taskRunID: SmartEntry.ID,
        taskLabel: String,
        fileURL: URL,
        displayPath: String,
        line: Int,
        column: Int? = nil,
        severity: Severity = .info,
        message: String,
        rawLine: String,
        isStale: Bool = false
    ) {
        self.id = id
        self.taskRunID = taskRunID
        self.taskLabel = taskLabel
        self.fileURL = FileNode.canonical(fileURL)
        self.displayPath = displayPath
        self.line = line
        self.column = column
        self.severity = severity
        self.message = message
        self.rawLine = rawLine
        self.isStale = isStale
    }

    public var locationLabel: String {
        if let column { return "\(line):\(column)" }
        return "\(line)"
    }
}

/// Per-file build-error signal collected from task output for Step 16 curated sidebar ranking.
public struct BuildErrorSignal: Equatable, Hashable, Codable, Sendable {
    public let fileURL: URL
    public let taskRunID: SmartEntry.ID
    public let taskLabel: String
    public let errorCount: Int
    public let warningCount: Int
    public let firstLine: Int
    public let recordedAt: Date

    public init(
        fileURL: URL,
        taskRunID: SmartEntry.ID,
        taskLabel: String,
        errorCount: Int,
        warningCount: Int,
        firstLine: Int,
        recordedAt: Date
    ) {
        self.fileURL = FileNode.canonical(fileURL)
        self.taskRunID = taskRunID
        self.taskLabel = taskLabel
        self.errorCount = errorCount
        self.warningCount = warningCount
        self.firstLine = firstLine
        self.recordedAt = recordedAt
    }
}

/// Structured Problems snapshot readable by future coding agents (PLAN steps 17–20).
public struct ProblemsSnapshot: Equatable, Codable, Sendable {
    public let errorCount: Int
    public let warningCount: Int
    public let totalCount: Int
    public let problems: [TaskProblem]
    public let buildErrorSignals: [BuildErrorSignal]

    public init(
        errorCount: Int,
        warningCount: Int,
        totalCount: Int,
        problems: [TaskProblem],
        buildErrorSignals: [BuildErrorSignal]
    ) {
        self.errorCount = errorCount
        self.warningCount = warningCount
        self.totalCount = totalCount
        self.problems = problems
        self.buildErrorSignals = buildErrorSignals
    }
}

/// Maps paths rooted in a remote execution copy back to the local source workspace.
public struct OutputPathMapping: Equatable, Hashable, Sendable {
    public let remoteRoot: String
    public let localRoot: URL

    public init(remoteRoot: String, localRoot: URL) {
        let trimmed = remoteRoot.hasSuffix("/") && remoteRoot.count > 1 ? String(remoteRoot.dropLast()) : remoteRoot
        self.remoteRoot = trimmed
        self.localRoot = FileNode.canonical(localRoot)
    }

    /// Rewrites `rawPath` into `localRoot` when it lies inside `remoteRoot`; returns nil otherwise.
    public func map(_ rawPath: String) -> URL? {
        guard !remoteRoot.isEmpty else { return nil }
        if rawPath == remoteRoot { return localRoot }
        let prefix = remoteRoot + "/"
        guard rawPath.hasPrefix(prefix) else { return nil }
        let relative = String(rawPath.dropFirst(prefix.count))
        guard !relative.isEmpty else { return localRoot }
        return localRoot.appending(path: relative).standardizedFileURL
    }
}

/// Generic `path:line[:column]` link detector (never tied to a specific compiler or toolchain).
/// Resolves relative paths against the task's working directory and supports paths with spaces.
public enum OutputLinkDetector {
    /// Strips ANSI CSI, OSC, and simple ESC sequences and resolves terminal carriage returns.
    public static func stripANSI(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        let scalars = Array(text.unicodeScalars)
        let count = scalars.count
        var i = 0
        while i < count {
            let s = scalars[i]
            if s.value == 0x1B { // ESC
                if i + 1 < count {
                    let next = scalars[i + 1].value
                    if next == 0x5B { // CSI: ESC [ ... final byte 0x40...0x7E
                        i += 2
                        while i < count {
                            let b = scalars[i].value
                            i += 1
                            if b >= 0x40 && b <= 0x7E { break }
                        }
                        continue
                    } else if next == 0x5D { // OSC: ESC ] ... BEL or ESC \
                        i += 2
                        while i < count {
                            let b = scalars[i].value
                            if b == 0x07 { i += 1; break }
                            if b == 0x1B, i + 1 < count, scalars[i + 1].value == 0x5C {
                                i += 2
                                break
                            }
                            i += 1
                        }
                        continue
                    } else if next == 0x28 || next == 0x29 || next == 0x2A || next == 0x2B {
                        // Charset designation ESC ( B etc.
                        i += min(3, count - i)
                        continue
                    } else {
                        i += 2
                        continue
                    }
                }
                i += 1
                continue
            }
            if s.value == 0x0D { // CR
                if i + 1 < count, scalars[i + 1].value == 0x0A {
                    i += 1
                    continue
                }
                // Bare CR resets to start of current line.
                if let lastNL = result.lastIndex(of: "\n") {
                    result.removeSubrange(result.index(after: lastNL)..<result.endIndex)
                } else {
                    result.removeAll(keepingCapacity: true)
                }
                i += 1
                continue
            }
            result.unicodeScalars.append(s)
            i += 1
        }
        return result
    }

    public static func defaultRegularFileExists(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
    }

    /// Detects every `path:line` or `path:line:column` reference in `line` whose resolved path
    /// satisfies `fileExists`. Relative paths resolve against `workingDirectory`, and when
    /// `pathMapping` is set, absolute paths inside the remote execution copy map back to the
    /// local source workspace.
    public static func detect(
        in line: String,
        workingDirectory: URL,
        homeDirectory: String = NSHomeDirectory(),
        pathMapping: OutputPathMapping? = nil,
        fileExists: (String) -> Bool = defaultRegularFileExists
    ) -> [DetectedOutputLink] {
        guard !line.isEmpty else { return [] }
        let chars = Array(line)
        let indices = Array(line.indices)
        let count = chars.count
        var links: [DetectedOutputLink] = []
        var i = 0
        var minimumStart = 0

        while i < count {
            guard chars[i] == ":" else {
                i += 1
                continue
            }
            // Skip `://` URL schemes.
            if i + 2 < count, chars[i + 1] == "/", chars[i + 2] == "/" {
                i += 3
                continue
            }
            // Parse `:line`
            let lineStart = i + 1
            var cursor = lineStart
            while cursor < count, chars[cursor].isASCII, chars[cursor].isNumber {
                cursor += 1
            }
            guard cursor > lineStart,
                  let lineNumber = Int(String(chars[lineStart..<cursor])),
                  lineNumber > 0 else {
                i += 1
                continue
            }

            // Optional `:column`
            var matchEnd = cursor
            var columnNumber: Int?
            if cursor < count, chars[cursor] == ":" {
                let colStart = cursor + 1
                var colCursor = colStart
                while colCursor < count, chars[colCursor].isASCII, chars[colCursor].isNumber {
                    colCursor += 1
                }
                if colCursor > colStart,
                   let parsedCol = Int(String(chars[colStart..<colCursor])),
                   parsedCol > 0 {
                    // Only accept `:col` if followed by end-of-line or a valid delimiter (not `/`).
                    if colCursor == count || isValidAfterLocation(chars[colCursor]) {
                        columnNumber = parsedCol
                        matchEnd = colCursor
                    }
                }
            }

            guard matchEnd == count || isValidAfterLocation(chars[matchEnd]) else {
                i += 1
                continue
            }

            // Candidate start indices to the left of `i`, leftmost (longest path) first so paths
            // containing spaces win over suffixes after a space.
            let candidates = candidateStarts(in: chars, from: minimumStart, before: i)
            var matched: DetectedOutputLink?
            for start in candidates {
                let rawPath = String(chars[start..<i])
                guard !rawPath.isEmpty,
                      !rawPath.first!.isWhitespace,
                      !rawPath.last!.isWhitespace,
                      !rawPath.contains("://") else { continue }
                guard let resolved = resolvePath(rawPath, workingDirectory: workingDirectory,
                                                 homeDirectory: homeDirectory, pathMapping: pathMapping),
                      fileExists(resolved.path) else { continue }
                let strStart = indices[start]
                let strEnd = matchEnd < count ? indices[matchEnd] : line.endIndex
                let after = matchEnd < count ? String(chars[matchEnd..<count]) : ""
                let message = extractMessage(after: after, fullLine: line)
                let severity = inferSeverity(from: line, after: after)
                matched = DetectedOutputLink(
                    range: strStart..<strEnd,
                    characterRange: start..<matchEnd,
                    rawPath: rawPath,
                    fileURL: FileNode.canonical(resolved),
                    line: lineNumber,
                    column: columnNumber,
                    severity: severity,
                    message: message
                )
                break
            }

            if let matched {
                links.append(matched)
                minimumStart = matchEnd
                i = matchEnd
            } else {
                i += 1
            }
        }
        return links
    }

    /// Returns the detected link spanning 0-based character column `column` in `line`, if any.
    public static func link(
        atColumn column: Int,
        in line: String,
        workingDirectory: URL,
        homeDirectory: String = NSHomeDirectory(),
        pathMapping: OutputPathMapping? = nil,
        fileExists: (String) -> Bool = defaultRegularFileExists
    ) -> DetectedOutputLink? {
        guard column >= 0 else { return nil }
        return detect(in: line, workingDirectory: workingDirectory, homeDirectory: homeDirectory,
                      pathMapping: pathMapping, fileExists: fileExists)
            .first { $0.characterRange.contains(column) }
    }

    private static func isValidAfterLocation(_ ch: Character) -> Bool {
        if ch.isWhitespace { return true }
        return ":)]>,;\"'.".contains(ch)
    }

    private static func candidateStarts(in chars: [Character], from minStart: Int, before colonIndex: Int) -> [Int] {
        guard minStart < colonIndex else { return [] }
        var starts: [Int] = []
        var seen = Set<Int>()
        func add(_ idx: Int) {
            if idx >= minStart, idx < colonIndex, seen.insert(idx).inserted {
                starts.append(idx)
            }
        }
        // Start of remaining slice (trimmed of leading whitespace/delimiters).
        var first = minStart
        while first < colonIndex, chars[first].isWhitespace { first += 1 }
        add(first)

        let delimiters: Set<Character> = [" ", "\t", "\"", "'", "`", "(", "[", "<", "{", ",", ";", "="]
        var idx = first
        while idx < colonIndex {
            let c = chars[idx]
            if delimiters.contains(c) {
                var next = idx + 1
                while next < colonIndex, chars[next].isWhitespace { next += 1 }
                add(next)
            } else if c == ":", idx + 1 < colonIndex, chars[idx + 1].isWhitespace {
                var next = idx + 1
                while next < colonIndex, chars[next].isWhitespace { next += 1 }
                add(next)
            } else if c == "/", idx > first, delimiters.contains(chars[idx - 1]) {
                add(idx)
            }
            idx += 1
        }
        return starts
    }

    private static func resolvePath(_ raw: String, workingDirectory: URL, homeDirectory: String,
                                    pathMapping: OutputPathMapping? = nil) -> URL? {
        guard !raw.isEmpty else { return nil }
        if let pathMapping {
            if let mapped = pathMapping.map(raw) { return mapped }
            // For remote output, absolute paths outside the remote worktree belong to the host,
            // not to the local machine.
            if raw.hasPrefix("/") || raw.hasPrefix("~/") || raw == "~" { return nil }
            return workingDirectory.appendingPathComponent(raw)
        }
        let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        if raw == "~" { return URL(fileURLWithPath: home) }
        if raw.hasPrefix("~/") { return URL(fileURLWithPath: home + String(raw.dropFirst())) }
        if raw.hasPrefix("/") { return URL(fileURLWithPath: raw) }
        return workingDirectory.appendingPathComponent(raw)
    }

    private static func extractMessage(after: String, fullLine: String) -> String {
        var trimmed = after.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = trimmed.first, ":)]>,-".contains(first) || first.isWhitespace {
            trimmed.removeFirst()
        }
        trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fullLine.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
    }

    private static func inferSeverity(from line: String, after: String) -> TaskProblem.Severity {
        let lowerAfter = after.lowercased()
        let lowerLine = line.lowercased()
        if containsWord("error", in: lowerAfter) || containsWord("fatal", in: lowerAfter)
            || containsWord("error", in: lowerLine) || containsWord("fatal", in: lowerLine) {
            return .error
        }
        if containsWord("warning", in: lowerAfter) || containsWord("warn", in: lowerAfter)
            || containsWord("warning", in: lowerLine) {
            return .warning
        }
        return .info
    }

    private static func containsWord(_ word: String, in text: String) -> Bool {
        var searchStart = text.startIndex
        while let range = text.range(of: word, range: searchStart..<text.endIndex) {
            let leftOK = range.lowerBound == text.startIndex
                || !text[text.index(before: range.lowerBound)].isLetter
            let rightOK = range.upperBound == text.endIndex
                || !text[range.upperBound].isLetter
            if leftOK && rightOK { return true }
            searchStart = range.upperBound
        }
        return false
    }
}

/// Incrementally decodes streamed PTY bytes into ANSI-stripped complete lines for problem
/// detection. A line with a `:line` location that ends in `:` (CMake's
/// `CMake Warning at CMakeLists.txt:12 (find_package):`) is held, and the indented lines after
/// it are joined onto it (across single blank lines, which become a line break in the message),
/// so its message isn't just the text before the colon. Source excerpt
/// lines (`  81 | code`, `     | ^~~`) are never joined.
public struct IncrementalOutputScanner: Sendable {
    private var decoder = LineStreamDecoder()
    private var held: String?
    private var heldContinuations = 0
    /// A blank line after the held line, kept until the next line shows whether the indented
    /// message continues past it (CMake separates paragraphs with blank lines).
    private var heldBlank = false
    private static let maxContinuations = 20

    public init() {}

    public mutating func append(_ bytes: ArraySlice<UInt8>) -> [String] {
        join(decoder.append(Data(bytes)).map { OutputLinkDetector.stripANSI($0) })
    }

    public mutating func finish() -> [String] {
        var lines: [String] = []
        if let tail = decoder.finish() {
            let stripped = OutputLinkDetector.stripANSI(tail)
            if !stripped.isEmpty { lines.append(stripped) }
        }
        var output = join(lines)
        if let held { output.append(held) }
        if heldBlank { output.append("") }
        held = nil
        heldBlank = false
        return output
    }

    private mutating func join(_ lines: [String]) -> [String] {
        var output: [String] = []
        for line in lines {
            if let current = held {
                if line.trimmingCharacters(in: .whitespaces).isEmpty, !heldBlank {
                    heldBlank = true
                    continue
                }
                if heldContinuations < Self.maxContinuations, Self.isContinuation(line) {
                    held = current + (heldBlank ? "\n" : " ") + line.trimmingCharacters(in: .whitespaces)
                    heldContinuations += 1
                    heldBlank = false
                    continue
                }
                output.append(current)
                if heldBlank { output.append("") }
                held = nil
                heldBlank = false
            }
            if Self.expectsContinuation(line) {
                held = line
                heldContinuations = 0
            } else {
                output.append(line)
            }
        }
        return output
    }

    private static func expectsContinuation(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix(":"), let first = line.first, !first.isWhitespace else { return false }
        return trimmed.range(of: #":\d+"#, options: .regularExpression) != nil
    }

    private static func isContinuation(_ line: String) -> Bool {
        guard let first = line.first, first == " " || first == "\t" else { return false }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        return trimmed.range(of: #"^\d*\s*\|"#, options: .regularExpression) == nil
    }
}

/// Per-window Problems store collected from task runs, with build-error signals for Step 16 ranking
/// and an agent-readable snapshot for Steps 17–20.
public struct WindowProblems: Equatable, Sendable {
    public private(set) var runOrder: [SmartEntry.ID] = []
    public private(set) var problemsByRun: [SmartEntry.ID: [TaskProblem]] = [:]
    private var signalsByRun: [SmartEntry.ID: [BuildErrorSignal]] = [:]

    public init() {}

    public var all: [TaskProblem] {
        runOrder.flatMap { problemsByRun[$0] ?? [] }
    }

    public var errorCount: Int {
        all.reduce(0) { $0 + ($1.severity == .error ? 1 : 0) }
    }

    public var warningCount: Int {
        all.reduce(0) { $0 + ($1.severity == .warning ? 1 : 0) }
    }

    public var totalCount: Int { all.count }

    public var isEmpty: Bool { totalCount == 0 }

    public struct FileGroup: Identifiable, Equatable, Sendable {
        public var id: URL { fileURL }
        public let fileURL: URL
        public let displayPath: String
        public let problems: [TaskProblem]

        public var errorCount: Int { problems.reduce(0) { $0 + ($1.severity == .error ? 1 : 0) } }
        public var warningCount: Int { problems.reduce(0) { $0 + ($1.severity == .warning ? 1 : 0) } }
    }

    /// Problems grouped by file, preserving first-seen file order.
    public var byFile: [FileGroup] {
        var order: [URL] = []
        var map: [URL: (displayPath: String, items: [TaskProblem])] = [:]
        for problem in all {
            if map[problem.fileURL] == nil {
                order.append(problem.fileURL)
                map[problem.fileURL] = (problem.displayPath, [problem])
            } else {
                map[problem.fileURL]?.items.append(problem)
            }
        }
        return order.compactMap { url in
            guard let entry = map[url] else { return nil }
            return FileGroup(fileURL: url, displayPath: entry.displayPath, problems: entry.items)
        }
    }

    /// Build-error signals across active/kept task runs, newest runs last, for Step 16 ranking.
    public var buildErrorSignals: [BuildErrorSignal] {
        runOrder.flatMap { signalsByRun[$0] ?? [] }
    }

    public func problems(for runID: SmartEntry.ID) -> [TaskProblem] {
        problemsByRun[runID] ?? []
    }

    public func snapshotForAgent() -> ProblemsSnapshot {
        ProblemsSnapshot(
            errorCount: errorCount,
            warningCount: warningCount,
            totalCount: totalCount,
            problems: all,
            buildErrorSignals: buildErrorSignals
        )
    }

    /// Resets problems for `runID` (called when a task starts or reruns).
    public mutating func resetRun(_ runID: SmartEntry.ID) {
        if !runOrder.contains(runID) { runOrder.append(runID) }
        problemsByRun[runID] = []
        signalsByRun[runID] = []
    }

    /// Appends newly detected problems for `runID`, deduplicating identical locations/messages.
    public mutating func append(
        _ newProblems: [TaskProblem],
        for runID: SmartEntry.ID,
        taskLabel: String,
        recordedAt: Date = Date()
    ) {
        guard !newProblems.isEmpty else { return }
        if !runOrder.contains(runID) { runOrder.append(runID) }
        var existing = problemsByRun[runID] ?? []
        for problem in newProblems {
            let duplicate = existing.contains {
                $0.fileURL == problem.fileURL && $0.line == problem.line
                    && $0.column == problem.column && $0.message == problem.message
            }
            if !duplicate { existing.append(problem) }
        }
        problemsByRun[runID] = existing
        rebuildSignals(for: runID, taskLabel: taskLabel, recordedAt: recordedAt)
    }

    public mutating func removeRun(_ runID: SmartEntry.ID) {
        runOrder.removeAll { $0 == runID }
        problemsByRun.removeValue(forKey: runID)
        signalsByRun.removeValue(forKey: runID)
    }

    public mutating func clear() {
        runOrder.removeAll()
        problemsByRun.removeAll()
        signalsByRun.removeAll()
    }

    /// Marks every problem for `fileURL` in `runID` as stale (or current).
    public mutating func setStale(_ isStale: Bool, forFile fileURL: URL, in runID: SmartEntry.ID) {
        let canonical = FileNode.canonical(fileURL)
        guard var list = problemsByRun[runID] else { return }
        var changed = false
        for i in list.indices where list[i].fileURL == canonical && list[i].isStale != isStale {
            list[i].isStale = isStale
            changed = true
        }
        if changed { problemsByRun[runID] = list }
    }

    /// Marks problems in `runID` whose canonical file URL is in `staleFiles` as stale, and others current.
    public mutating func updateStaleFiles(_ staleFiles: Set<URL>, for runID: SmartEntry.ID) {
        guard var list = problemsByRun[runID] else { return }
        let canonicalSet = Set(staleFiles.map { FileNode.canonical($0) })
        var changed = false
        for i in list.indices {
            let stale = canonicalSet.contains(list[i].fileURL)
            if list[i].isStale != stale {
                list[i].isStale = stale
                changed = true
            }
        }
        if changed { problemsByRun[runID] = list }
    }

    private mutating func rebuildSignals(for runID: SmartEntry.ID, taskLabel: String, recordedAt: Date) {
        let items = problemsByRun[runID] ?? []
        var fileOrder: [URL] = []
        var counts: [URL: (errors: Int, warnings: Int, firstLine: Int)] = [:]
        for item in items {
            if counts[item.fileURL] == nil {
                fileOrder.append(item.fileURL)
                counts[item.fileURL] = (
                    item.severity == .error ? 1 : 0,
                    item.severity == .warning ? 1 : 0,
                    item.line
                )
            } else {
                var current = counts[item.fileURL]!
                if item.severity == .error { current.errors += 1 }
                if item.severity == .warning { current.warnings += 1 }
                current.firstLine = min(current.firstLine, item.line)
                counts[item.fileURL] = current
            }
        }
        signalsByRun[runID] = fileOrder.compactMap { url in
            guard let c = counts[url] else { return nil }
            return BuildErrorSignal(
                fileURL: url,
                taskRunID: runID,
                taskLabel: taskLabel,
                errorCount: c.errors,
                warningCount: c.warnings,
                firstLine: c.firstLine,
                recordedAt: recordedAt
            )
        }
    }

    /// Formats `fileURL` relative to `workspaceRoot` when inside it, else abbreviated path.
    public static func displayPath(for fileURL: URL, workspaceRoot: URL?) -> String {
        let canonical = FileNode.canonical(fileURL)
        if let workspaceRoot {
            let prefix = FileNode.canonical(workspaceRoot).path + "/"
            if canonical.path.hasPrefix(prefix) {
                return String(canonical.path.dropFirst(prefix.count))
            }
        }
        return TerminalSession.abbreviate(canonical)
    }
}

/// One running or exited task in a window, represented as a persistent running-build smart entry.
/// The entry stays across reruns; `runID` names the execution currently feeding it, so output,
/// exit and diagnostics from an earlier or unknown run are ignored.
public struct TaskRun: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case running
        case exited(Int32)
        case stopped
    }

    public let id: SmartEntry.ID
    public var runID: ProcessRunID
    public var host: TaskHost
    public var task: TaskDefinition
    public var title: String
    public var resolvedCommand: String
    public var workingDirectory: URL
    /// The isolated local worktree this run uses, or nil when it runs in the workspace folder or remotely.
    public var worktree: RunWorktree?
    /// For remote runs: the host worktree ID and path on the host.
    public var remoteWorktreeID: String?
    public var remoteWorktreePath: String?
    /// Local baseline snapshot sent for this run, used to flag stale diagnostics when files change locally.
    public var baselineSnapshot: CommitID?
    /// Starting revision captured on the host when the run began (also set for live worktree builds).
    public var startSnapshot: CommitID?
    /// The kind of folder used on the host, or nil on this Mac.
    public var place: HostPlace?
    /// Files the host had its own version of, so lines reported there may not match.
    public var hostFiles: Set<String>
    public var state: State
    public var problemCount: Int

    public var isRunning: Bool { state == .running }

    /// Names the folder on the host when it isn't the synced one, the default.
    public var placeLabel: String? {
        switch place {
        case nil, .syncedFolder: nil
        case .worktree, .joinedWorktree: "Worktree \(remoteWorktreeID?.prefix(8) ?? "")"
        case .hostFolder: "Host folder"
        }
    }

    public var entry: SmartEntry {
        let badge: SmartEntry.Badge = switch state {
        case .running: .running
        case .exited(let code): .exited(code: code)
        case .stopped: .stopped
        }
        let statusText: String = switch state {
        case .running: "Running"
        case .exited(0): "Succeeded"
        case .exited(let code): "Exited (\(code))"
        case .stopped: "Stopped"
        }
        var detail = statusText
        if host != .thisMac { detail += " · \(host.displayName)" }
        if let worktree {
            detail += " · Worktree \(worktree.id)"
        } else if let placeLabel {
            detail += " · \(placeLabel)"
        }
        if problemCount > 0 {
            let noun = problemCount == 1 ? "problem" : "problems"
            detail += " · \(problemCount) \(noun)"
        }
        return SmartEntry(
            id: id,
            kind: .build,
            title: title,
            detail: detail,
            badge: badge,
            isPersistent: true
        )
    }
}

/// Tracks every running-build smart entry in one window. Every update names the execution run
/// it comes from and applies only while that run is the entry's current one.
public struct TaskRuns: Equatable, Sendable {
    public private(set) var runs: [TaskRun] = []
    private var nextNumber = 1

    public init() {}

    public static let idPrefix = "build:"

    public static func isBuildID(_ id: SmartEntry.ID) -> Bool { id.hasPrefix(idPrefix) }

    public var entries: [SmartEntry] { runs.map(\.entry) }

    public var running: [TaskRun] { runs.filter(\.isRunning) }

    public func run(_ id: SmartEntry.ID) -> TaskRun? {
        runs.first { $0.id == id }
    }

    /// The entry `runID` currently feeds, or nil for a stale or unknown run.
    public func entry(for runID: ProcessRunID) -> TaskRun? {
        runs.first { $0.runID == runID }
    }

    /// Adds a new run. When `id` is provided (e.g., `SmartEntry.configuredTaskID(label:)`),
    /// reuses that stable entry ID and exact label so the configured sidebar entry transitions
    /// in place; otherwise allocates an ad-hoc `build:N` entry with numbered titles.
    @discardableResult
    public mutating func add(
        id explicitID: SmartEntry.ID? = nil,
        runID: ProcessRunID,
        host: TaskHost,
        task: TaskDefinition,
        resolvedCommand: String,
        workingDirectory: URL,
        worktree: RunWorktree? = nil,
        remoteWorktreeID: String? = nil,
        remoteWorktreePath: String? = nil,
        baselineSnapshot: CommitID? = nil,
        startSnapshot: CommitID? = nil,
        place: HostPlace? = nil,
        hostFiles: [String] = []
    ) -> TaskRun {
        let entryID: SmartEntry.ID
        let title: String
        if let explicitID {
            runs.removeAll { $0.id == explicitID }
            entryID = explicitID
            title = task.label
        } else {
            let baseTitle = task.label
            let taken = Set(runs.map(\.title))
            var candidate = baseTitle
            var n = 2
            while taken.contains(candidate) { candidate = "\(baseTitle) \(n)"; n += 1 }
            entryID = Self.idPrefix + String(nextNumber)
            nextNumber += 1
            title = candidate
        }
        let run = TaskRun(
            id: entryID,
            runID: runID,
            host: host,
            task: task,
            title: title,
            resolvedCommand: resolvedCommand,
            workingDirectory: FileNode.canonical(workingDirectory),
            worktree: worktree,
            remoteWorktreeID: remoteWorktreeID,
            remoteWorktreePath: remoteWorktreePath,
            baselineSnapshot: baselineSnapshot,
            startSnapshot: startSnapshot,
            place: place,
            hostFiles: Set(hostFiles),
            state: .running,
            problemCount: 0
        )
        runs.append(run)
        return run
    }

    /// Starts a fresh run in an existing build entry (Rerun), returning the updated entry.
    @discardableResult
    public mutating func prepareRerun(
        _ id: SmartEntry.ID,
        runID: ProcessRunID,
        host: TaskHost,
        task: TaskDefinition? = nil,
        resolvedCommand: String,
        workingDirectory: URL,
        worktree: RunWorktree? = nil,
        remoteWorktreeID: String? = nil,
        remoteWorktreePath: String? = nil,
        baselineSnapshot: CommitID? = nil,
        startSnapshot: CommitID? = nil,
        place: HostPlace? = nil,
        hostFiles: [String] = []
    ) -> TaskRun? {
        guard let index = runs.firstIndex(where: { $0.id == id }) else { return nil }
        if let task { runs[index].task = task }
        runs[index].runID = runID
        runs[index].host = host
        runs[index].resolvedCommand = resolvedCommand
        runs[index].workingDirectory = FileNode.canonical(workingDirectory)
        runs[index].worktree = worktree
        runs[index].remoteWorktreeID = remoteWorktreeID
        runs[index].remoteWorktreePath = remoteWorktreePath
        runs[index].baselineSnapshot = baselineSnapshot
        runs[index].startSnapshot = startSnapshot
        runs[index].place = place
        runs[index].hostFiles = Set(hostFiles)
        runs[index].state = .running
        runs[index].problemCount = 0
        return runs[index]
    }

    @discardableResult
    public mutating func setProblemCount(_ count: Int, for runID: ProcessRunID) -> Bool {
        guard let index = runs.firstIndex(where: { $0.runID == runID }),
              runs[index].problemCount != count else { return false }
        runs[index].problemCount = count
        return true
    }

    /// Records how `runID` ended, unless it is stale or was already stopped.
    @discardableResult
    public mutating func finish(_ runID: ProcessRunID, outcome: ProcessOutcome) -> Bool {
        guard let index = runs.firstIndex(where: { $0.runID == runID }),
              runs[index].state == .running else { return false }
        runs[index].state = outcome.isCancelled ? .stopped : .exited(outcome.exitCode ?? 1)
        return true
    }

    @discardableResult
    public mutating func markStopped(_ runID: ProcessRunID) -> Bool {
        guard let index = runs.firstIndex(where: { $0.runID == runID }),
              runs[index].state == .running else { return false }
        runs[index].state = .stopped
        return true
    }

    public mutating func remove(_ id: SmartEntry.ID) {
        runs.removeAll { $0.id == id }
    }
}

/// One run's retained output and the diagnostics found in it, bound to its execution run ID.
/// Both are bounded: output keeps its newest `maxBytes`, diagnostics stop at `maxProblems`.
/// Kept outside published state so streaming output doesn't rebuild views.
public struct TaskRunOutput: Sendable {
    public static let maxBytes = 2 * 1024 * 1024
    public static let maxProblems = 1000

    public let runID: ProcessRunID
    public let entryID: SmartEntry.ID
    public let taskLabel: String
    public let workingDirectory: URL
    public let workspaceRoot: URL?
    /// Maps remote worktree paths in compiler output back to the local source workspace.
    public let pathMapping: OutputPathMapping?
    public private(set) var text = ""
    /// Bytes dropped from the start of `text` to stay within `maxBytes`.
    public private(set) var droppedBytes = 0
    public private(set) var problems: [TaskProblem] = []
    /// Locations found after `maxProblems` was reached.
    public private(set) var droppedProblems = 0
    private var scanner = IncrementalOutputScanner()
    private var finished = false

    public init(runID: ProcessRunID, entryID: SmartEntry.ID, taskLabel: String, workingDirectory: URL,
                workspaceRoot: URL?, pathMapping: OutputPathMapping? = nil) {
        self.runID = runID
        self.entryID = entryID
        self.taskLabel = taskLabel
        self.workingDirectory = workingDirectory
        self.workspaceRoot = workspaceRoot
        self.pathMapping = pathMapping
    }

    /// Takes one event of this run. Returns the diagnostics it newly found.
    public mutating func receive(_ event: ExecutionEvent,
                                 fileExists: (String) -> Bool = OutputLinkDetector.defaultRegularFileExists) -> [TaskProblem] {
        guard !finished else { return [] }
        let lines: [String]
        switch event {
        case .output(_, let data), .pty(let data):
            guard !data.isEmpty else { return [] }
            append(String(decoding: data, as: UTF8.self))
            lines = scanner.append(ArraySlice(data))
        case .finished:
            finished = true
            lines = scanner.finish()
        }
        return diagnose(lines, fileExists: fileExists)
    }

    private mutating func append(_ chunk: String) {
        text += chunk
        let overflow = text.utf8.count - Self.maxBytes
        guard overflow > 0 else { return }
        let dropIndex = text.utf8.index(text.startIndex, offsetBy: overflow)
        let safeIndex = dropIndex.samePosition(in: text) ?? text.index(after: dropIndex)
        droppedBytes += text.utf8.distance(from: text.startIndex, to: safeIndex)
        text.removeSubrange(text.startIndex..<safeIndex)
    }

    private mutating func diagnose(_ lines: [String], fileExists: (String) -> Bool) -> [TaskProblem] {
        var found: [TaskProblem] = []
        for line in lines {
            for link in OutputLinkDetector.detect(in: line, workingDirectory: workingDirectory,
                                                  pathMapping: pathMapping, fileExists: fileExists) {
                let duplicate = problems.contains {
                    $0.fileURL == link.fileURL && $0.line == link.line && $0.column == link.column && $0.message == link.message
                }
                guard !duplicate else { continue }
                guard problems.count < Self.maxProblems else { droppedProblems += 1; continue }
                let problem = TaskProblem(
                    id: "\(entryID):\(runID):\(problems.count + 1)",
                    taskRunID: entryID,
                    taskLabel: taskLabel,
                    fileURL: link.fileURL,
                    displayPath: WindowProblems.displayPath(for: link.fileURL, workspaceRoot: workspaceRoot),
                    line: link.line,
                    column: link.column,
                    severity: link.severity,
                    message: link.message,
                    rawLine: line
                )
                problems.append(problem)
                found.append(problem)
            }
        }
        return found
    }
}
