import Foundation

public struct GitChange: Equatable, Sendable {
    public let path: String
    public let original: String?
    public let index: Character
    public let worktree: Character
    public let conflicted: Bool

    public init(path: String, original: String?, index: Character, worktree: Character, conflicted: Bool) {
        self.path = path
        self.original = original
        self.index = index
        self.worktree = worktree
        self.conflicted = conflicted
    }
}

public struct GitStatus: Equatable, Sendable {
    public var branch = ""
    public var oid = ""
    public var tracking = ""
    /// The upstream branch, such as `origin/main`; empty when none is set.
    public var upstream = ""
    public var changes: [GitChange] = []

    /// `branch` is `(detached)` and `oid` `(initial)` as porcelain v2 spells them; `tracking` is `+ahead -behind`.
    public init(branch: String, oid: String, upstream: String = "", tracking: String = "", changes: [GitChange] = []) {
        self.branch = branch
        self.oid = oid
        self.upstream = upstream
        self.tracking = tracking
        self.changes = changes
    }

    public init(porcelain: Data) {
        var records = porcelain.split(separator: 0).makeIterator()
        while let record = records.next() {
            let line = String(decoding: record, as: UTF8.self)
            if line.hasPrefix("# ") {
                let header = line.split(separator: " ", maxSplits: 2)
                guard header.count == 3 else { continue }
                switch header[1] {
                case "branch.head": branch = String(header[2])
                case "branch.oid": oid = String(header[2])
                case "branch.ab": tracking = String(header[2])
                case "branch.upstream": upstream = String(header[2])
                default: break
                }
                continue
            }
            if line.hasPrefix("? ") {
                changes.append(.init(path: String(line.dropFirst(2)), original: nil,
                                     index: ".", worktree: "?", conflicted: false))
                continue
            }
            let count: Int
            switch line.first {
            case "1": count = 8
            case "2": count = 9
            case "u": count = 10
            default: continue
            }
            let fields = line.split(separator: " ", maxSplits: count, omittingEmptySubsequences: false)
            guard fields.count == count + 1, fields[1].count == 2,
                  let index = fields[1].first, let worktree = fields[1].last else { continue }
            let original = count == 9 ? records.next().map { String(decoding: $0, as: UTF8.self) } : nil
            changes.append(.init(path: String(fields[count]), original: original, index: index,
                                 worktree: worktree, conflicted: count == 10))
        }
    }
}

extension GitStatus {
    /// Commits HEAD has that its upstream lacks.
    public var ahead: Int { trackingCount("+") }
    /// Commits the upstream has that HEAD lacks.
    public var behind: Int { trackingCount("-") }

    private func trackingCount(_ sign: Character) -> Int {
        tracking.split(separator: " ").first { $0.first == sign }.flatMap { Int($0.dropFirst()) } ?? 0
    }
}

/// Added and removed line counts for one changed file in the Changes pane.
public struct GitLineStat: Equatable, Sendable {
    public let added: Int
    public let removed: Int

    public init(added: Int, removed: Int) {
        self.added = added
        self.removed = removed
    }

    public var isNonZero: Bool { added > 0 || removed > 0 }

    /// Sums added and removed counts across a sequence of file stats.
    public static func total<S: Sequence>(of stats: S) -> GitLineStat where S.Element == GitLineStat {
        stats.reduce(GitLineStat(added: 0, removed: 0)) {
            GitLineStat(added: $0.added + $1.added, removed: $0.removed + $1.removed)
        }
    }

    /// Parses `git diff --numstat -z` output into per-path line counts.
    /// Binary files (`-\t-\t<path>`) are omitted. Renamed/copied records
    /// (`<added>\t<removed>\t\0<old>\0<new>\0`) are keyed by the new path.
    public static func parse(numstatZ data: Data) -> [String: GitLineStat] {
        var result: [String: GitLineStat] = [:]
        var records = data.split(separator: 0, omittingEmptySubsequences: false).makeIterator()
        while let record = records.next() {
            if record.isEmpty { continue }
            let line = String(decoding: record, as: UTF8.self)
            let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            let path: String
            if parts[2].isEmpty {
                // Rename/copy: `<added>\t<removed>\t\0<oldPath>\0<newPath>\0`
                guard records.next() != nil, let newPath = records.next() else { break }
                path = String(decoding: newPath, as: UTF8.self)
            } else {
                path = String(parts[2])
            }
            guard let added = Int(parts[0]), let removed = Int(parts[1]) else { continue }
            result[path] = GitLineStat(added: added, removed: removed)
        }
        return result
    }

    /// Line count for a newly created / untracked text file, or `nil` for binary data (contains NUL).
    public static func forUntracked(_ data: Data) -> GitLineStat? {
        guard !data.contains(0) else { return nil }
        guard !data.isEmpty else { return GitLineStat(added: 0, removed: 0) }
        var lines = 0
        for byte in data where byte == 0x0A { lines += 1 }
        if data.last != 0x0A { lines += 1 }
        return GitLineStat(added: lines, removed: 0)
    }
}
