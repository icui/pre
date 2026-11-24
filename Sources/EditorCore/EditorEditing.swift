import Foundation

/// Parsed destination for Go to Line (`:42`, `:42:10`, `42,10`).
public struct GoToLineTarget: Equatable, Sendable {
    public let line: Int
    public let column: Int?

    public init(line: Int, column: Int? = nil) {
        self.line = line
        self.column = column
    }

    /// Parses a line (and optional column) from user input such as `:42`, `:42:10`, or `42,10`.
    public static func parse(_ raw: String) -> GoToLineTarget? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix(":") {
            text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        guard !text.isEmpty else { return nil }
        let separators = CharacterSet(charactersIn: ":,")
        let parts = text.components(separatedBy: separators).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count <= 2, let line = Int(parts[0]), line >= 1 else { return nil }
        if parts.count == 1 || parts[1].isEmpty {
            return GoToLineTarget(line: line, column: nil)
        }
        guard let column = Int(parts[1]), column >= 1 else { return nil }
        return GoToLineTarget(line: line, column: column)
    }
}

/// Effective indentation settings for a buffer (detected from file contents or inherited from settings).
public struct IndentationStyle: Equatable, Sendable {
    public var insertSpaces: Bool
    public var tabSize: Int

    public init(insertSpaces: Bool = true, tabSize: Int = 4) {
        self.insertSpaces = insertSpaces
        self.tabSize = max(1, min(16, tabSize))
    }

    /// One indentation level as inserted text.
    public var unit: String {
        insertSpaces ? String(repeating: " ", count: tabSize) : "\t"
    }

    /// Detects indentation style from the first `maxLines` non-empty lines of `text`.
    /// Returns `nil` when the file has no indented lines (caller falls back to settings).
    public static func detect(in text: NSString, fallback: IndentationStyle, maxLines: Int = 2000) -> IndentationStyle? {
        let length = text.length
        guard length > 0 else { return nil }

        var tabLines = 0
        var spaceLines = 0
        var diffVotes: [Int: Int] = [:]
        var positiveSpaceIndents: [Int] = []
        var prevSpaces = 0
        var nonEmptySeen = 0

        var pos = 0
        while pos < length && nonEmptySeen < maxLines {
            let lineStart = pos
            var lineEnd = pos
            while lineEnd < length {
                let c = text.character(at: lineEnd)
                if c == 0x0A || c == 0x0D { break }
                lineEnd += 1
            }

            // Advance `pos` past line ending for next iteration.
            if lineEnd < length {
                if text.character(at: lineEnd) == 0x0D, lineEnd + 1 < length, text.character(at: lineEnd + 1) == 0x0A {
                    pos = lineEnd + 2
                } else {
                    pos = lineEnd + 1
                }
            } else {
                pos = length
            }

            // Measure leading whitespace.
            var cursor = lineStart
            var spaces = 0
            var tabs = 0
            while cursor < lineEnd {
                let c = text.character(at: cursor)
                if c == 0x20 {
                    spaces += 1
                } else if c == 0x09 {
                    tabs += 1
                } else {
                    break
                }
                cursor += 1
            }

            // Skip blank / whitespace-only lines.
            guard cursor < lineEnd else { continue }
            nonEmptySeen += 1

            let firstContent = text.character(at: cursor)
            if tabs > 0 && spaces == 0 {
                tabLines += 1
                prevSpaces = 0
                continue
            }
            if tabs > 0 {
                // Leading tab(s) with trailing alignment spaces still counts as tab indentation.
                if text.character(at: lineStart) == 0x09 {
                    tabLines += 1
                    prevSpaces = 0
                    continue
                }
            }

            // Skip single-space Javadoc / C block-comment continuation lines (` * ...`).
            if firstContent == 0x2A /* '*' */ && (spaces == 1 || spaces == prevSpaces + 1) {
                continue
            }

            if spaces >= 2 {
                spaceLines += 1
                if spaces <= 8 {
                    positiveSpaceIndents.append(spaces)
                }
            }

            if spaces > prevSpaces {
                let diff = spaces - prevSpaces
                if (2...8).contains(diff) {
                    diffVotes[diff, default: 0] += 1
                }
            }
            prevSpaces = spaces
        }

        guard tabLines > 0 || spaceLines > 0 else { return nil }
        if tabLines > spaceLines {
            return IndentationStyle(insertSpaces: false, tabSize: fallback.tabSize)
        }

        let detectedWidth: Int
        if let best = bestSpaceWidth(from: diffVotes, fallback: fallback.tabSize) {
            detectedWidth = best
        } else if let minIndent = positiveSpaceIndents.min() {
            detectedWidth = minIndent
        } else {
            detectedWidth = fallback.tabSize
        }
        return IndentationStyle(insertSpaces: true, tabSize: detectedWidth)
    }

    private static func bestSpaceWidth(from votes: [Int: Int], fallback: Int) -> Int? {
        guard !votes.isEmpty else { return nil }
        let preferred = [2, 4, 8, 6, 3, 5, 7]
        return votes.max { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            // On a tie, prefer the user's configured tabSize, then common even widths.
            if lhs.key == fallback { return false }
            if rhs.key == fallback { return true }
            let li = preferred.firstIndex(of: lhs.key) ?? Int.max
            let ri = preferred.firstIndex(of: rhs.key) ?? Int.max
            return li > ri
        }?.key
    }
}

/// An atomic text replacement and the resulting selection, ready to apply as a single undoable edit.
public struct TextEdit: Equatable, Sendable {
    public let range: NSRange
    public let replacement: String
    public let selection: NSRange

    public init(range: NSRange, replacement: String, selection: NSRange) {
        self.range = range
        self.replacement = replacement
        self.selection = selection
    }

    /// Applies this edit to a string and returns the resulting string (for tests and pure callers).
    public func applying(to text: String) -> String {
        let mutable = NSMutableString(string: text)
        mutable.replaceCharacters(in: range, with: replacement)
        return mutable as String
    }
}

/// Pure text-editing operations shared by menus, shortcuts, and tests.
public enum EditorEditing {
    private struct LineSpan {
        /// Start of the line in UTF-16 units.
        let start: Int
        /// End of line content (before `\r\n`, `\n`, or `\r`).
        let contentEnd: Int
        /// End of line including its line-break characters.
        let fullEnd: Int
    }

    // MARK: - Toggle Comment

    /// Toggles line or block comments for `selection` using the language's `tokens`.
    public static func toggleComment(in text: NSString, selection: NSRange, tokens: CommentTokens) -> TextEdit? {
        let clamped = clamp(selection, to: text.length)
        if let lineToken = tokens.line, !lineToken.isEmpty {
            return toggleLineComment(in: text, selection: clamped, token: lineToken)
        }
        if let block = tokens.block, !block.open.isEmpty, !block.close.isEmpty {
            return toggleBlockComment(in: text, selection: clamped, open: block.open, close: block.close)
        }
        return nil
    }

    private static func toggleLineComment(in text: NSString, selection: NSRange, token: String) -> TextEdit {
        let lines = targetLines(in: text, selection: selection)
        let blockStart = lines.first!.start
        let blockEnd = lines.last!.contentEnd
        let tokenLength = (token as NSString).length

        let nonBlankLines = lines.filter { !isWhitespaceOnly(text, from: $0.start, to: $0.contentEnd) }
        let allBlank = nonBlankLines.isEmpty
        let activeLines = allBlank ? lines : nonBlankLines

        let shouldUncomment = activeLines.allSatisfy { line in
            let first = firstNonWhitespace(in: text, from: line.start, to: line.contentEnd)
            return matches(token, in: text, at: first, limit: line.contentEnd)
        }

        let commonIndent: Int
        if shouldUncomment {
            commonIndent = 0
        } else if allBlank {
            commonIndent = lines.map { firstNonWhitespace(in: text, from: $0.start, to: $0.contentEnd) - $0.start }.min() ?? 0
        } else {
            commonIndent = nonBlankLines.map { firstNonWhitespace(in: text, from: $0.start, to: $0.contentEnd) - $0.start }.min() ?? 0
        }

        let replacement = NSMutableString()
        var selectionStart = selection.location
        var selectionEnd = NSMaxRange(selection)
        var cumulativeDelta = 0

        for (index, line) in lines.enumerated() {
            let lineText = text.substring(with: NSRange(location: line.start, length: line.contentEnd - line.start))
            let isBlank = isWhitespaceOnly(text, from: line.start, to: line.contentEnd)
            var lineDelta = 0
            var editOffsetInLine = 0

            if shouldUncomment {
                let first = firstNonWhitespace(in: text, from: line.start, to: line.contentEnd)
                if matches(token, in: text, at: first, limit: line.contentEnd) {
                    var removeLength = tokenLength
                    if first + removeLength < line.contentEnd, text.character(at: first + removeLength) == 0x20 {
                        removeLength += 1
                    }
                    editOffsetInLine = first - line.start
                    lineDelta = -removeLength
                    let mutableLine = NSMutableString(string: lineText)
                    mutableLine.deleteCharacters(in: NSRange(location: editOffsetInLine, length: removeLength))
                    replacement.append(mutableLine as String)
                } else {
                    replacement.append(lineText)
                }
            } else if !isBlank || allBlank {
                let insertAt = min(commonIndent, line.contentEnd - line.start)
                let prefix = token + " "
                editOffsetInLine = insertAt
                lineDelta = (prefix as NSString).length
                let mutableLine = NSMutableString(string: lineText)
                mutableLine.insert(prefix, at: insertAt)
                replacement.append(mutableLine as String)
            } else {
                replacement.append(lineText)
            }

            let editPos = line.start + editOffsetInLine
            selectionStart = adjust(offset: selectionStart, editPosition: editPos, delta: lineDelta,
                                    lineStart: line.start, previousCumulative: cumulativeDelta,
                                    isRangeStart: selection.length > 0)
            selectionEnd = adjust(offset: selectionEnd, editPosition: editPos, delta: lineDelta,
                                  lineStart: line.start, previousCumulative: cumulativeDelta,
                                  isRangeStart: false)
            cumulativeDelta += lineDelta

            if index + 1 < lines.count {
                replacement.append(text.substring(with: NSRange(location: line.contentEnd, length: line.fullEnd - line.contentEnd)))
            }
        }

        let finalStart = max(blockStart, selectionStart)
        let finalEnd = max(finalStart, selectionEnd)
        return TextEdit(
            range: NSRange(location: blockStart, length: blockEnd - blockStart),
            replacement: replacement as String,
            selection: NSRange(location: finalStart, length: finalEnd - finalStart)
        )
    }

    private static func toggleBlockComment(in text: NSString, selection: NSRange, open: String, close: String) -> TextEdit {
        let openLen = (open as NSString).length
        let closeLen = (close as NSString).length

        if selection.length > 0 {
            let selected = text.substring(with: selection)
            // Case 1: selection itself is wrapped by open...close.
            if selected.hasPrefix(open) && selected.hasSuffix(close) && selection.length >= openLen + closeLen {
                var innerStart = openLen
                var innerEnd = selection.length - closeLen
                let nsSelected = selected as NSString
                if innerStart < innerEnd, nsSelected.character(at: innerStart) == 0x20 { innerStart += 1 }
                if innerEnd > innerStart, nsSelected.character(at: innerEnd - 1) == 0x20 { innerEnd -= 1 }
                let inner = nsSelected.substring(with: NSRange(location: innerStart, length: innerEnd - innerStart))
                return TextEdit(range: selection, replacement: inner,
                                selection: NSRange(location: selection.location, length: (inner as NSString).length))
            }

            // Case 2: open sits immediately before selection and close sits immediately after.
            if let surrounding = surroundingBlockComment(in: text, around: selection, open: open, close: close) {
                return TextEdit(range: surrounding, replacement: selected,
                                selection: NSRange(location: surrounding.location, length: selection.length))
            }

            // Case 3: wrap selection.
            let wrapped = "\(open) \(selected) \(close)"
            return TextEdit(range: selection, replacement: wrapped,
                            selection: NSRange(location: selection.location, length: (wrapped as NSString).length))
        }

        // Caret (no selection): operate on current line's non-whitespace content.
        let line = lineSpan(in: text, at: selection.location)
        let first = firstNonWhitespace(in: text, from: line.start, to: line.contentEnd)
        var last = line.contentEnd
        while last > first {
            let c = text.character(at: last - 1)
            if c == 0x20 || c == 0x09 { last -= 1 } else { break }
        }

        // Blank line: insert `open  close` with caret in the middle.
        if first == last {
            let inserted = "\(open)  \(close)"
            return TextEdit(range: NSRange(location: selection.location, length: 0),
                            replacement: inserted,
                            selection: NSRange(location: selection.location + openLen + 1, length: 0))
        }

        let contentRange = NSRange(location: first, length: last - first)
        let content = text.substring(with: contentRange)
        if content.hasPrefix(open) && content.hasSuffix(close) && contentRange.length >= openLen + closeLen {
            let nsContent = content as NSString
            var innerStart = openLen
            var innerEnd = contentRange.length - closeLen
            if innerStart < innerEnd, nsContent.character(at: innerStart) == 0x20 { innerStart += 1 }
            if innerEnd > innerStart, nsContent.character(at: innerEnd - 1) == 0x20 { innerEnd -= 1 }
            let inner = nsContent.substring(with: NSRange(location: innerStart, length: innerEnd - innerStart))
            let newCaret: Int
            if selection.location <= first + innerStart {
                newCaret = first
            } else if selection.location >= first + innerEnd {
                newCaret = first + (inner as NSString).length
            } else {
                newCaret = selection.location - innerStart
            }
            return TextEdit(range: contentRange, replacement: inner,
                            selection: NSRange(location: newCaret, length: 0))
        }

        let wrapped = "\(open) \(content) \(close)"
        let newCaret: Int
        if selection.location <= first {
            newCaret = first + openLen + 1
        } else if selection.location >= last {
            newCaret = first + openLen + 1 + contentRange.length
        } else {
            newCaret = selection.location + openLen + 1
        }
        return TextEdit(range: contentRange, replacement: wrapped,
                        selection: NSRange(location: newCaret, length: 0))
    }

    private static func surroundingBlockComment(in text: NSString, around selection: NSRange,
                                                open: String, close: String) -> NSRange? {
        let openLen = (open as NSString).length
        let closeLen = (close as NSString).length
        var start = selection.location
        if start > 0, text.character(at: start - 1) == 0x20 { start -= 1 }
        start -= openLen
        guard start >= 0, matches(open, in: text, at: start, limit: text.length) else { return nil }

        var end = NSMaxRange(selection)
        if end < text.length, text.character(at: end) == 0x20 { end += 1 }
        guard matches(close, in: text, at: end, limit: text.length) else { return nil }
        end += closeLen
        return NSRange(location: start, length: end - start)
    }

    // MARK: - Indent & Outdent

    /// Indents every line spanned by `selection` by one `style.unit`.
    public static func indent(in text: NSString, selection: NSRange, style: IndentationStyle) -> TextEdit {
        let clamped = clamp(selection, to: text.length)
        let lines = targetLines(in: text, selection: clamped)
        let blockStart = lines.first!.start
        let blockEnd = lines.last!.contentEnd
        let unit = style.unit
        let unitLen = (unit as NSString).length
        let multiLine = lines.count > 1

        let replacement = NSMutableString()
        var selectionStart = clamped.location
        var selectionEnd = NSMaxRange(clamped)
        var cumulativeDelta = 0

        for (index, line) in lines.enumerated() {
            let lineText = text.substring(with: NSRange(location: line.start, length: line.contentEnd - line.start))
            let shouldIndent = !multiLine || line.contentEnd > line.start
            let delta = shouldIndent ? unitLen : 0
            if shouldIndent {
                replacement.append(unit)
            }
            replacement.append(lineText)

            if delta > 0 {
                let originalStart = clamped.location
                if index == 0 {
                    // Preserve column-0 line selection so repeated Indent/Outdent keeps whole lines selected.
                    if clamped.length == 0 || originalStart > line.start {
                        selectionStart += delta
                    }
                }
                if NSMaxRange(clamped) >= line.start {
                    selectionEnd += delta
                }
            }
            cumulativeDelta += delta

            if index + 1 < lines.count {
                replacement.append(text.substring(with: NSRange(location: line.contentEnd, length: line.fullEnd - line.contentEnd)))
            }
        }

        return TextEdit(
            range: NSRange(location: blockStart, length: blockEnd - blockStart),
            replacement: replacement as String,
            selection: NSRange(location: selectionStart, length: max(0, selectionEnd - selectionStart))
        )
    }

    /// Outdents every line spanned by `selection` by one tab or up to `style.tabSize` spaces.
    /// Returns `nil` if none of the spanned lines has leading indentation.
    public static func outdent(in text: NSString, selection: NSRange, style: IndentationStyle) -> TextEdit? {
        let clamped = clamp(selection, to: text.length)
        let lines = targetLines(in: text, selection: clamped)
        let blockStart = lines.first!.start
        let blockEnd = lines.last!.contentEnd

        let replacement = NSMutableString()
        var selectionStart = clamped.location
        var selectionEnd = NSMaxRange(clamped)
        var totalRemoved = 0

        for (index, line) in lines.enumerated() {
            let removeCount = outdentLength(in: text, lineStart: line.start, lineEnd: line.contentEnd, tabSize: style.tabSize)
            let keptRange = NSRange(location: line.start + removeCount, length: line.contentEnd - line.start - removeCount)
            replacement.append(text.substring(with: keptRange))

            if removeCount > 0 {
                let origStart = clamped.location
                let origEnd = NSMaxRange(clamped)
                if origStart > line.start {
                    let removedBeforeStart = min(removeCount, origStart - line.start)
                    selectionStart -= removedBeforeStart
                }
                if origEnd > line.start {
                    let removedBeforeEnd = min(removeCount, origEnd - line.start)
                    selectionEnd -= removedBeforeEnd
                }
                totalRemoved += removeCount
            }

            if index + 1 < lines.count {
                replacement.append(text.substring(with: NSRange(location: line.contentEnd, length: line.fullEnd - line.contentEnd)))
            }
        }

        guard totalRemoved > 0 else { return nil }
        let finalStart = max(blockStart, selectionStart)
        let finalEnd = max(finalStart, selectionEnd)
        return TextEdit(
            range: NSRange(location: blockStart, length: blockEnd - blockStart),
            replacement: replacement as String,
            selection: NSRange(location: finalStart, length: finalEnd - finalStart)
        )
    }

    private static func outdentLength(in text: NSString, lineStart: Int, lineEnd: Int, tabSize: Int) -> Int {
        guard lineStart < lineEnd else { return 0 }
        if text.character(at: lineStart) == 0x09 { return 1 }
        var count = 0
        while count < tabSize && lineStart + count < lineEnd {
            let c = text.character(at: lineStart + count)
            if c == 0x20 {
                count += 1
            } else if c == 0x09 {
                count += 1
                break
            } else {
                break
            }
        }
        return count
    }

    // MARK: - Auto-indent on Return

    /// Computes the newline + auto-indentation edit when pressing Return at `selection`.
    public static func autoIndentNewline(in text: NSString, selection: NSRange, style: IndentationStyle) -> TextEdit {
        let clamped = clamp(selection, to: text.length)
        let line = lineSpan(in: text, at: clamped.location)

        // Leading whitespace before the caret (never copies whitespace to the right of the caret).
        var indentEnd = line.start
        while indentEnd < clamped.location {
            let c = text.character(at: indentEnd)
            if c == 0x20 || c == 0x09 { indentEnd += 1 } else { break }
        }
        let baseIndent = text.substring(with: NSRange(location: line.start, length: indentEnd - line.start))

        // Last non-whitespace character before caret on this line.
        var beforeCaret = clamped.location
        while beforeCaret > line.start {
            let c = text.character(at: beforeCaret - 1)
            if c == 0x20 || c == 0x09 { beforeCaret -= 1 } else { break }
        }
        let opener: unichar? = beforeCaret > line.start ? text.character(at: beforeCaret - 1) : nil

        // First non-whitespace character after selection on the same line.
        let afterSelection = NSMaxRange(clamped)
        let afterLine = lineSpan(in: text, at: afterSelection)
        var nextNonSpace = afterSelection
        while nextNonSpace < afterLine.contentEnd {
            let c = text.character(at: nextNonSpace)
            if c == 0x20 || c == 0x09 { nextNonSpace += 1 } else { break }
        }
        let closer: unichar? = nextNonSpace < afterLine.contentEnd ? text.character(at: nextNonSpace) : nil

        // Splitting an empty bracket pair like `{|}` or `(|)` puts the closing bracket on its own line.
        if let opener, let closer, isMatchingPair(open: opener, close: closer) {
            let inner = "\n" + baseIndent + style.unit
            let inserted = inner + "\n" + baseIndent
            let caret = clamped.location + (inner as NSString).length
            return TextEdit(range: clamped, replacement: inserted, selection: NSRange(location: caret, length: 0))
        }

        let increasesIndent: Bool
        if let opener {
            increasesIndent = opener == 0x7B /* '{' */ || opener == 0x28 /* '(' */ || opener == 0x5B /* '[' */ || opener == 0x3A /* ':' */
        } else {
            increasesIndent = false
        }

        let inserted = "\n" + baseIndent + (increasesIndent ? style.unit : "")
        let caret = clamped.location + (inserted as NSString).length
        return TextEdit(range: clamped, replacement: inserted, selection: NSRange(location: caret, length: 0))
    }

    // MARK: - Helpers

    private static func clamp(_ range: NSRange, to length: Int) -> NSRange {
        let loc = max(0, min(length, range.location))
        let end = max(loc, min(length, NSMaxRange(range)))
        return NSRange(location: loc, length: end - loc)
    }

    private static func lineSpan(in text: NSString, at offset: Int) -> LineSpan {
        let clamped = max(0, min(text.length, offset))
        var start = clamped
        while start > 0 {
            let c = text.character(at: start - 1)
            if c == 0x0A || c == 0x0D { break }
            start -= 1
        }
        var contentEnd = clamped
        while contentEnd < text.length {
            let c = text.character(at: contentEnd)
            if c == 0x0A || c == 0x0D { break }
            contentEnd += 1
        }
        var fullEnd = contentEnd
        if fullEnd < text.length {
            if text.character(at: fullEnd) == 0x0D, fullEnd + 1 < text.length, text.character(at: fullEnd + 1) == 0x0A {
                fullEnd += 2
            } else {
                fullEnd += 1
            }
        }
        return LineSpan(start: start, contentEnd: contentEnd, fullEnd: fullEnd)
    }

    private static func targetLines(in text: NSString, selection: NSRange) -> [LineSpan] {
        let first = lineSpan(in: text, at: selection.location)
        if selection.length == 0 {
            return [first]
        }
        var endOffset = NSMaxRange(selection)
        // If selection ends at column 0 of a later line, don't include that trailing line.
        if endOffset > selection.location && endOffset > 0 {
            let prev = text.character(at: endOffset - 1)
            if prev == 0x0A || prev == 0x0D {
                endOffset -= 1
            }
        }
        var lines = [first]
        var current = first
        while current.fullEnd <= endOffset && current.fullEnd < text.length {
            current = lineSpan(in: text, at: current.fullEnd)
            lines.append(current)
        }
        return lines
    }

    private static func firstNonWhitespace(in text: NSString, from start: Int, to end: Int) -> Int {
        var i = start
        while i < end {
            let c = text.character(at: i)
            if c == 0x20 || c == 0x09 { i += 1 } else { break }
        }
        return i
    }

    private static func isWhitespaceOnly(_ text: NSString, from start: Int, to end: Int) -> Bool {
        firstNonWhitespace(in: text, from: start, to: end) == end
    }

    private static func matches(_ token: String, in text: NSString, at location: Int, limit: Int) -> Bool {
        let nsToken = token as NSString
        guard location >= 0, location + nsToken.length <= limit else { return false }
        for i in 0..<nsToken.length {
            if text.character(at: location + i) != nsToken.character(at: i) { return false }
        }
        return true
    }

    private static func adjust(offset: Int, editPosition: Int, delta: Int, lineStart: Int,
                               previousCumulative: Int, isRangeStart: Bool) -> Int {
        guard delta != 0 else { return offset }
        let adjustedEditPos = editPosition + previousCumulative
        let adjustedLineStart = lineStart + previousCumulative
        if delta > 0 {
            if offset > adjustedEditPos || (!isRangeStart && offset == adjustedEditPos) {
                return offset + delta
            }
            return offset
        } else {
            let removed = -delta
            if offset <= adjustedEditPos {
                return offset
            }
            if offset < adjustedEditPos + removed {
                return max(adjustedLineStart, adjustedEditPos)
            }
            return offset - removed
        }
    }

    private static func isMatchingPair(open: unichar, close: unichar) -> Bool {
        (open == 0x7B && close == 0x7D) || (open == 0x28 && close == 0x29) || (open == 0x5B && close == 0x5D)
    }
}

/// Matched pair of bracket offsets (UTF-16 indices) with `open < close`.
public struct BracketMatch: Equatable, Sendable {
    public let open: Int
    public let close: Int

    public init(open: Int, close: Int) {
        self.open = open
        self.close = close
    }
}

/// Finds the matching `()`, `[]`, or `{}` bracket adjacent to a caret position.
public enum BracketMatcher {
    /// Checks `caret - 1` first, then `caret`. Bounded by `maxScan` UTF-16 units so large files
    /// never stall during selection changes.
    public static func match(in text: NSString, caret: Int, maxScan: Int = 65_536) -> BracketMatch? {
        let length = text.length
        guard length >= 2 else { return nil }
        let candidates = [caret - 1, caret]
        for origin in candidates where origin >= 0 && origin < length {
            let ch = text.character(at: origin)
            if let closer = closingBracket(for: ch) {
                if let found = scanForward(in: text, from: origin, open: ch, close: closer, maxScan: maxScan) {
                    return BracketMatch(open: origin, close: found)
                }
                return nil
            }
            if let opener = openingBracket(for: ch) {
                if let found = scanBackward(in: text, from: origin, open: opener, close: ch, maxScan: maxScan) {
                    return BracketMatch(open: found, close: origin)
                }
                return nil
            }
        }
        return nil
    }

    private static func closingBracket(for ch: unichar) -> unichar? {
        switch ch {
        case 0x28: 0x29 // ( -> )
        case 0x5B: 0x5D // [ -> ]
        case 0x7B: 0x7D // { -> }
        default: nil
        }
    }

    private static func openingBracket(for ch: unichar) -> unichar? {
        switch ch {
        case 0x29: 0x28 // ) -> (
        case 0x5D: 0x5B // ] -> [
        case 0x7D: 0x7B // } -> {
        default: nil
        }
    }

    private static func scanForward(in text: NSString, from origin: Int, open: unichar, close: unichar, maxScan: Int) -> Int? {
        let limit = min(text.length, origin + 1 + maxScan)
        var depth = 1
        var i = origin + 1
        while i < limit {
            let c = text.character(at: i)
            if c == open {
                depth += 1
            } else if c == close {
                depth -= 1
                if depth == 0 { return i }
            }
            i += 1
        }
        return nil
    }

    private static func scanBackward(in text: NSString, from origin: Int, open: unichar, close: unichar, maxScan: Int) -> Int? {
        let limit = max(0, origin - maxScan)
        var depth = 1
        var i = origin - 1
        while i >= limit {
            let c = text.character(at: i)
            if c == close {
                depth += 1
            } else if c == open {
                depth -= 1
                if depth == 0 { return i }
            }
            i -= 1
        }
        return nil
    }
}
