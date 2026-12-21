import Foundation

/// Vertical layout of one diff column inside a hunk, shared by the Mac and iPad renderers.
/// Each displayed row is a band: a real source line (one text paragraph), a note, or a gap
/// where the opposite Split column has a line. Bands in both Split columns get the same
/// heights, so rows stay aligned when either side wraps.
public struct DiffHunkBands {
    public struct Band {
        /// Index into `DiffColumn.lines`, or nil for a gap or note.
        public var line: Int?
        public var note: String?
        public var y: CGFloat = 0
        public var height: CGFloat = 0
        /// The line's wrapped text height before alignment spacing.
        public var natural: CGFloat = 0
        /// Text offset of the paragraph boundary at this band, for hits in gaps.
        public var boundary: Int
    }

    public let column: DiffColumn
    public let side: DiffColumn.Side
    public private(set) var bands: [Band] = []
    /// Top of the first paragraph within the column.
    public private(set) var top: CGFloat = 0

    public init(_ hunk: SplitDiffDocument.Hunk, side: DiffColumn.Side) {
        column = DiffColumn(hunk, side: side)
        self.side = side
        var next = 0
        var boundary = 0
        func add(_ kind: SplitDiffDocument.CellKind?, _ note: String?) {
            var band = Band(boundary: boundary)
            if kind == .note { band.note = note }
            else if kind != nil, column.lines.indices.contains(next) {
                band.line = next
                boundary = NSMaxRange(column.lines[next].range)
                next += 1
            }
            bands.append(band)
        }
        switch side {
        case .old: hunk.rows.forEach { add($0.left?.kind, $0.left?.text) }
        case .new: hunk.rows.forEach { add($0.right?.kind, $0.right?.text) }
        case .unified: hunk.unifiedRows.forEach { add($0.kind, $0.text) }
        }
    }

    /// The column's text: one paragraph per source line, matching `DiffColumn` offsets.
    public var text: String { column.lines.map { $0.source.text + "\n" }.joined() }

    /// Records each line's wrapped height (keyed by the paragraph's start offset) and raises
    /// the shared row heights to fit it. `minimum` rows start at one line of text.
    public mutating func measure(_ natural: [Int: CGFloat], into heights: inout [CGFloat]) {
        for i in bands.indices {
            guard let index = bands[i].line, let height = natural[column.lines[index].range.location] else { continue }
            bands[i].natural = height
            heights[i] = max(heights[i], ceil(height) + 2)
        }
    }

    /// Places the bands at the shared heights and returns the paragraph spacing each line
    /// needs so the next real line starts at its band.
    public mutating func align(_ heights: [CGFloat]) -> [(range: NSRange, spacing: CGFloat)] {
        var spacing: [(NSRange, CGFloat)] = []
        var y: CGFloat = 0
        var previous: Int?
        for i in bands.indices {
            bands[i].y = y
            bands[i].height = heights[i]
            if bands[i].line != nil {
                if let previous, let line = bands[previous].line {
                    spacing.append((column.lines[line].range, y - bands[previous].y - bands[previous].natural))
                } else { top = y + 1 }
                previous = i
            }
            y += heights[i]
        }
        return spacing
    }

    /// The text range for a point at `y`: a caret, or the whole line when `whole` (gutter or
    /// line selection). `offset` supplies the platform's character index for the point.
    public func hit(y: CGFloat, whole: Bool, offset: () -> Int) -> NSRange {
        let end = NSRange(location: y < 0 ? 0 : column.length, length: 0)
        guard y >= 0, let band = bands.first(where: { $0.y + $0.height > y }) else { return end }
        guard let index = band.line else { return NSRange(location: band.boundary, length: 0) }
        let range = column.lines[index].range
        if whole { return range }
        if y >= band.y + band.natural + 1 { return NSRange(location: NSMaxRange(range), length: 0) }
        return NSRange(location: min(NSMaxRange(range) - 1, max(range.location, offset())), length: 0)
    }
}

extension DiffSelection {
    /// A press: a caret, word or whole lines in `hunk`. With `extending` (Shift and a selection
    /// on the same file and side) the previous anchor is kept. The reverse anchor is what a
    /// drag back above the start keeps selected (the far end of a word or line).
    public static func begin(file: Int, side: Side, hunk: Int, range: NSRange,
                             extending previous: DiffSelection?) -> (selection: DiffSelection, reverseAnchor: Position) {
        let kept = previous.flatMap { $0.fileID == file && $0.side == side ? $0.anchor : nil }
        let start = kept ?? Position(hunk, range.location)
        let end = Position(hunk, NSMaxRange(range))
        let selection = DiffSelection(fileID: file, side: side, anchor: start,
                                      head: end < start ? Position(hunk, range.location) : end)
        return (selection, kept != nil ? start : end)
    }

    /// The selection after dragging to `range` in `hunk`. Drags stay on the starting side.
    public func dragged(to hunk: Int, range: NSRange, reverseAnchor: Position) -> DiffSelection {
        let start = Position(hunk, range.location)
        let reverse = start < anchor
        return DiffSelection(fileID: fileID, side: side, anchor: reverse ? reverseAnchor : anchor,
                             head: reverse ? start : Position(hunk, NSMaxRange(range)), origin: origin)
    }

    /// Every line of one file on one side.
    public static func all(_ file: SplitDiffDocument.FileSection, side: Side) -> DiffSelection? {
        guard let last = file.hunks.last else { return nil }
        return DiffSelection(fileID: file.id, side: side, anchor: Position(0, 0),
                             head: Position(file.hunks.count - 1, DiffColumn(last, side: side).length))
    }
}
