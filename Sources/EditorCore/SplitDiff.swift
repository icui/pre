import Foundation

/// Parsed two-column (GitHub-style split) representation of a unified `git diff` or `git show`
/// patch. Used to render side-by-side diffs with aligned line numbers and intraline highlights.
public struct SplitDiffDocument: Equatable, Sendable {
    public struct PreambleLine: Equatable, Sendable {
        public let text: String
        public let tone: GitTone

        public init(text: String, tone: GitTone) {
            self.text = text
            self.tone = tone
        }
    }

    public enum CellKind: Equatable, Sendable {
        case context
        case removed
        case added
        case note
    }

    public struct Cell: Equatable, Sendable {
        public let lineNumber: Int?
        public let text: String
        public let kind: CellKind
        /// Sub-range of `text` that changed when paired with an opposite-side line.
        public let highlightRange: Range<String.Index>?

        public init(
            lineNumber: Int?,
            text: String,
            kind: CellKind,
            highlightRange: Range<String.Index>? = nil
        ) {
            self.lineNumber = lineNumber
            self.text = text
            self.kind = kind
            self.highlightRange = highlightRange
        }
    }

    public struct Row: Equatable, Sendable {
        public let id: Int
        public let left: Cell?
        public let right: Cell?

        public init(id: Int, left: Cell?, right: Cell?) {
            self.id = id
            self.left = left
            self.right = right
        }
    }

    public struct Hunk: Equatable, Sendable {
        public let id: Int
        public let header: String
        public let fragmentLength: Int
        public let rows: [Row]

        public init(id: Int, header: String, fragmentLength: Int, rows: [Row]) {
            self.id = id
            self.header = header
            self.fragmentLength = fragmentLength
            self.rows = rows
        }
    }

    public struct FileSection: Equatable, Sendable {
        public let id: Int
        public let displayPath: String?
        public let statusLabel: String?
        public let headerLines: [String]
        public let hunks: [Hunk]
        public let lineNumberWidth: Int

        public init(
            id: Int,
            displayPath: String?,
            statusLabel: String?,
            headerLines: [String],
            hunks: [Hunk],
            lineNumberWidth: Int
        ) {
            self.id = id
            self.displayPath = displayPath
            self.statusLabel = statusLabel
            self.headerLines = headerLines
            self.hunks = hunks
            self.lineNumberWidth = lineNumberWidth
        }
    }

    public let preamble: [PreambleLine]
    public let files: [FileSection]
    /// True when the patch contains at least one standard 2-way hunk and no combined (`@@@`) hunks.
    public let hasSplitContent: Bool

    public init(preamble: [PreambleLine], files: [FileSection], hasSplitContent: Bool) {
        self.preamble = preamble
        self.files = files
        self.hasSplitContent = hasSplitContent
    }

    /// Parses unified `git diff` / `git show` text into a two-column document.
    /// Pass `insideFile: true` when parsing a standalone hunk without a preceding `diff --git` header.
    public static func parse(_ text: String, insideFile: Bool = false, minLineNumberWidth: Int = 0) -> SplitDiffDocument {
        guard !text.isEmpty else {
            return SplitDiffDocument(preamble: [], files: [], hasSplitContent: false)
        }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        // Drop a single trailing empty element produced by a final newline so we don't emit a bogus row.
        if lines.count > 1, lines.last?.isEmpty == true {
            lines.removeLast()
        }

        var preamble: [PreambleLine] = []
        var files: [FileSection] = []
        var sawCombinedHunk = false

        var currentHeaderLines: [String] = []
        var currentHunks: [Hunk] = []
        var currentMaxLine = 0
        var inFile = insideFile

        var inHunk = false
        var currentHunkHeader = ""
        var currentHunkFragmentLength = 0
        var currentRows: [Row] = []
        var oldLine: Int?
        var newLine: Int?

        var pendingRemoved: [Cell] = []
        var pendingAdded: [Cell] = []

        func flushPending() {
            guard !pendingRemoved.isEmpty || !pendingAdded.isEmpty else { return }
            let count = max(pendingRemoved.count, pendingAdded.count)
            for i in 0..<count {
                var left = i < pendingRemoved.count ? pendingRemoved[i] : nil
                var right = i < pendingAdded.count ? pendingAdded[i] : nil
                if let l = left, let r = right, l.kind == .removed, r.kind == .added {
                    let (oldRange, newRange) = intralineHighlight(old: l.text, new: r.text)
                    left = Cell(lineNumber: l.lineNumber, text: l.text, kind: l.kind, highlightRange: oldRange)
                    right = Cell(lineNumber: r.lineNumber, text: r.text, kind: r.kind, highlightRange: newRange)
                }
                currentRows.append(Row(id: currentRows.count, left: left, right: right))
            }
            pendingRemoved.removeAll(keepingCapacity: true)
            pendingAdded.removeAll(keepingCapacity: true)
        }

        func finishHunk() {
            guard inHunk else { return }
            flushPending()
            currentHunks.append(Hunk(
                id: currentHunks.count,
                header: currentHunkHeader,
                fragmentLength: currentHunkFragmentLength,
                rows: currentRows
            ))
            currentRows = []
            inHunk = false
            oldLine = nil
            newLine = nil
        }

        func finishFile() {
            finishHunk()
            guard inFile, !currentHeaderLines.isEmpty || !currentHunks.isEmpty else { return }
            let computedWidth = currentMaxLine > 0 ? max(2, String(currentMaxLine).count) : 0
            let width = max(minLineNumberWidth, computedWidth)
            let (path, status) = parseFileMeta(headerLines: currentHeaderLines)
            files.append(FileSection(
                id: files.count,
                displayPath: path,
                statusLabel: status,
                headerLines: currentHeaderLines,
                hunks: currentHunks,
                lineNumberWidth: width
            ))
            currentHeaderLines = []
            currentHunks = []
            currentMaxLine = 0
        }

        for rawLine in lines {
            let line = String(rawLine)
            if line.hasPrefix("diff ") {
                finishFile()
                inFile = true
                currentHeaderLines.append(line)
                continue
            }
            if inFile, line.hasPrefix("@@@") {
                sawCombinedHunk = true
                finishHunk()
                continue
            }
            if inFile, line.hasPrefix("@@") {
                finishHunk()
                if let starts = GitPatchColors.parseHunkStarts(line) {
                    inHunk = true
                    currentHunkHeader = line
                    currentHunkFragmentLength = GitPatchColors.fragmentLength(line)
                    oldLine = starts.old
                    newLine = starts.new
                } else {
                    sawCombinedHunk = true
                }
                continue
            }
            if inHunk {
                switch line.first {
                case "-":
                    if !pendingAdded.isEmpty { flushPending() }
                    let num = oldLine
                    if let n = oldLine {
                        currentMaxLine = max(currentMaxLine, n)
                        oldLine = n + 1
                    }
                    pendingRemoved.append(Cell(lineNumber: num, text: String(line.dropFirst()), kind: .removed))
                case "+":
                    let num = newLine
                    if let n = newLine {
                        currentMaxLine = max(currentMaxLine, n)
                        newLine = n + 1
                    }
                    pendingAdded.append(Cell(lineNumber: num, text: String(line.dropFirst()), kind: .added))
                case " ":
                    flushPending()
                    let o = oldLine
                    let n = newLine
                    if let o {
                        currentMaxLine = max(currentMaxLine, o)
                        oldLine = o + 1
                    }
                    if let n {
                        currentMaxLine = max(currentMaxLine, n)
                        newLine = n + 1
                    }
                    let body = String(line.dropFirst())
                    currentRows.append(Row(
                        id: currentRows.count,
                        left: Cell(lineNumber: o, text: body, kind: .context),
                        right: Cell(lineNumber: n, text: body, kind: .context)
                    ))
                case "\\":
                    let noteCell = Cell(lineNumber: nil, text: line, kind: .note)
                    if !pendingAdded.isEmpty {
                        pendingAdded.append(noteCell)
                    } else if !pendingRemoved.isEmpty {
                        pendingRemoved.append(noteCell)
                    } else {
                        currentRows.append(Row(id: currentRows.count, left: noteCell, right: noteCell))
                    }
                default:
                    flushPending()
                    currentRows.append(Row(
                        id: currentRows.count,
                        left: Cell(lineNumber: nil, text: line, kind: .note),
                        right: nil
                    ))
                }
            } else if inFile {
                currentHeaderLines.append(line)
            } else {
                let tone: GitTone = line.hasPrefix("commit ") ? .commit : .plain
                preamble.append(PreambleLine(text: line, tone: tone))
            }
        }

        finishFile()

        let hasHunks = files.contains { !$0.hunks.isEmpty }
        return SplitDiffDocument(
            preamble: preamble,
            files: files,
            hasSplitContent: hasHunks && !sawCombinedHunk
        )
    }

    /// Computes a lightweight common-prefix/suffix intraline diff between a paired removed and
    /// added line. Skips very long lines or completely unrelated pairs so highlights stay crisp.
    static func intralineHighlight(
        old: String,
        new: String
    ) -> (oldRange: Range<String.Index>?, newRange: Range<String.Index>?) {
        guard !old.isEmpty, !new.isEmpty, old != new else { return (nil, nil) }
        guard old.utf8.count <= 2000, new.utf8.count <= 2000 else { return (nil, nil) }

        var oldStart = old.startIndex
        var newStart = new.startIndex
        var sharedCount = 0
        while oldStart < old.endIndex, newStart < new.endIndex, old[oldStart] == new[newStart] {
            oldStart = old.index(after: oldStart)
            newStart = new.index(after: newStart)
            sharedCount += 1
        }

        var oldEnd = old.endIndex
        var newEnd = new.endIndex
        while oldEnd > oldStart, newEnd > newStart {
            let prevOld = old.index(before: oldEnd)
            let prevNew = new.index(before: newEnd)
            guard old[prevOld] == new[prevNew] else { break }
            oldEnd = prevOld
            newEnd = prevNew
            sharedCount += 1
        }

        let minLen = min(old.count, new.count)
        // Require meaningful shared context so unrelated lines aren't double-tinted end-to-end.
        guard minLen > 0, sharedCount * 5 >= minLen else { return (nil, nil) }

        let oldRange: Range<String.Index>? = oldStart < oldEnd ? oldStart..<oldEnd : nil
        let newRange: Range<String.Index>? = newStart < newEnd ? newStart..<newEnd : nil
        return (oldRange, newRange)
    }

    private static func parseFileMeta(headerLines: [String]) -> (path: String?, status: String?) {
        var oldPath: String?
        var newPath: String?
        var status: String?

        for line in headerLines {
            if line.hasPrefix("new file mode ") {
                status = "New file"
            } else if line.hasPrefix("deleted file mode ") {
                status = "Deleted"
            } else if line.hasPrefix("rename to ") {
                status = "Renamed"
            } else if line.hasPrefix("--- ") {
                let value = String(line.dropFirst(4))
                if value != "/dev/null" {
                    oldPath = stripGitPrefix(value)
                }
            } else if line.hasPrefix("+++ ") {
                let value = String(line.dropFirst(4))
                if value != "/dev/null" {
                    newPath = stripGitPrefix(value)
                }
            }
        }

        if let newPath { return (newPath, status) }
        if let oldPath { return (oldPath, status) }

        if let diffLine = headerLines.first, diffLine.hasPrefix("diff --git ") {
            let rest = diffLine.dropFirst("diff --git ".count)
            if let splitRange = rest.range(of: " b/") {
                return (String(rest[splitRange.upperBound...]), status)
            }
        }
        return (nil, status)
    }

    private static func stripGitPrefix(_ path: String) -> String {
        if path.hasPrefix("a/") || path.hasPrefix("b/") {
            return String(path.dropFirst(2))
        }
        return path
    }
}
