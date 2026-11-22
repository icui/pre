import Foundation

/// What a scanner carries from the end of one line to the start of the next: an open block
/// comment or multi-line string, a Markdown fence, an HTML tag. `embed` (1 + index into
/// `SyntaxRegistry.languages`) and the `inner` fields hold the state of a language nested inside
/// (a fenced code block, a `<script>` element).
struct ScanState: Hashable, Sendable {
    var mode: UInt8 = 0
    var rule: UInt8 = 0
    var depth: UInt16 = 0
    var embed: UInt16 = 0
    var innerMode: UInt8 = 0
    var innerRule: UInt8 = 0
    var innerDepth: UInt16 = 0

    var inner: ScanState {
        get { ScanState(mode: innerMode, rule: innerRule, depth: innerDepth) }
        set { innerMode = newValue.mode; innerRule = newValue.rule; innerDepth = newValue.depth }
    }
}

typealias Chars = UnsafeBufferPointer<UInt16>
/// A token as buffer offsets: kind, start, end.
typealias Emit = (SyntaxKind, Int, Int) -> Void

enum Grammar: Sendable {
    case code(CodeRules)
    case markup
    case markdown
    case diff

    /// Scans `b[lo..<hi]`, one line without its terminator, starting in `state`.
    func scan(_ b: Chars, _ lo: Int, _ hi: Int, _ state: ScanState, _ emit: Emit?, registry: SyntaxRegistry?) -> ScanState {
        switch self {
        case let .code(rules): rules.scan(b, lo, hi, state, emit)
        case .markup: Markup.scan(b, lo, hi, state, emit, registry: registry)
        case .markdown: Markdown.scan(b, lo, hi, state, emit, registry: registry)
        case .diff: Diff.scan(b, lo, hi, emit)
        }
    }
}

// MARK: - Characters

struct ASCIISet: Sendable, Equatable {
    private var low: UInt64 = 0
    private var high: UInt64 = 0

    init(_ characters: String = "") {
        for unit in characters.utf16 where unit < 128 { insert(unit) }
    }

    mutating func insert(_ c: UInt16) {
        if c < 64 { low |= 1 << UInt64(c) } else if c < 128 { high |= 1 << UInt64(c - 64) }
    }

    @inline(__always) func contains(_ c: UInt16) -> Bool {
        c < 64 ? low & (1 << UInt64(c)) != 0 : c < 128 ? high & (1 << UInt64(c - 64)) != 0 : false
    }
}

@inline(__always) func isLetter(_ c: UInt16) -> Bool { (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c == 95 || c > 127 }
@inline(__always) func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
@inline(__always) func isWordChar(_ c: UInt16) -> Bool { isLetter(c) || isDigit(c) }
@inline(__always) func isBlank(_ c: UInt16) -> Bool { c == 32 || c == 9 }

@inline(__always) func matches(_ b: Chars, _ i: Int, _ hi: Int, _ pattern: [UInt16]) -> Bool {
    guard i + pattern.count <= hi else { return false }
    for k in 0..<pattern.count where b[i + k] != pattern[k] { return false }
    return true
}

/// Case-insensitive for ASCII letters; `pattern` is lowercase.
func matchesFolded(_ b: Chars, _ i: Int, _ hi: Int, _ pattern: [UInt16]) -> Bool {
    guard i + pattern.count <= hi else { return false }
    for k in 0..<pattern.count {
        var c = b[i + k]
        if c >= 65 && c <= 90 { c += 32 }
        if c != pattern[k] { return false }
    }
    return true
}

func word(_ b: Chars, _ i: Int, _ j: Int) -> String {
    String(decoding: Chars(rebasing: b[i..<j]), as: UTF16.self)
}

/// Digits with an optional base prefix, fraction, exponent and a letter suffix (`0x1F`,
/// `1_000`, `2.5e-3`, `10px`, `42u8`). `1..<n` keeps its range operator.
func scanNumber(_ b: Chars, _ i: Int, _ hi: Int) -> Int {
    var j = i
    if b[j] == 48, j + 1 < hi, [120, 88, 98, 66, 111, 79].contains(b[j + 1]) {
        j += 2
        while j < hi, isWordChar(b[j]) { j += 1 }
        return j
    }
    while j < hi, isDigit(b[j]) || b[j] == 95 { j += 1 }
    if j + 1 < hi, b[j] == 46, isDigit(b[j + 1]) {
        j += 1
        while j < hi, isDigit(b[j]) || b[j] == 95 { j += 1 }
    }
    if j < hi, b[j] == 101 || b[j] == 69 {
        if j + 1 < hi, isDigit(b[j + 1]) { j += 1 }
        else if j + 2 < hi, b[j + 1] == 43 || b[j + 1] == 45, isDigit(b[j + 2]) { j += 2 }
    }
    while j < hi, isWordChar(b[j]) { j += 1 }
    return j
}

extension String {
    var units: [UInt16] { Array(utf16) }
}

// MARK: - Code

struct BlockRule: Sendable, Equatable {
    let open: [UInt16]
    let close: [UInt16]
    var nests = false
    /// Only as the first thing on a line (Ruby's `=begin`).
    var lineStart = false
}

struct StringRule: Sendable, Equatable {
    let open: [UInt16]
    /// Empty: the string runs to the end of the line (Zig's `\\`).
    let close: [UInt16]
    var escape: UInt16? = 92
    var multiline = false
    /// A character literal: one character or one escape, or it isn't a string at all (Rust's
    /// `'a'` versus the lifetime `'a`).
    var charLiteral = false
    /// Not right after a value, where the quote is an operator (Julia's `A'`).
    var notAfterValue = false
}

/// Rules for the common lexical shape of programming and configuration languages: comments,
/// strings, numbers, words, and a few switches for language families.
struct CodeRules: Sendable, Equatable {
    var lineComments: [[UInt16]] = []
    /// `#` starts a comment only at the start of a line or after a space (shell, YAML).
    var commentAfterSpace = false
    var blocks: [BlockRule] = []
    var strings: [StringRule] = []
    /// Word → kind (keywords, constants, built-ins); lowercase keys when `caseInsensitive`.
    var words: [String: SyntaxKind] = [:]
    var caseInsensitive = false
    /// A word starting with a capital and containing a lowercase letter is a type (`String`,
    /// not `MAX_SIZE`).
    var capitalizedTypes = false
    /// ASCII characters that give the following word a kind (`@objc`, `#if`, `$HOME`, `:atom`).
    var prefixes = [SyntaxKind?](repeating: nil, count: 128)
    /// Extra characters inside words (`-` in CSS, `?` in Ruby) and at their start (`$` in JS).
    var wordChars = ASCIISet()
    var wordStarts = ASCIISet()
    /// `name!` is a macro (Rust).
    var bangMacros = false
    /// The first word of a line followed by `:` or `=` is a key (YAML, TOML, INI, Makefile).
    var keys = false
    /// A line starting with `[` is a section header (TOML, INI).
    var sections = false

    private var starters = ASCIISet()
    private var hasNonASCIIStarter = false

    mutating func prepare() {
        strings.sort { $0.open.count > $1.open.count }
        for pattern in lineComments { insertStarter(pattern[0]) }
        for rule in blocks { insertStarter(rule.open[0]) }
        for rule in strings { insertStarter(rule.open[0]) }
        if caseInsensitive {
            var folded: [String: SyntaxKind] = [:]
            for key in words.keys.sorted() {
                let lower = key.lowercased()
                if folded[lower] == nil { folded[lower] = words[key] }
            }
            words = folded
        }
    }

    private mutating func insertStarter(_ c: UInt16) {
        if c < 128 { starters.insert(c) } else { hasNonASCIIStarter = true }
    }

    @inline(__always) private func isWordStart(_ c: UInt16) -> Bool { isLetter(c) || wordStarts.contains(c) }
    @inline(__always) private func isInWord(_ c: UInt16) -> Bool { isWordChar(c) || wordChars.contains(c) }

    func scan(_ b: Chars, _ lo: Int, _ hi: Int, _ state: ScanState, _ emit: Emit?) -> ScanState {
        var i = lo
        switch state.mode {
        case 1:
            let rule = blocks[Int(state.rule)]
            let (end, depth) = scanBlock(rule, b, i, hi, depth: state.depth)
            emit?(.comment, i, end)
            if depth > 0 { return ScanState(mode: 1, rule: state.rule, depth: depth) }
            i = end
        case 2:
            let (end, closed) = scanString(strings[Int(state.rule)], b, i, hi)
            emit?(.string, i, end)
            if !closed { return state }
            i = end
        default: break
        }

        var first = true
        line: while i < hi {
            let c = b[i]
            if isBlank(c) { i += 1; continue }
            let atStart = first
            first = false
            let prev: UInt16 = i > lo ? b[i - 1] : 10

            if starters.contains(c) || (hasNonASCIIStarter && c >= 128) {
                for (n, rule) in blocks.enumerated() where (!rule.lineStart || atStart) && matches(b, i, hi, rule.open) {
                    let (end, depth) = scanBlock(rule, b, i + rule.open.count, hi, depth: 1)
                    emit?(.comment, i, end)
                    if depth > 0 { return ScanState(mode: 1, rule: UInt8(n), depth: depth) }
                    i = end
                    continue line
                }
                for pattern in lineComments where matches(b, i, hi, pattern) {
                    if commentAfterSpace && !(i == lo || isBlank(prev)) { continue }
                    emit?(.comment, i, hi)
                    return ScanState()
                }
                for (n, rule) in strings.enumerated() where matches(b, i, hi, rule.open) {
                    if i > lo && isInWord(rule.open[0]) && isInWord(prev) { continue }
                    if rule.notAfterValue && i > lo && (isInWord(prev) || prev == 41 || prev == 93 || prev == 46) { continue }
                    let start = i + rule.open.count
                    if rule.charLiteral {
                        guard start < hi else { continue }
                        let length = b[start] == rule.escape ? 12 : b[start] >= 0xD800 && b[start] < 0xDC00 ? 2 : 1
                        let (end, closed) = scanString(rule, b, start, min(hi, start + length + rule.close.count))
                        guard closed else { continue }
                        emit?(.string, i, end)
                        i = end
                        continue line
                    }
                    let (end, closed) = scanString(rule, b, start, hi)
                    emit?(.string, i, end)
                    if !closed { return rule.multiline ? ScanState(mode: 2, rule: UInt8(n)) : ScanState() }
                    i = end
                    continue line
                }
            }

            if sections && atStart && c == 91 {
                var j = i + 1
                while j < hi, b[j] != 93 { j += 1 }
                j = min(hi, j + 1)
                emit?(.section, i, j)
                i = j
                continue
            }
            if keys && atStart && c == 45 && i + 1 < hi && isBlank(b[i + 1]) { // YAML "- key: value"
                first = true
                i += 1
                continue
            }
            if c < 128, let prefixKind = prefixes[Int(c)], i + 1 < hi, isWordStart(b[i + 1]),
               c == 92 || !(i > lo && (isInWord(prev) || prev == c)) {
                var j = i + 2
                while j < hi, isInWord(b[j]) { j += 1 }
                emit?(prefixKind, i, j)
                i = j
                continue
            }
            if (isDigit(c) || (c == 46 && i + 1 < hi && isDigit(b[i + 1]))) && !(i > lo && isInWord(prev)) {
                let end = scanNumber(b, i, hi)
                emit?(.number, i, end)
                i = end
                continue
            }
            if isWordStart(c) {
                var j = i + 1
                while j < hi, isInWord(b[j]) { j += 1 }
                if let emit, let (kind, end) = classify(b, i, j, hi, atStart: atStart) {
                    emit(kind, i, end)
                    i = end
                    continue
                }
                i = j
                continue
            }
            i += 1
        }
        return ScanState()
    }

    private func classify(_ b: Chars, _ i: Int, _ j: Int, _ hi: Int, atStart: Bool) -> (SyntaxKind, Int)? {
        if keys && atStart {
            var k = j
            while k < hi, isBlank(b[k]) { k += 1 }
            if k < hi, b[k] == 61 || (b[k] == 58 && !(k + 1 < hi && b[k + 1] == 58)) { return (.key, j) }
        }
        let text = word(b, i, j)
        let key = caseInsensitive ? text.lowercased() : text
        if let kind = words[key] { return (kind, j) }
        if bangMacros, j < hi, b[j] == 33, !(j + 1 < hi && b[j + 1] == 61) { return (.macro, j + 1) }
        if capitalizedTypes, b[i] >= 65, b[i] <= 90, (i + 1..<j).contains(where: { b[$0] >= 97 && b[$0] <= 122 }) {
            return (.type, j)
        }
        return nil
    }

    /// Returns the end and the depth still open (0 when the comment closed).
    private func scanBlock(_ rule: BlockRule, _ b: Chars, _ start: Int, _ hi: Int, depth: UInt16) -> (Int, UInt16) {
        var j = start
        var depth = depth
        while j < hi {
            if matches(b, j, hi, rule.close) {
                j += rule.close.count
                depth -= 1
                if depth == 0 { return (j, 0) }
            } else if rule.nests && matches(b, j, hi, rule.open) {
                j += rule.open.count
                depth += 1
            } else {
                j += 1
            }
        }
        return (hi, depth)
    }

    /// Returns the end and whether the string closed.
    private func scanString(_ rule: StringRule, _ b: Chars, _ start: Int, _ hi: Int) -> (Int, Bool) {
        if rule.close.isEmpty { return (hi, true) }
        var j = start
        while j < hi {
            if let escape = rule.escape, b[j] == escape {
                j += 2
            } else if matches(b, j, hi, rule.close) {
                return (j + rule.close.count, true)
            } else {
                j += 1
            }
        }
        return (hi, false)
    }
}

// MARK: - Markup (HTML, XML)

/// Modes: 0 text, 1 comment, 2 CDATA, 3 inside a tag (`rule` 1 or 2 when it opens `<script>` or
/// `<style>`), 4 and 5 a quoted attribute value inside a tag, 6 script or style content.
enum Markup {
    private static let commentOpen = "<!--".units, commentClose = "-->".units
    private static let cdataOpen = "<![CDATA[".units, cdataClose = "]]>".units
    private static let scriptEnd = "</script".units, styleEnd = "</style".units

    static func scan(_ b: Chars, _ lo: Int, _ hi: Int, _ state: ScanState, _ emit: Emit?, registry: SyntaxRegistry?) -> ScanState {
        var st = state
        var i = lo
        while i < hi {
            switch st.mode {
            case 1, 2:
                let close = st.mode == 1 ? commentClose : cdataClose
                var j = i
                while j < hi, !matches(b, j, hi, close) { j += 1 }
                let end = min(hi, j + close.count)
                emit?(st.mode == 1 ? .comment : .string, i, end)
                if j >= hi { return st }
                st = ScanState()
                i = end
            case 3:
                let c = b[i]
                if isBlank(c) { i += 1; continue }
                if c == 62 || (c == 47 || c == 63) && i + 1 < hi && b[i + 1] == 62 {
                    let end = c == 62 ? i + 1 : i + 2
                    emit?(.markupTag, i, end)
                    i = end
                    let raw = st.rule
                    st = ScanState()
                    if raw != 0 && c == 62 {
                        st.mode = 6
                        st.rule = raw
                        if let index = registry?.index(named: raw == 1 ? "javascript" : "css"), index + 1 <= Int(UInt16.max) {
                            st.embed = UInt16(index + 1)
                        }
                    }
                } else if c == 34 || c == 39 {
                    st.mode = c == 34 ? 4 : 5
                    let (end, closed) = quoted(b, i + 1, hi, quote: c)
                    emit?(.string, i, end)
                    if !closed { return st }
                    st.mode = 3
                    i = end
                } else if isLetter(c) || c == 64 || c == 58 || c == 35 {
                    var j = i + 1
                    while j < hi, isWordChar(b[j]) || b[j] == 45 || b[j] == 58 || b[j] == 46 { j += 1 }
                    emit?(.markupAttribute, i, j)
                    i = j
                } else {
                    i += 1
                }
            case 4, 5:
                let (end, closed) = quoted(b, i, hi, quote: st.mode == 4 ? 34 : 39)
                emit?(.string, i, end)
                if !closed { return st }
                st.mode = 3
                i = end
            case 6:
                let close = st.rule == 1 ? scriptEnd : styleEnd
                var j = i
                while j < hi, !matchesFolded(b, j, hi, close) { j += 1 }
                if st.embed > 0, let registry, Int(st.embed) - 1 < registry.languages.count {
                    st.inner = registry.languages[Int(st.embed) - 1].grammar.scan(b, i, j, st.inner, emit, registry: nil)
                }
                if j >= hi { return st }
                st = ScanState()
                i = j
            default:
                let c = b[i]
                if c == 60 {
                    if matches(b, i, hi, commentOpen) { st.mode = 1; i += 4; emit?(.comment, i - 4, i); continue }
                    if matches(b, i, hi, cdataOpen) { st.mode = 2; i += 9; emit?(.string, i - 9, i); continue }
                    var j = i + 1
                    if j < hi, b[j] == 47 || b[j] == 33 || b[j] == 63 { j += 1 }
                    if j < hi, isLetter(b[j]) {
                        let nameStart = j
                        while j < hi, isWordChar(b[j]) || b[j] == 45 || b[j] == 58 || b[j] == 46 { j += 1 }
                        emit?(.markupTag, i, j)
                        st = ScanState(mode: 3)
                        if b[i + 1] != 47 {
                            let name = word(b, nameStart, j).lowercased()
                            st.rule = name == "script" ? 1 : name == "style" ? 2 : 0
                        }
                        i = j
                        continue
                    }
                } else if c == 38, i + 1 < hi, isLetter(b[i + 1]) || b[i + 1] == 35 {
                    var j = i + 1
                    while j < hi, j - i < 32, isWordChar(b[j]) || b[j] == 35 { j += 1 }
                    if j < hi, b[j] == 59 { emit?(.markupEntity, i, j + 1); i = j + 1; continue }
                }
                i += 1
            }
        }
        return st
    }

    private static func quoted(_ b: Chars, _ start: Int, _ hi: Int, quote: UInt16) -> (Int, Bool) {
        var j = start
        while j < hi {
            if b[j] == quote { return (j + 1, true) }
            j += 1
        }
        return (hi, false)
    }
}

// MARK: - Markdown

/// Modes: 0 text, 1 fenced code (`rule` 0 backticks / 1 tildes, `depth` fence length,
/// `embed` the fence's language), 2 HTML comment.
enum Markdown {
    private static let commentClose = "-->".units

    static func scan(_ b: Chars, _ lo: Int, _ hi: Int, _ state: ScanState, _ emit: Emit?, registry: SyntaxRegistry?) -> ScanState {
        var st = state
        var start = lo
        var indent = 0
        while start < hi, b[start] == 32, indent < 4 { start += 1; indent += 1 }

        if st.mode == 1 {
            let fence: UInt16 = st.rule == 0 ? 96 : 126
            var j = start
            while j < hi, b[j] == fence { j += 1 }
            var k = j
            while k < hi, isBlank(b[k]) { k += 1 }
            if indent < 4, j - start >= Int(st.depth), k == hi {
                emit?(.markupMarker, start, j)
                return ScanState()
            }
            if st.embed > 0, let registry, Int(st.embed) - 1 < registry.languages.count {
                st.inner = registry.languages[Int(st.embed) - 1].grammar.scan(b, lo, hi, st.inner, emit, registry: nil)
            } else {
                emit?(.markupCode, lo, hi)
            }
            return st
        }
        if st.mode == 2 {
            var j = lo
            while j < hi, !matches(b, j, hi, commentClose) { j += 1 }
            let end = min(hi, j + 3)
            emit?(.comment, lo, end)
            if j >= hi { return st }
            return inline(b, end, hi, emit)
        }
        guard start < hi, indent < 4 else { return ScanState() }

        let c = b[start]
        if c == 96 || c == 126 {
            var j = start
            while j < hi, b[j] == c { j += 1 }
            if j - start >= 3, c == 126 || !(j..<hi).contains(where: { b[$0] == 96 }) {
                emit?(.markupMarker, start, hi)
                var fenced = ScanState(mode: 1, rule: c == 96 ? 0 : 1, depth: UInt16(j - start))
                while j < hi, isBlank(b[j]) { j += 1 }
                var k = j
                while k < hi, !isBlank(b[k]), b[k] != 123 { k += 1 }
                if k > j, let index = registry?.index(named: word(b, j, k)), index + 1 <= Int(UInt16.max) {
                    fenced.embed = UInt16(index + 1)
                }
                return fenced
            }
        }
        if c == 35 {
            var j = start
            while j < hi, b[j] == 35 { j += 1 }
            if j - start <= 6, j == hi || isBlank(b[j]) { emit?(.markupHeading, start, hi); return ScanState() }
        }
        if c == 45 || c == 42 || c == 95 || c == 61 {
            if (start..<hi).allSatisfy({ b[$0] == c || isBlank(b[$0]) }),
               (start..<hi).count(where: { b[$0] == c }) >= (c == 61 ? 1 : 3) {
                emit?(.markupMarker, start, hi)
                return ScanState()
            }
        }
        var i = start
        while i < hi, b[i] == 62 { // block quotes, possibly nested
            emit?(.markupMarker, i, i + 1)
            i += 1
            while i < hi, isBlank(b[i]) { i += 1 }
        }
        if i < hi, b[i] == 45 || b[i] == 42 || b[i] == 43, i + 1 < hi, isBlank(b[i + 1]) {
            emit?(.markupMarker, i, i + 1)
            i += 2
        } else {
            var j = i
            while j < hi, j - i < 9, isDigit(b[j]) { j += 1 }
            if j > i, j + 1 < hi, b[j] == 46 || b[j] == 41, isBlank(b[j + 1]) {
                emit?(.markupMarker, i, j + 1)
                i = j + 2
            }
        }
        return inline(b, i, hi, emit)
    }

    /// Code spans, links, autolinks and HTML comments within a line.
    private static func inline(_ b: Chars, _ from: Int, _ hi: Int, _ emit: Emit?) -> ScanState {
        var i = from
        while i < hi {
            let c = b[i]
            if c == 92 { i += 2; continue }
            if c == 96 {
                var j = i
                while j < hi, b[j] == 96 { j += 1 }
                let run = j - i
                var k = j
                var next = j // an unmatched run is literal text
                while k < hi {
                    guard b[k] == 96 else { k += 1; continue }
                    var m = k
                    while m < hi, b[m] == 96 { m += 1 }
                    if m - k == run { emit?(.markupCode, i, m); next = m; break }
                    k = m
                }
                i = next
                continue
            }
            if c == 93, i + 1 < hi, b[i + 1] == 40, let close = (i + 2..<hi).first(where: { b[$0] == 41 }) {
                emit?(.markupLink, i + 1, close + 1)
                i = close + 1
                continue
            }
            if c == 60 {
                if matches(b, i, hi, "<!--".units) {
                    var j = i + 4
                    while j < hi, !matches(b, j, hi, commentClose) { j += 1 }
                    let end = min(hi, j + 3)
                    emit?(.comment, i, end)
                    if j >= hi { return ScanState(mode: 2) }
                    i = end
                    continue
                }
                if matchesFolded(b, i + 1, hi, "http".units) || matchesFolded(b, i + 1, hi, "mailto:".units),
                   let close = (i + 1..<hi).first(where: { b[$0] == 62 || isBlank(b[$0]) }), b[close] == 62 {
                    emit?(.markupLink, i, close + 1)
                    i = close + 1
                    continue
                }
            }
            i += 1
        }
        return ScanState()
    }
}

// MARK: - Diff

enum Diff {
    static func scan(_ b: Chars, _ lo: Int, _ hi: Int, _ emit: Emit?) -> ScanState {
        guard lo < hi, let emit else { return ScanState() }
        switch b[lo] {
        case 43: emit(matches(b, lo, hi, "+++".units) ? .diffHeader : .diffInserted, lo, hi)
        case 45: emit(matches(b, lo, hi, "---".units) ? .diffHeader : .diffDeleted, lo, hi)
        case 64 where matches(b, lo, hi, "@@".units): emit(.diffRange, lo, hi)
        case 100 where matches(b, lo, hi, "diff ".units): emit(.diffHeader, lo, hi)
        case 105 where matches(b, lo, hi, "index ".units): emit(.comment, lo, hi)
        default: break
        }
        return ScanState()
    }
}
