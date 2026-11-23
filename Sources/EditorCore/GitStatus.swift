import Foundation

public struct GitChange: Equatable, Sendable {
    public let path: String
    public let original: String?
    public let index: Character
    public let worktree: Character
    public let conflicted: Bool
}

public struct GitStatus: Equatable, Sendable {
    public var branch = ""
    public var oid = ""
    public var tracking = ""
    /// The upstream branch, such as `origin/main`; empty when none is set.
    public var upstream = ""
    public var changes: [GitChange] = []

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
