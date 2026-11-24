import Foundation

/// UTF-16 offsets where each line starts, for the editor's line-number gutter. A line ends at
/// `\n`, `\r\n` or a lone `\r` (files with mixed endings keep their raw separators), and text
/// ending with a separator has an empty last line. Edits update the index in place, so typing in
/// a large file doesn't rescan it.
public struct LineIndex: Equatable, Sendable {
    /// Sorted; always starts with 0.
    public private(set) var starts: [Int] = [0]

    public init() {}

    public init(_ text: NSString) {
        starts = [0] + Self.breaks(in: text, from: 1, through: text.length)
    }

    public var lineCount: Int { starts.count }

    /// 1-based line number containing `offset`.
    public func lineNumber(at offset: Int) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low + 1
    }

    /// True when `offset` is where a line begins.
    public func isLineStart(_ offset: Int) -> Bool {
        starts[lineNumber(at: offset) - 1] == offset
    }

    /// Updates for an edit, in `NSTextStorage` terms: `editedRange` is the replaced text's range
    /// in `text` (already edited) and `delta` the change in length.
    public mutating func apply(editedRange: NSRange, changeInLength delta: Int, in text: NSString) {
        let oldEnd = editedRange.location + editedRange.length - delta
        // A start at p depends on the characters at p - 1 and p (for `\r\n`), so the starts
        // that can change are those in [location, end] of the edited range.
        let low = max(1, editedRange.location)
        let first = firstIndex(atOrAfter: low)
        let afterOld = firstIndex(atOrAfter: oldEnd + 1)
        let tail = starts[max(first, afterOld)...].map { $0 + delta }
        let fresh = Self.breaks(in: text, from: low, through: min(editedRange.location + editedRange.length, text.length))
        starts = Array(starts[..<first]) + fresh + tail
    }

    private func firstIndex(atOrAfter offset: Int) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] < offset { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// Line starts p in `lower...upper` (p ≥ 1).
    private static func breaks(in text: NSString, from lower: Int, through upper: Int) -> [Int] {
        guard lower <= upper else { return [] }
        let length = text.length
        var result: [Int] = []
        var p = lower
        while p <= upper {
            let c = text.character(at: p - 1)
            if c == 0x0A || (c == 0x0D && (p >= length || text.character(at: p) != 0x0A)) {
                result.append(p)
            }
            p += 1
        }
        return result
    }
}
