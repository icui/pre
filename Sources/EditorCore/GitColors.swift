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

public enum GitPatchColors {
    /// The tone of each line of `git diff` or `git show` output, in order.
    /// Tracks whether a line is inside a file header or a hunk, so a removed line
    /// reading `-- x` (shown as `--- x`) stays removed rather than becoming a header.
    public static func tones<S: StringProtocol>(_ lines: [S], insideFile: Bool = false) -> [GitTone] {
        var inHunk = false
        var seenDiff = insideFile
        return lines.map { line in
            if line.hasPrefix("diff ") {
                inHunk = false
                seenDiff = true
                return .meta
            }
            if line.hasPrefix("@@"), seenDiff {
                inHunk = true
                return .fragment
            }
            if inHunk {
                switch line.first {
                case "+": return .added
                case "-": return .removed
                default: return .plain
                }
            }
            if seenDiff { return .meta }
            return line.hasPrefix("commit ") ? .commit : .plain
        }
    }

    /// The span of a hunk header that git colors cyan: `@@ -a,b +c,d @@`, without the
    /// function context that follows it.
    public static func fragmentLength<S: StringProtocol>(_ line: S) -> Int {
        guard line.hasPrefix("@@"),
              let close = line.dropFirst(2).range(of: "@@") else { return line.count }
        return line.distance(from: line.startIndex, to: close.upperBound)
    }
}

public enum GitStatusColors {
    /// The two `git status --short` columns of a porcelain `XY` code, colored by letter the
    /// way editors color file status: M yellow, A, C and untracked green, D red, R blue,
    /// unmerged pairs red. `.` (unchanged) is a blank.
    public static func columns(_ code: String) -> [(Character, GitTone)] {
        let chars = Array(code)
        guard chars.count == 2 else { return chars.map { ($0, tone(of: $0)) } }
        if isUnmerged(chars[0], chars[1]) { return chars.map { ($0, .removed) } }
        if chars[1] == "?" { return [("?", .added), ("?", .added)] }
        return chars.map { $0 == "." ? (" ", .plain) : ($0, tone(of: $0)) }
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
