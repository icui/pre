import Foundation

/// Git's default color roles (`color.diff.*` and `color.status.*`), so Pre's diffs and
/// badges read the way `git diff` and `git status` do in a terminal.
public enum GitTone: Equatable, Sendable {
    case plain
    /// File headers: `diff --git`, `index`, `---`, `+++`, mode and rename lines (bold).
    case meta
    /// `@@ … @@` hunk headers (cyan).
    case fragment
    /// Added lines and staged status columns (green).
    case added
    /// Removed lines, unstaged, untracked and conflicted status columns (red).
    case removed
    /// The `commit <hash>` line in `git show` (yellow).
    case commit
    /// Modified or type-changed files (yellow).
    case modified
    /// Renamed files (blue).
    case renamed
}

/// One line of `git diff` or `git show` output with its color tone and optional 1-based
/// old/new file line numbers.
public struct GitPatchLine: Equatable, Sendable {
    public let tone: GitTone
    /// 1-based line in the old file (context and removed lines).
    public let oldLine: Int?
    /// 1-based line in the new file (context and added lines).
    public let newLine: Int?
    /// True for lines inside a numbered 2-way hunk body (context, added, removed, and
    /// `\ No newline`), so the diff view aligns its line-number gutter across the hunk.
    public let inHunkBody: Bool

    public init(tone: GitTone, oldLine: Int? = nil, newLine: Int? = nil, inHunkBody: Bool = false) {
        self.tone = tone
        self.oldLine = oldLine
        self.newLine = newLine
        self.inHunkBody = inHunkBody
    }
}

public enum GitPatchColors {
    /// Splits patch text into lines, dropping the carriage return of CRLF files. Swift treats
    /// `\r\n` as one `Character`, so splitting on `"\n"` alone would join those lines together.
    public static func splitLines(_ text: String) -> [Substring] {
        text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
    }

    /// Parses each line of `git diff` or `git show` output into its color tone and old/new
    /// 1-based line numbers. Tracks whether a line is inside a file header or a hunk, so a
    /// removed line reading `-- x` (shown as `--- x`) stays removed rather than becoming a header.
    public static func parseLines<S: StringProtocol>(_ lines: [S], insideFile: Bool = false) -> [GitPatchLine] {
        var inHunk = false
        var seenDiff = insideFile
        var oldLine: Int?
        var newLine: Int?
        return lines.map { line in
            if line.hasPrefix("diff ") {
                inHunk = false
                seenDiff = true
                oldLine = nil
                newLine = nil
                return GitPatchLine(tone: .meta)
            }
            if line.hasPrefix("@@"), seenDiff {
                inHunk = true
                let starts = parseHunkStarts(line)
                oldLine = starts?.old
                newLine = starts?.new
                return GitPatchLine(tone: .fragment)
            }
            if inHunk {
                let numbered = oldLine != nil || newLine != nil
                switch line.first {
                case "+":
                    let current = newLine
                    if let n = newLine { newLine = n + 1 }
                    return GitPatchLine(tone: .added, oldLine: nil, newLine: current, inHunkBody: numbered)
                case "-":
                    let current = oldLine
                    if let o = oldLine { oldLine = o + 1 }
                    return GitPatchLine(tone: .removed, oldLine: current, newLine: nil, inHunkBody: numbered)
                case " ":
                    let currentOld = oldLine
                    let currentNew = newLine
                    if let o = oldLine { oldLine = o + 1 }
                    if let n = newLine { newLine = n + 1 }
                    return GitPatchLine(tone: .plain, oldLine: currentOld, newLine: currentNew, inHunkBody: numbered)
                case "\\":
                    return GitPatchLine(tone: .plain, oldLine: nil, newLine: nil, inHunkBody: numbered)
                default:
                    return GitPatchLine(tone: .plain)
                }
            }
            if seenDiff { return GitPatchLine(tone: .meta) }
            return GitPatchLine(tone: line.hasPrefix("commit ") ? .commit : .plain)
        }
    }

    /// The tone of each line of `git diff` or `git show` output, in order.
    /// Tracks whether a line is inside a file header or a hunk, so a removed line
    /// reading `-- x` (shown as `--- x`) stays removed rather than becoming a header.
    public static func tones<S: StringProtocol>(_ lines: [S], insideFile: Bool = false) -> [GitTone] {
        parseLines(lines, insideFile: insideFile).map(\.tone)
    }

    /// Parses the starting old and new line numbers from a 2-way unified hunk header
    /// (`@@ -oldStart[,oldCount] +newStart[,newCount] @@`). Returns `nil` for combined diffs
    /// (`@@@`) or malformed headers.
    public static func parseHunkStarts<S: StringProtocol>(_ line: S) -> (old: Int, new: Int, oldCount: Int, newCount: Int)? {
        guard line.hasPrefix("@@ -") else { return nil }
        var rest = Substring(line).dropFirst(4)
        guard let oldStart = consumeInt(&rest) else { return nil }
        var oldCount = 1
        if rest.first == "," {
            rest = rest.dropFirst()
            guard let count = consumeInt(&rest) else { return nil }
            oldCount = count
        }
        guard rest.hasPrefix(" +") else { return nil }
        rest = rest.dropFirst(2)
        guard let newStart = consumeInt(&rest) else { return nil }
        var newCount = 1
        if rest.first == "," {
            rest = rest.dropFirst()
            guard let count = consumeInt(&rest) else { return nil }
            newCount = count
        }
        guard rest.hasPrefix(" @@") else { return nil }
        return (oldStart, newStart, oldCount, newCount)
    }

    private static func consumeInt(_ s: inout Substring) -> Int? {
        let digits = s.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, let value = Int(digits) else { return nil }
        s = s.dropFirst(digits.count)
        return value
    }

    /// Minimum digit width for each line-number column across `lines`, or `0` when no line has
    /// a line number (for example a header-only patch or `"No differences."`).
    public static func lineNumberWidth(for lines: [GitPatchLine]) -> Int {
        let maxLine = lines.reduce(0) { max($0, $1.oldLine ?? 0, $1.newLine ?? 0) }
        guard maxLine > 0 else { return 0 }
        return max(2, String(maxLine).count)
    }

    /// Right-aligned `old new` line-number columns of `width` digits each (separated by a space),
    /// or `nil` when `width <= 0` or the line is outside a numbered hunk body.
    public static func gutterText(for line: GitPatchLine, width: Int) -> String? {
        guard width > 0, line.inHunkBody else { return nil }
        let old = line.oldLine.map(String.init) ?? ""
        let new = line.newLine.map(String.init) ?? ""
        let paddedOld = String(repeating: " ", count: max(0, width - old.count)) + old
        let paddedNew = String(repeating: " ", count: max(0, width - new.count)) + new
        return "\(paddedOld) \(paddedNew)"
    }

    /// The span of a hunk header that git colors cyan: `@@ -a,b +c,d @@`, without the
    /// function context that follows it.
    public static func fragmentLength<S: StringProtocol>(_ line: S) -> Int {
        guard line.hasPrefix("@@"),
              let close = line.dropFirst(2).range(of: "@@") else { return line.count }
        return line.distance(from: line.startIndex, to: close.upperBound)
    }
}

public enum GitStagingState: Equatable, Sendable {
    /// Only unstaged, untracked, or conflicted changes.
    case unstaged
    /// All changes in the file are staged.
    case staged
    /// Both staged (index) and unstaged (worktree) changes exist (e.g. `MM`, `AM`).
    case partial
}

/// Single-letter Git status badge with an explicit staging annotation instead of
/// `git status --short`'s two-column horizontal offset.
public struct GitStatusBadge: Equatable, Sendable {
    public let letter: Character
    public let tone: GitTone
    public let staging: GitStagingState

    public var accessibilityDescription: String {
        let status: String
        switch letter {
        case "M": status = "modified"
        case "T": status = "type changed"
        case "A": status = "added"
        case "C": status = "copied"
        case "D": status = "deleted"
        case "R": status = "renamed"
        case "?": status = "untracked"
        case "U": status = "conflicted"
        default: status = String(letter)
        }
        switch staging {
        case .unstaged: return status
        case .staged: return "staged \(status)"
        case .partial: return "partially staged \(status)"
        }
    }
}

public enum GitStatusColors {
    /// Maps a porcelain `XY` status code to one colored status letter plus its staging state:
    /// M/T yellow, A/C/? green, D red, R blue, conflicts `U` red.
    public static func badge(for code: String) -> GitStatusBadge {
        let chars = Array(code)
        guard chars.count == 2 else {
            let letter = chars.first ?? " "
            return GitStatusBadge(letter: letter, tone: tone(of: letter), staging: .unstaged)
        }
        let index = chars[0], worktree = chars[1]
        if isUnmerged(index, worktree) {
            return GitStatusBadge(letter: "U", tone: .removed, staging: .unstaged)
        }
        if worktree == "?" {
            return GitStatusBadge(letter: "?", tone: .added, staging: .unstaged)
        }
        if index != "." && worktree != "." {
            return GitStatusBadge(letter: worktree, tone: tone(of: worktree), staging: .partial)
        }
        if index != "." {
            return GitStatusBadge(letter: index, tone: tone(of: index), staging: .staged)
        }
        if worktree != "." {
            return GitStatusBadge(letter: worktree, tone: tone(of: worktree), staging: .unstaged)
        }
        return GitStatusBadge(letter: " ", tone: .plain, staging: .unstaged)
    }

    static func tone(of letter: Character) -> GitTone {
        switch letter {
        case "M", "T": .modified
        case "A", "C", "?": .added
        case "D": .removed
        case "R": .renamed
        default: .plain
        }
    }

    static func isUnmerged(_ x: Character, _ y: Character) -> Bool {
        x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D")
    }
}
