import EditorCore
import Foundation

/// Segment IDs for `SegmentedFindController` in split and unified diffs.
public enum SplitDiffSegmentID: Hashable {
    case top
    case bottom
    case preamble(Int)
    case fileHeader(Int)
    case hunkHeader(file: Int, hunk: Int)
    case cell(file: Int, hunk: Int, row: Int, isRight: Bool)
    case unifiedHunk(file: Int, hunk: Int)
}

public extension SplitDiffDocument {
    /// What Find searches in a diff: its headers, and its lines as the layout shows them.
    @MainActor
    func findSegments(split: Bool) -> [SegmentedFindController.Segment] {
        var segments: [SegmentedFindController.Segment] = []
        func add(_ id: SplitDiffSegmentID, _ text: String) {
            if !text.isEmpty { segments.append(.init(id: id, text: text)) }
        }
        for (index, line) in preamble.enumerated() { add(.preamble(index), line.text) }
        for file in files {
            if let path = file.displayPath { add(.fileHeader(file.id), path) }
            for hunk in file.hunks {
                add(.hunkHeader(file: file.id, hunk: hunk.id), hunk.header)
                if split {
                    for row in hunk.rows {
                        if let left = row.left, left.kind != .note {
                            add(.cell(file: file.id, hunk: hunk.id, row: row.id, isRight: false), left.text)
                        }
                        if let right = row.right, right.kind != .note {
                            add(.cell(file: file.id, hunk: hunk.id, row: row.id, isRight: true), right.text)
                        }
                    }
                } else {
                    add(.unifiedHunk(file: file.id, hunk: hunk.id),
                        hunk.unifiedRows.filter { $0.kind != .note }.map(\.text).joined(separator: "\n"))
                }
            }
        }
        return segments
    }
}

public extension SegmentedFindController {
    /// The matches in a header or other single line.
    func matches(in id: SplitDiffSegmentID) -> [(range: NSRange, isActive: Bool)] {
        guard isHighlighting else { return [] }
        return segmentMatches.enumerated().compactMap { index, match in
            match.id == AnyHashable(id) ? (match.range, index == findState.activeMatchIndex) : nil
        }
    }

    /// The matches in one column of a hunk, as ranges of the column's text.
    func matches(in bands: DiffHunkBands, file: Int, hunk: Int) -> [(range: NSRange, isActive: Bool)] {
        guard isHighlighting else { return [] }
        var offsets: [SplitDiffSegmentID: Int] = [:]
        if bands.side == .unified {
            offsets[.unifiedHunk(file: file, hunk: hunk)] = 0
        } else {
            for (row, band) in bands.bands.enumerated() {
                guard let line = band.line else { continue }
                offsets[.cell(file: file, hunk: hunk, row: row, isRight: bands.side == .new)] = bands.column.lines[line].range.location
            }
        }
        return segmentMatches.enumerated().compactMap { index, match in
            guard let id = match.id.base as? SplitDiffSegmentID, let offset = offsets[id] else { return nil }
            let range = NSRange(location: match.range.location + offset, length: match.range.length)
            guard NSMaxRange(range) <= bands.column.length else { return nil }
            return (range, index == findState.activeMatchIndex)
        }
    }
}
