import Foundation

/// Colors any range of a document on demand. Scanner state at line starts is remembered every
/// `checkpointSpacing` characters, so painting a screenful rescans at most that much text before
/// it; an edit forgets only the checkpoints after it. Long lines are colored around the
/// requested range instead of in full.
public final class SyntaxHighlighter {
    public let language: SyntaxLanguage
    /// Where embedded languages (Markdown fences, `<script>`) come from.
    public let registry: SyntaxRegistry
    public static let checkpointSpacing = 16_384
    /// Lines longer than this are colored only near the requested range.
    public static let longLine = 20_000

    private var checkpoints: [(offset: Int, state: ScanState)] = [(0, ScanState())]

    public init(language: SyntaxLanguage, registry: SyntaxRegistry = .builtIn) {
        self.language = language
        self.registry = registry
    }

    public var checkpointCount: Int { checkpoints.count }

    /// The text changed starting at `location`: states after it may differ.
    public func edited(at location: Int) {
        while checkpoints.count > 1, checkpoints[checkpoints.count - 1].offset >= location { checkpoints.removeLast() }
    }

    /// Tokens for the lines that contain `range`, and the range they cover (which the caller
    /// should clear of old colors).
    public func highlight(_ text: NSString, range: NSRange) -> (range: NSRange, tokens: [SyntaxToken]) {
        let lines = text.lineRange(for: range)
        var target = lines
        if lines.length > Self.longLine {
            let start = max(lines.location, range.location - 2_000)
            let end = min(NSMaxRange(lines), NSMaxRange(range) + 2_000)
            target = NSRange(location: start, length: end - start)
        }
        var state = advance(text, to: lines.location)
        var tokens: [SyntaxToken] = []
        let low = target.location, high = NSMaxRange(target)
        withCharacters(text, NSRange(location: lines.location, length: high - lines.location)) { b in
            let base = lines.location
            let emit: Emit = { kind, start, end in
                let from = max(base + start, low), to = min(base + end, high)
                if to > from { tokens.append(SyntaxToken(kind: kind, range: NSRange(location: from, length: to - from))) }
            }
            forEachLine(b) { lo, hi, _ in
                state = language.grammar.scan(b, lo, hi, state, emit, registry: registry)
            }
        }
        return (target, tokens)
    }

    /// The scanner state at `offset`, a line start, adding checkpoints past the last one.
    private func advance(_ text: NSString, to offset: Int) -> ScanState {
        var low = 0, high = checkpoints.count - 1
        while low < high { // last checkpoint at or before offset
            let mid = (low + high + 1) / 2
            if checkpoints[mid].offset <= offset { low = mid } else { high = mid - 1 }
        }
        var (position, state) = checkpoints[low]
        while position < offset {
            let probe = min(offset, position + 65_536) - 1
            let chunkEnd = min(offset, NSMaxRange(text.lineRange(for: NSRange(location: probe, length: 0))))
            let base = position
            withCharacters(text, NSRange(location: base, length: chunkEnd - base)) { b in
                forEachLine(b) { lo, hi, next in
                    state = language.grammar.scan(b, lo, hi, state, nil, registry: registry)
                    let lineStart = base + next
                    if lineStart <= offset, lineStart >= checkpoints[checkpoints.count - 1].offset + Self.checkpointSpacing {
                        checkpoints.append((lineStart, state))
                    }
                }
            }
            position = chunkEnd
        }
        return state
    }

    private func withCharacters(_ text: NSString, _ range: NSRange, _ body: (Chars) -> Void) {
        var units = [UInt16](repeating: 0, count: range.length)
        units.withUnsafeMutableBufferPointer { buffer in
            if let base = buffer.baseAddress { text.getCharacters(base, range: range) }
            body(Chars(buffer))
        }
    }
}

/// Calls `body(start, end, next)` for each line of `b`: its content without the terminator and
/// where the next line starts. Terminators match `NSString.lineRange`.
func forEachLine(_ b: Chars, _ body: (Int, Int, Int) -> Void) {
    var start = 0
    var i = 0
    let count = b.count
    while i < count {
        let c = b[i]
        if c == 10 || c == 13 || c == 0x2028 || c == 0x2029 || c == 0x85 {
            let next = c == 13 && i + 1 < count && b[i + 1] == 10 ? i + 2 : i + 1
            body(start, i, next)
            start = next
            i = next
        } else {
            i += 1
        }
    }
    if start < count { body(start, count, count) }
}
