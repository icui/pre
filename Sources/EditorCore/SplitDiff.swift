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
        public let ending: String
        /// Sub-range of `text` that changed when paired with an opposite-side line.
        public let highlightRange: Range<String.Index>?

        public init(
            lineNumber: Int?,
            text: String,
            kind: CellKind,
            ending: String = "",
            highlightRange: Range<String.Index>? = nil
        ) {
            self.lineNumber = lineNumber
            self.text = text
            self.kind = kind
            self.ending = ending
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

    public struct UnifiedRow: Equatable, Sendable {
        public let id: Int
        public let oldLineNumber: Int?
        public let newLineNumber: Int?
        public let parentMarkers: String?
        public let text: String
        public let kind: CellKind
        public let ending: String
        /// Sub-range of `text` that changed when paired with an opposite-side line.
        public let highlightRange: Range<String.Index>?

        public init(
            id: Int,
            oldLineNumber: Int?,
            newLineNumber: Int?,
            parentMarkers: String? = nil,
            text: String,
            kind: CellKind,
            ending: String = "",
            highlightRange: Range<String.Index>? = nil
        ) {
            self.id = id
            self.oldLineNumber = oldLineNumber
            self.newLineNumber = newLineNumber
            self.parentMarkers = parentMarkers
            self.text = text
            self.kind = kind
            self.ending = ending
            self.highlightRange = highlightRange
        }
    }

    public struct Hunk: Equatable, Sendable {
        public let id: Int
        public let header: String
        public let fragmentLength: Int
        public let rows: [Row]
        public let unifiedRows: [UnifiedRow]

        public init(
            id: Int,
            header: String,
            fragmentLength: Int,
            rows: [Row],
            unifiedRows: [UnifiedRow] = []
        ) {
            self.id = id
            self.header = header
            self.fragmentLength = fragmentLength
            self.rows = rows
            self.unifiedRows = unifiedRows
        }

        public var unifiedPatch: String {
            var patch = header
            for row in unifiedRows {
                let marker: String = switch row.kind {
                case .added: "+"
                case .removed: "-"
                case .context: " "
                case .note: ""
                }
                patch += "\n" + (row.parentMarkers ?? marker) + row.text
            }
            return patch
        }

        public var addedCount: Int { unifiedRows.count { $0.kind == .added } }
        public var removedCount: Int { unifiedRows.count { $0.kind == .removed } }

        /// Splits a unified hunk header (`@@ -old,count +new,count @@ context`) into a human-readable
        /// line label and the trailing context heading, if any.
        public var outlineSummary: (lineLabel: String, context: String) {
            Self.parseOutlineSummary(header: header, fragmentLength: fragmentLength)
        }

        public static func parseOutlineSummary(header: String, fragmentLength: Int) -> (lineLabel: String, context: String) {
            let clamped = min(max(fragmentLength, 0), header.count)
            let splitIndex = header.index(header.startIndex, offsetBy: clamped)
            let rangePart = String(header[..<splitIndex])
            let context = String(header[splitIndex...]).trimmingCharacters(in: .whitespaces)
            let lineLabel = formatLineLabel(from: rangePart)
            return (lineLabel, context)
        }

        private static func formatLineLabel(from rangePart: String) -> String {
            func parsePair(prefix: Character) -> (start: Int, count: Int)? {
                guard let marker = rangePart.firstIndex(of: prefix) else { return nil }
                let after = rangePart[rangePart.index(after: marker)...]
                let token = after.prefix { $0.isNumber || $0 == "," }
                guard !token.isEmpty else { return nil }
                let parts = token.split(separator: ",", maxSplits: 1)
                guard let start = Int(parts[0]) else { return nil }
                let count = parts.count > 1 ? (Int(parts[1]) ?? 1) : 1
                return (start, count)
            }

            if let newRange = parsePair(prefix: "+"), newRange.count > 0 {
                return newRange.count == 1
                    ? "Line \(newRange.start)"
                    : "Lines \(newRange.start)–\(newRange.start + newRange.count - 1)"
            }
            if let oldRange = parsePair(prefix: "-"), oldRange.count > 0 {
                return oldRange.count == 1
                    ? "Line \(oldRange.start)"
                    : "Lines \(oldRange.start)–\(oldRange.start + oldRange.count - 1)"
            }
            if let newRange = parsePair(prefix: "+") {
                return "Line \(newRange.start)"
            }
            return rangePart.trimmingCharacters(in: .whitespaces)
        }
    }

    public struct FileSection: Equatable, Sendable {
        public let id: Int
        public let displayPath: String?
        public let statusLabel: String?
        public let modeChange: String?
        public let isBinary: Bool
        public let headerLines: [String]
        public let hunks: [Hunk]
        public let lineNumberWidth: Int

        public init(
            id: Int,
            displayPath: String?,
            statusLabel: String?,
            modeChange: String? = nil,
            isBinary: Bool = false,
            headerLines: [String],
            hunks: [Hunk],
            lineNumberWidth: Int
        ) {
            self.id = id
            self.displayPath = displayPath
            self.statusLabel = statusLabel
            self.modeChange = modeChange
            self.isBinary = isBinary
            self.headerLines = headerLines
            self.hunks = hunks
            self.lineNumberWidth = lineNumberWidth
        }

        public var addedCount: Int { hunks.reduce(0) { $0 + $1.addedCount } }
        public var removedCount: Int { hunks.reduce(0) { $0 + $1.removedCount } }
    }

    /// Narrower panes show Split as Unified without changing the setting.
    public static let splitMinimumWidth: Double = 760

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
        // Swift treats CRLF as a single Character. Keep the delimiter before trimming patch syntax.
        var lines: [(body: Substring, ending: String)] = []
        var start = text.startIndex
        for index in text.indices where text[index] == "\n" || text[index] == "\r\n" {
            lines.append((text[start..<index], String(text[index])))
            start = text.index(after: index)
        }
        if start < text.endIndex { lines.append((text[start...], "")) }

        var preamble: [PreambleLine] = []
        var files: [FileSection] = []
        var sawCombinedHunk = false
        var parentCount = 0

        var currentHeaderLines: [String] = []
        var currentHunks: [Hunk] = []
        var currentMaxLine = 0
        var inFile = insideFile

        var remaining = (old: 0, new: 0)
        var inHunk = false
        var currentHunkHeader = ""
        var currentHunkFragmentLength = 0
        var currentRows: [Row] = []
        var currentUnifiedRows: [UnifiedRow] = []
        var oldLine: Int?
        var newLine: Int?

        var pendingRemoved: [Cell] = []
        var pendingAdded: [Cell] = []

        func flushPending() {
            guard !pendingRemoved.isEmpty || !pendingAdded.isEmpty else { return }
            let count = max(pendingRemoved.count, pendingAdded.count)
            var removedCells: [Cell] = []
            removedCells.reserveCapacity(pendingRemoved.count)
            var addedCells: [Cell] = []
            addedCells.reserveCapacity(pendingAdded.count)
            for i in 0..<count {
                var left = i < pendingRemoved.count ? pendingRemoved[i] : nil
                var right = i < pendingAdded.count ? pendingAdded[i] : nil
                if let l = left, let r = right, l.kind == .removed, r.kind == .added {
                    let (oldRange, newRange) = intralineHighlight(old: l.text, new: r.text)
                    left = Cell(lineNumber: l.lineNumber, text: l.text, kind: l.kind, ending: l.ending, highlightRange: oldRange)
                    right = Cell(lineNumber: r.lineNumber, text: r.text, kind: r.kind, ending: r.ending, highlightRange: newRange)
                }
                if let left { removedCells.append(left) }
                if let right { addedCells.append(right) }
                currentRows.append(Row(id: currentRows.count, left: left, right: right))
            }
            for cell in removedCells {
                currentUnifiedRows.append(UnifiedRow(
                    id: currentUnifiedRows.count,
                    oldLineNumber: cell.lineNumber,
                    newLineNumber: nil,
                    text: cell.text,
                    kind: cell.kind,
                    ending: cell.ending,
                    highlightRange: cell.highlightRange
                ))
            }
            for cell in addedCells {
                currentUnifiedRows.append(UnifiedRow(
                    id: currentUnifiedRows.count,
                    oldLineNumber: nil,
                    newLineNumber: cell.lineNumber,
                    text: cell.text,
                    kind: cell.kind,
                    ending: cell.ending,
                    highlightRange: cell.highlightRange
                ))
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
                rows: currentRows,
                unifiedRows: currentUnifiedRows
            ))
            currentRows = []
            currentUnifiedRows = []
            inHunk = false
            parentCount = 0
            oldLine = nil
            newLine = nil
        }

        func finishFile() {
            finishHunk()
            guard inFile, !currentHeaderLines.isEmpty || !currentHunks.isEmpty else { return }
            let computedWidth = currentMaxLine > 0 ? max(2, String(currentMaxLine).count) : 0
            let width = max(minLineNumberWidth, computedWidth)
            let meta = parseFileMeta(headerLines: currentHeaderLines)
            files.append(FileSection(
                id: files.count,
                displayPath: meta.path,
                statusLabel: meta.status,
                modeChange: meta.modeChange,
                isBinary: currentHeaderLines.contains { $0.hasPrefix("Binary files ") },
                headerLines: currentHeaderLines,
                hunks: currentHunks,
                lineNumberWidth: width
            ))
            currentHeaderLines = []
            currentHunks = []
            currentMaxLine = 0
        }

        for (index, raw) in lines.enumerated() {
            let line = String(raw.body)
            let missing = index + 1 < lines.count && lines[index + 1].body.hasPrefix("\\ ")
            let ending = missing ? "" : raw.ending
            // A plain unified patch has no diff delimiter. Within the declared hunk
            // counts, the same pair of prefixes can be a deletion and an addition.
            if line.hasPrefix("--- "), index + 1 < lines.count, lines[index + 1].body.hasPrefix("+++ "),
               !inHunk || (parentCount == 0 && remaining.old == 0 && remaining.new == 0) {
                if inHunk { finishFile() }
                inFile = true
            }
            if line.hasPrefix("diff ") {
                finishFile()
                inFile = true
                currentHeaderLines.append(line)
                continue
            }
            if inFile, line.hasPrefix("@@@") {
                finishHunk()
                sawCombinedHunk = true
                let delimiter = line.prefix { $0 == "@" }
                guard let close = line.dropFirst(delimiter.count).range(of: delimiter),
                      let result = line[..<close.lowerBound].split(separator: " ").last,
                      result.first == "+",
                      let start = Int(result.dropFirst().prefix { $0.isNumber }) else { continue }
                parentCount = delimiter.count - 1
                inHunk = true
                currentHunkHeader = line
                currentHunkFragmentLength = line.distance(from: line.startIndex, to: close.upperBound)
                newLine = start
                continue
            }
            if inFile, line.hasPrefix("@@") {
                finishHunk()
                if let starts = GitPatchColors.parseHunkStarts(line) {
                    inHunk = true
                    currentHunkHeader = line
                    currentHunkFragmentLength = GitPatchColors.fragmentLength(line)
                    remaining = (starts.oldCount, starts.newCount)
                    oldLine = starts.old
                    newLine = starts.new
                } else {
                    sawCombinedHunk = true
                }
                continue
            }
            // Combined diffs have one marker per parent and a single result line number.
            if parentCount > 0, !line.hasPrefix("\\ "), let number = newLine {
                let markers = String(line.prefix(parentCount))
                let removed = markers.contains("-")
                currentUnifiedRows.append(UnifiedRow(
                    id: currentUnifiedRows.count, oldLineNumber: nil, newLineNumber: removed ? nil : number,
                    parentMarkers: markers, text: String(line.dropFirst(parentCount)),
                    kind: removed ? .removed : markers.contains("+") ? .added : .context, ending: ending
                ))
                if !removed {
                    currentMaxLine = max(currentMaxLine, number)
                    newLine = number + 1
                }
                continue
            }
            if inHunk {
                switch line.first {
                case "-":
                    remaining.old -= 1
                    if !pendingAdded.isEmpty { flushPending() }
                    let num = oldLine
                    if let n = oldLine {
                        currentMaxLine = max(currentMaxLine, n)
                        oldLine = n + 1
                    }
                    pendingRemoved.append(Cell(lineNumber: num, text: String(line.dropFirst()), kind: .removed, ending: ending))
                case "+":
                    remaining.new -= 1
                    let num = newLine
                    if let n = newLine {
                        currentMaxLine = max(currentMaxLine, n)
                        newLine = n + 1
                    }
                    pendingAdded.append(Cell(lineNumber: num, text: String(line.dropFirst()), kind: .added, ending: ending))
                case " ":
                    remaining.old -= 1
                    remaining.new -= 1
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
                        left: Cell(lineNumber: o, text: body, kind: .context, ending: ending),
                        right: Cell(lineNumber: n, text: body, kind: .context, ending: ending)
                    ))
                    currentUnifiedRows.append(UnifiedRow(
                        id: currentUnifiedRows.count,
                        oldLineNumber: o,
                        newLineNumber: n,
                        text: body,
                        kind: .context, ending: ending
                    ))
                case "\\":
                    let noteCell = Cell(lineNumber: nil, text: line, kind: .note)
                    if !pendingAdded.isEmpty {
                        pendingAdded.append(noteCell)
                    } else if !pendingRemoved.isEmpty {
                        pendingRemoved.append(noteCell)
                    } else {
                        currentRows.append(Row(id: currentRows.count, left: noteCell, right: noteCell))
                        currentUnifiedRows.append(UnifiedRow(
                            id: currentUnifiedRows.count,
                            oldLineNumber: nil,
                            newLineNumber: nil,
                            text: line,
                            kind: .note
                        ))
                    }
                default:
                    flushPending()
                    currentRows.append(Row(
                        id: currentRows.count,
                        left: Cell(lineNumber: nil, text: line, kind: .note),
                        right: nil
                    ))
                    currentUnifiedRows.append(UnifiedRow(
                        id: currentUnifiedRows.count,
                        oldLineNumber: nil,
                        newLineNumber: nil,
                        text: line,
                        kind: .note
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

    private static func parseFileMeta(headerLines: [String]) -> (path: String?, status: String?, modeChange: String?) {
        var oldPath: String?
        var newPath: String?
        var status: String?
        var renamedFrom: String?
        var renamedTo: String?
        var oldMode: String?
        var newMode: String?

        for line in headerLines {
            if line.hasPrefix("new file mode ") {
                status = "New file"
            } else if line.hasPrefix("deleted file mode ") {
                status = "Deleted"
            } else if line.hasPrefix("rename from ") {
                renamedFrom = String(line.dropFirst("rename from ".count))
            } else if line.hasPrefix("rename to ") {
                status = "Renamed"
                renamedTo = String(line.dropFirst("rename to ".count))
            } else if line.hasPrefix("old mode ") {
                oldMode = String(line.dropFirst("old mode ".count))
            } else if line.hasPrefix("new mode ") {
                newMode = String(line.dropFirst("new mode ".count))
            } else if line.hasPrefix("--- ") {
                let value = String(line.dropFirst(4).prefix { $0 != "\t" })
                if value != "/dev/null" {
                    oldPath = stripGitPrefix(value)
                }
            } else if line.hasPrefix("+++ ") {
                let value = String(line.dropFirst(4).prefix { $0 != "\t" })
                if value != "/dev/null" {
                    newPath = stripGitPrefix(value)
                }
            }
        }

        let modeChange: String? = if let oldMode, let newMode, oldMode != newMode {
            "\(oldMode) → \(newMode)"
        } else {
            nil
        }

        if let renamedFrom, let renamedTo { return ("\(renamedFrom) → \(renamedTo)", status, modeChange) }
        if let newPath { return (newPath, status, modeChange) }
        if let oldPath { return (oldPath, status, modeChange) }

        if let first = headerLines.first {
            for prefix in ["diff --cc ", "diff --combined "] where first.hasPrefix(prefix) {
                return (String(first.dropFirst(prefix.count)), status, modeChange)
            }
        }
        if let diffLine = headerLines.first, diffLine.hasPrefix("diff --git ") {
            let rest = diffLine.dropFirst("diff --git ".count)
            if let splitRange = rest.range(of: " b/") {
                return (String(rest[splitRange.upperBound...]), status, modeChange)
            }
        }
        return (nil, status, modeChange)
    }

    private static func stripGitPrefix(_ path: String) -> String {
        if path.hasPrefix("a/") || path.hasPrefix("b/") {
            return String(path.dropFirst(2))
        }
        return path
    }
}
