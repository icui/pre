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
