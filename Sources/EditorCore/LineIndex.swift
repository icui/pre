import Foundation

/// UTF-16 offsets where each line starts, for the editor's line-number gutter and line navigation.
/// A line ends at `\n`, `\r\n` or a lone `\r` (files with mixed endings keep their raw separators),
/// and text ending with a separator has an empty last line. Edits update the index in place, so
/// typing in a large file doesn't rescan it.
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

    /// 1-based line and 1-based UTF-16 column for `offset`.
    public func lineAndColumn(at offset: Int) -> (line: Int, column: Int) {
        let clamped = max(0, offset)
        let line = lineNumber(at: clamped)
        let start = starts[line - 1]
        return (line, clamped - start + 1)
    }

    /// UTF-16 range of the 1-based `line`'s content, excluding its trailing line break.
    /// `line` is clamped to `1...lineCount`.
    public func contentRange(forLine line: Int, in text: NSString) -> NSRange {
        let index = max(0, min(starts.count - 1, line - 1))
        let start = starts[index]
        var end = index + 1 < starts.count ? starts[index + 1] : text.length
        if end > start, end <= text.length {
            let last = text.character(at: end - 1)
            if last == 0x0A {
                end -= 1
                if end > start, text.character(at: end - 1) == 0x0D {
                    end -= 1
                }
            } else if last == 0x0D {
                end -= 1
            }
        }
        return NSRange(location: start, length: max(0, end - start))
    }

    /// UTF-16 offset for a 1-based `line` and optional 1-based `column`, clamped to the line's
    /// content range.
    public func offset(line: Int, column: Int? = nil, in text: NSString) -> Int {
        let content = contentRange(forLine: line, in: text)
        guard let column else { return content.location }
        let delta = max(0, min(content.length, column - 1))
        return content.location + delta
    }

    /// True when `offset` is where a line begins.
    public func isLineStart(_ offset: Int) -> Bool {
        starts[lineNumber(at: offset) - 1] == offset
    }

    /// Display columns of the widest line touching `range` (every line when nil). A tab advances
    /// to the next multiple of `tabSize` and characters from U+1100 up count as two columns, so
    /// a monospaced rendering is never wider than the result.
    public func widestColumns(in text: NSString, touching range: NSRange? = nil, tabSize: Int) -> Int {
        var lower = 0, upper = text.length
        if let range {
            lower = starts[lineNumber(at: range.location) - 1]
            let last = lineNumber(at: min(NSMaxRange(range), text.length))
            upper = last < starts.count ? starts[last] : text.length
        }
        let tab = max(1, tabSize)
        var widest = 0, column = 0
        var buffer = [unichar](repeating: 0, count: 4096)
        var p = lower
        while p < upper {
            let n = min(buffer.count, upper - p)
            text.getCharacters(&buffer, range: NSRange(location: p, length: n))
            for c in buffer[..<n] {
                switch c {
                case 0x0A, 0x0D: widest = max(widest, column); column = 0
                case 0x09: column += tab - column % tab
                case 0xDC00...0xDFFF: break
                case ..<0x1100: column += 1
                default: column += 2
                }
            }
            p += n
        }
        return max(widest, column)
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
