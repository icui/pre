import Foundation

/// Display offsets are TextKit UTF-16 offsets. Each real line occupies one paragraph.
/// The paragraph separator is translated back to the original delimiter only on copy.
public struct DiffColumn {
    public enum Side { case old, new, unified }
    public struct Line {
        public let source: SplitDiffDocument.UnifiedRow
        public let range: NSRange
    }
    public let lines: [Line]
    public let length: Int

    public init(_ hunk: SplitDiffDocument.Hunk, side: Side) {
        var offset = 0
        var result: [Line] = []
        for row in hunk.unifiedRows where row.kind != .note {
            if side == .old && row.kind == .added || side == .new && row.kind == .removed { continue }
            let range = NSRange(location: offset, length: row.text.utf16.count + 1)
            result.append(Line(source: row, range: range))
            offset = NSMaxRange(range)
        }
        lines = result
        length = offset
    }
}

public struct DiffSelection {
    public typealias Side = DiffColumn.Side
    public enum Format { case plain, old, new, diff }
    public struct Position: Comparable {
        public let hunk: Int
        public let offset: Int
        public init(_ hunk: Int, _ offset: Int) {
            self.hunk = hunk
            self.offset = offset
        }
        public static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.hunk, lhs.offset) < (rhs.hunk, rhs.offset)
        }
    }

    public let fileID: Int
    public let origin: Side
    public let side: Side
    public let anchor: Position
    public var head: Position

    public init(fileID: Int, side: Side, anchor: Position, head: Position, origin: Side? = nil) {
        self.fileID = fileID
        self.side = side
        self.origin = origin ?? side
        self.anchor = anchor
        self.head = head
    }

    public func range(file: Int, hunk: Int, length: Int) -> NSRange? {
        let start = min(anchor, head), end = max(anchor, head)
        guard file == fileID, (start.hunk...end.hunk).contains(hunk) else { return nil }
        let lower = hunk == start.hunk ? start.offset : 0
        let upper = hunk == end.hunk ? end.offset : length
        guard lower <= upper, upper <= length else { return nil }
        return NSRange(location: lower, length: upper - lower)
    }

    private struct Fragment: Equatable {
        let hunk: Int
        let row: SplitDiffDocument.UnifiedRow
        let local: NSRange
    }

    private func fragments(_ file: SplitDiffDocument.FileSection) -> [Fragment] {
        guard fileID == file.id else { return [] }
        var result: [Fragment] = []
        for i in min(anchor, head).hunk...max(anchor, head).hunk {
            guard file.hunks.indices.contains(i) else { return [] }
            let column = DiffColumn(file.hunks[i], side: side)
            guard let range = range(file: file.id, hunk: i, length: column.length) else { return [] }
            for line in column.lines {
                var part = NSIntersectionRange(line.range, range)
                guard part.length > 0 else { continue }
                part.location -= line.range.location
                result.append(Fragment(hunk: i, row: line.source, local: part))
            }
        }
        return result
    }

    public func copy(_ file: SplitDiffDocument.FileSection, as format: Format = .plain) -> String {
        var result = ""
        var needsBoundary = false
        for fragment in fragments(file) {
            let row = fragment.row
            if format == .old && row.kind == .added || format == .new && row.kind == .removed { continue }
            // Separate displayed versions only when another selected fragment follows.
            if needsBoundary { result += "\n" }
            if format == .diff {
                result += row.parentMarkers ?? (row.kind == .removed ? "-" : row.kind == .added ? "+" : " ")
            }
            let text = row.text as NSString
            var part = fragment.local
            let separator = NSMaxRange(part) > text.length
            if separator { part.length -= 1 }
            if part.length > 0 { result += text.substring(with: text.rangeOfComposedCharacterSequences(for: part)) }
            if separator { result += row.ending }
            needsBoundary = separator && row.ending.isEmpty && side == .unified && (format == .plain || format == .diff)
        }
        return result
    }

    /// A source line is identified by file, hunk and unified row, even for duplicate text.
    /// Reject mappings that would include intervening changes from the opposite version.
    public func mapped(_ file: SplitDiffDocument.FileSection, split: Bool) -> Self? {
        let parts = fragments(file)
        guard let first = parts.first, let last = parts.last else { return nil }
        let removed = parts.contains { $0.row.kind == .removed }
        let added = parts.contains { $0.row.kind == .added }
        if split && removed && added { return nil }
        let target: Side = split ? (removed || (!added && origin == .old) ? .old : .new) : .unified
        func position(_ part: Fragment, _ offset: Int) -> Position? {
            let column = DiffColumn(file.hunks[part.hunk], side: target)
            guard let line = column.lines.first(where: { $0.source.id == part.row.id }) else { return nil }
            return Position(part.hunk, line.range.location + offset)
        }
        guard let start = position(first, first.local.location), let end = position(last, NSMaxRange(last.local)) else { return nil }
        let next = Self(fileID: fileID, side: target, anchor: anchor < head ? start : end,
                        head: anchor < head ? end : start, origin: origin)
        return next.fragments(file) == parts ? next : nil
    }
}

extension SplitDiffDocument.FileSection {
    public func omittedLines(before index: Int) -> Int? {
        guard index > 0, hunks.indices.contains(index) else { return nil }
        let previous = hunks[index - 1].unifiedRows
        let next = hunks[index].unifiedRows
        for key in [\SplitDiffDocument.UnifiedRow.newLineNumber, \.oldLineNumber] {
            guard let end = previous.reversed().lazy.compactMap({ $0[keyPath: key] }).first,
                  let start = next.lazy.compactMap({ $0[keyPath: key] }).first else { continue }
            return start - end > 1 ? start - end - 1 : nil
        }
        return nil
    }
}
