import Foundation

/// How a piece of converted LaTeX looks. The app maps it to fonts and baseline offsets.
public struct MathStyle: Hashable, Codable, Sendable {
    public var italic = false
    public var bold = false
    /// LaTeX the converter couldn't turn into text, shown as source.
    public var raw = false
    /// Superscript and subscript nesting, outermost first.
    public var scripts: [MathScript] = []

    public init(italic: Bool = false, bold: Bool = false, raw: Bool = false, scripts: [MathScript] = []) {
        self.italic = italic
        self.bold = bold
        self.raw = raw
        self.scripts = scripts
    }
}

public enum MathScript: String, Codable, Hashable, Sendable {
    case superscript, `subscript`
}

/// Marks the converted math inside a chat reply's attributed text.
public enum MathStyleAttribute: AttributedStringKey {
    public typealias Value = MathStyle
    public static let name = "PreMathStyle"
}

public struct MathRun: Equatable, Sendable {
    public var text: String
    public var style: MathStyle

    public init(_ text: String, _ style: MathStyle = MathStyle()) {
        self.text = text
        self.style = style
    }
}

/// Turns the LaTeX math agents write in chat replies into styled Unicode text: symbols, Greek
/// letters, italic variables, superscripts and subscripts, and flat fractions and roots. LaTeX it
/// can't express as text (environments such as matrices, unbalanced braces) comes back raw.
public enum ChatMath {
    public static func runs(_ latex: String) -> [MathRun] {
        let source = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.contains("\\begin"), braceBalanced(source) else {
            return [MathRun(source, MathStyle(raw: true))]
        }
        var parser = MathParser(source, style: MathStyle())
        parser.parse()
        return trimmed(parser.runs)
    }

    public static func plainText(_ latex: String) -> String {
        runs(latex).map(\.text).joined()
    }

    public static func attributed(_ latex: String) -> AttributedString {
        var result = AttributedString()
        for run in runs(latex) {
            var piece = AttributedString(run.text)
            piece[MathStyleAttribute.self] = run.style
            result.append(piece)
        }
        return result
    }

    private static func braceBalanced(_ text: String) -> Bool {
        var depth = 0
        var escaped = false
        for character in text {
            if escaped { escaped = false; continue }
            switch character {
            case "\\": escaped = true
            case "{": depth += 1
            case "}": depth -= 1; if depth < 0 { return false }
            default: break
            }
        }
        return depth == 0
    }

    private static func trimmed(_ runs: [MathRun]) -> [MathRun] {
        var runs = runs
        while let last = runs.last, last.text.last?.isWhitespace == true {
            let text = String(last.text.drop(whileFromEnd: \.isWhitespace))
            if text.isEmpty { runs.removeLast() } else { runs[runs.count - 1].text = text }
        }
        return runs
    }
}

// MARK: - Finding math in a reply

/// Math found in prose, replaced by placeholders that Markdown parsing leaves alone.
struct MathPlaceholders {
    private(set) var expressions: [String] = []
    private static let marker: Character = "\u{E000}"
    private static let indexBase: UInt32 = 0xE100

    /// Replaces `\(…\)`, `\[…\]`, `$$…$$` and `$…$` outside code spans. A `$` pair counts only
    /// when the opening `$` is followed by a non-space, the closing `$` follows a non-space and
    /// no digit comes after it, so "$5 and $10" stays text (Pandoc's rule).
    mutating func extract(from text: String) -> String {
        let chars = Array(text)
        var output = ""
        var index = 0
        func closing(_ delimiter: String, from start: Int, escapes: Bool = true) -> Int? {
            let pattern = Array(delimiter)
            var i = start
            while i + pattern.count <= chars.count {
                if escapes, chars[i] == "\\", delimiter.first != "\\" { i += 2; continue }
                if Array(chars[i..<i + pattern.count]) == pattern { return i }
                i += 1
            }
            return nil
        }
        while index < chars.count {
            let c = chars[index]
            let next = index + 1 < chars.count ? chars[index + 1] : nil
            if c == "`" {
                var run = 0
                while index + run < chars.count, chars[index + run] == "`" { run += 1 }
                let fence = String(repeating: "`", count: run)
                if let end = closing(fence, from: index + run, escapes: false) {
                    output += String(chars[index..<end + run])
                    index = end + run
                } else {
                    output += fence
                    index += run
                }
                continue
            }
            if c == "\\", next == "(" || next == "[" {
                let close = next == "(" ? "\\)" : "\\]"
                if let end = closing(close, from: index + 2), end > index + 2 {
                    output += placeholder(String(chars[index + 2..<end]))
                    index = end + 2
                    continue
                }
            }
            if c == "\\", next != nil {
                output += String(chars[index...index + 1])
                index += 2
                continue
            }
            if c == "$", next == "$" {
                if let end = closing("$$", from: index + 2), end > index + 2 {
                    output += placeholder(String(chars[index + 2..<end]))
                    index = end + 2
                    continue
                }
            } else if c == "$", let next, !next.isWhitespace, let end = inlineDollarEnd(chars, from: index + 1) {
                output += placeholder(String(chars[index + 1..<end]))
                index = end + 1
                continue
            }
            output.append(c)
            index += 1
        }
        return output
    }

    private func inlineDollarEnd(_ chars: [Character], from start: Int) -> Int? {
        var i = start
        while i < chars.count {
            switch chars[i] {
            case "\\": i += 2; continue
            case "\n" where i + 1 < chars.count && chars[i + 1] == "\n": return nil
            case "$":
                let before = chars[i - 1]
                let after = i + 1 < chars.count ? chars[i + 1] : nil
                // A "$" that can't close (as in "$5 per item, … $5n$") stops the search, so
                // the caller can try it as the opener of the next span instead.
                return i > start && !before.isWhitespace && !(after?.isNumber ?? false) ? i : nil
            default: break
            }
            i += 1
        }
        return nil
    }

    private mutating func placeholder(_ latex: String) -> String {
        expressions.append(latex)
        let scalar = Unicode.Scalar(Self.indexBase + UInt32(expressions.count - 1))!
        return String(Self.marker) + String(Character(scalar))
    }

    /// Puts converted math back where the placeholders ended up, keeping the surrounding
    /// attributes (a bold sentence keeps its math bold).
    func restore(in text: AttributedString) -> AttributedString {
        guard !expressions.isEmpty else { return text }
        var result = text
        while let start = result.characters.firstIndex(of: Self.marker) {
            let indexPosition = result.characters.index(after: start)
            guard indexPosition < result.endIndex,
                  let scalar = result.characters[indexPosition].unicodeScalars.first,
                  scalar.value >= Self.indexBase,
                  Int(scalar.value - Self.indexBase) < expressions.count
            else {
                result.removeSubrange(start..<result.characters.index(after: start))
                continue
            }
            let range = start..<result.characters.index(after: indexPosition)
            var math = ChatMath.attributed(expressions[Int(scalar.value - Self.indexBase)])
            math.mergeAttributes(result[range].runs.first?.attributes ?? AttributeContainer(), mergePolicy: .keepCurrent)
            result.replaceSubrange(range, with: math)
        }
        return result
    }
}

private extension Substring {
    func drop(whileFromEnd predicate: (Character) -> Bool) -> Substring {
        var end = endIndex
        while end > startIndex, predicate(self[index(before: end)]) { end = index(before: end) }
        return self[startIndex..<end]
    }
}

private extension String {
    func drop(whileFromEnd predicate: (Character) -> Bool) -> Substring {
        self[...].drop(whileFromEnd: predicate)
    }
}

// MARK: - Converting

private enum AtomClass { case start, ord, op, bin, rel, open, close, punct }

private struct MathParser {
    let chars: [Character]
    var index = 0
    var runs: [MathRun] = []
    var style: MathStyle
    var upright = false
    var last = AtomClass.start

    init(_ text: String, style: MathStyle, upright: Bool = false) {
        chars = Array(text)
        self.style = style
        self.upright = upright
    }

    private var compact: Bool { !style.scripts.isEmpty }

    static func render(_ text: String, style: MathStyle, upright: Bool = false) -> [MathRun] {
        var parser = MathParser(text, style: style, upright: upright)
        parser.parse()
        return parser.runs
    }

    mutating func parse() {
        while index < chars.count {
            let c = chars[index]
            index += 1
            switch c {
            case " ", "\n", "\t", "~", "&":
                continue
            case "{":
                let group = readGroupBody()
                append(Self.render(group, style: style, upright: upright), as: .ord)
            case "}":
                continue
            case "^", "_":
                var scripted = style
                scripted.scripts.append(c == "^" ? .superscript : .subscript)
                append(Self.render(readArgument(), style: scripted, upright: upright), as: nil)
            case "\\":
                command()
            case "'":
                emit("′", .ord)
            case "-":
                emit("−", .bin)
            case "+":
                emit("+", .bin)
            case "*":
                emit("∗", .bin)
            case "=", "<", ">":
                emit(String(c), .rel)
            case ":":
                emit(":", .rel)
            case ",", ";":
                emit(String(c), .punct)
            case "(", "[":
                emit(String(c), .open)
            case ")", "]":
                emit(String(c), .close)
            default:
                emit(String(c), .ord, italic: c.isLetter && c.isASCII && !upright)
            }
        }
    }

    // MARK: Output

    mutating func emit(_ text: String, _ kind: AtomClass, italic: Bool = false, bold: Bool = false) {
        var piece = text
        var kind = kind
        if !compact {
            switch kind {
            case .rel:
                piece = (last == .start || last == .open ? "" : " ") + text + " "
            case .bin where last == .ord || last == .close:
                piece = " " + text + " "
            case .bin:
                kind = .open // a sign, like "−1"
            case .punct:
                piece = text + " "
            case .ord where last == .op, .op where last == .ord || last == .close:
                piece = " " + text
            default:
                break
            }
        }
        var runStyle = style
        runStyle.italic = italic
        runStyle.bold = style.bold || bold
        add(MathRun(piece, runStyle))
        last = kind
    }

    /// Appends already-rendered runs; `kind` nil keeps the current atom class (scripts).
    mutating func append(_ rendered: [MathRun], as kind: AtomClass?) {
        guard !rendered.isEmpty else { return }
        let spaced = kind == .ord ? last == .op : kind == .op && (last == .ord || last == .close)
        if !compact, spaced, var first = rendered.first {
            first.text = " " + first.text
            add(first)
            rendered.dropFirst().forEach { add($0) }
        } else {
            rendered.forEach { add($0) }
        }
        if let kind { last = kind }
    }

    mutating func add(_ run: MathRun) {
        guard !run.text.isEmpty else { return }
        if let lastRun = runs.last, lastRun.style == run.style {
            runs[runs.count - 1].text += run.text
        } else {
            runs.append(run)
        }
    }

    // MARK: Reading

    mutating func skipSpaces() {
        while index < chars.count, chars[index].isWhitespace { index += 1 }
    }

    /// The text up to the `}` that closes a group whose `{` was just read.
    mutating func readGroupBody() -> String {
        var depth = 1
        var body = ""
        while index < chars.count {
            let c = chars[index]
            index += 1
            if c == "\\", index < chars.count {
                body.append(c)
                body.append(chars[index])
                index += 1
                continue
            }
            if c == "{" { depth += 1 }
            if c == "}" { depth -= 1; if depth == 0 { break } }
            body.append(c)
        }
        return body
    }

    /// A `{group}`, a `\command` or a single character.
    mutating func readArgument() -> String {
        skipSpaces()
        guard index < chars.count else { return "" }
        let c = chars[index]
        index += 1
        if c == "{" { return readGroupBody() }
        if c == "\\" { return "\\" + readCommandName() }
        return String(c)
    }

    mutating func readOptional() -> String? {
        skipSpaces()
        guard index < chars.count, chars[index] == "[" else { return nil }
        index += 1
        var body = ""
        while index < chars.count, chars[index] != "]" { body.append(chars[index]); index += 1 }
        index += 1
        return body
    }

    mutating func readCommandName() -> String {
        guard index < chars.count else { return "" }
        if !chars[index].isLetter {
            index += 1
            return String(chars[index - 1])
        }
        var name = ""
        while index < chars.count, chars[index].isLetter { name.append(chars[index]); index += 1 }
        return name
    }

    func renderedArgument(_ latex: String, upright: Bool? = nil) -> [MathRun] {
        Self.render(latex, style: style, upright: upright ?? self.upright)
    }

    // MARK: Commands

    mutating func command() {
        let name = readCommandName()
        if let symbol = ChatMathSymbols.symbols[name] {
            emit(symbol.text, symbol.kind)
            return
        }
        if ChatMathSymbols.functions.contains(name) {
            emit(name, .op)
            return
        }
        switch name {
        case "frac", "dfrac", "tfrac", "cfrac":
            let numerator = renderedArgument(readArgument())
            let denominator = renderedArgument(readArgument())
            var runs = Self.wrapped(numerator)
            var slash = style
            slash.italic = false
            runs.append(MathRun("/", slash))
            runs += Self.wrapped(denominator)
            append(runs, as: .ord)
        case "sqrt":
            let degree = readOptional()
            let radicand = renderedArgument(readArgument())
            var runs: [MathRun] = []
            if let degree {
                var raised = style
                raised.scripts.append(.superscript)
                runs += Self.render(degree, style: raised)
            }
            runs.append(MathRun("√", style))
            runs += Self.wrapped(radicand)
            append(runs, as: .ord)
        case "binom", "dbinom", "tbinom":
            let n = renderedArgument(readArgument())
            let k = renderedArgument(readArgument())
            append([MathRun("C(", style)] + n + [MathRun(", ", style)] + k + [MathRun(")", style)], as: .ord)
        case "text", "textrm", "textnormal", "mbox", "textup", "textsf", "texttt":
            append([MathRun(Self.unescapedText(readArgument()), style)], as: .ord)
        case "textit", "emph":
            var italic = style
            italic.italic = true
            append([MathRun(Self.unescapedText(readArgument()), italic)], as: .ord)
        case "textbf":
            var bold = style
            bold.bold = true
            append([MathRun(Self.unescapedText(readArgument()), bold)], as: .ord)
        case "mathrm", "mathsf", "mathtt", "mathup", "rm":
            append(renderedArgument(readArgument(), upright: true), as: .ord)
        case "operatorname":
            if index < chars.count, chars[index] == "*" { index += 1 }
            append(renderedArgument(readArgument(), upright: true), as: .op)
        case "mathit":
            append(renderedArgument(readArgument(), upright: false), as: .ord)
        case "mathbf", "boldsymbol", "bm", "pmb":
            var bold = style
            bold.bold = true
            append(Self.render(readArgument(), style: bold, upright: name == "mathbf"), as: .ord)
        case "mathbb", "mathcal", "mathscr", "mathfrak", "Bbb":
            let map = name == "mathfrak" ? ChatMathSymbols.fraktur
                : name == "mathbb" || name == "Bbb" ? ChatMathSymbols.doubleStruck : ChatMathSymbols.script
            let text = readArgument().filter { !$0.isWhitespace }.map { map[$0] ?? String($0) }.joined()
            emit(text, .ord)
        case "hat", "widehat", "bar", "overline", "tilde", "widetilde", "vec", "overrightarrow", "dot",
             "ddot", "underline", "check", "breve", "acute", "grave":
            append(Self.accented(renderedArgument(readArgument()), accent: name), as: .ord)
        case "not":
            skipSpaces()
            let negated = readArgument()
            switch negated {
            case "=": emit("≠", .rel)
            case "\\in": emit("∉", .rel)
            case "<": emit("≮", .rel)
            case ">": emit("≯", .rel)
            default:
                let base = negated.hasPrefix("\\") ? ChatMathSymbols.symbols[String(negated.dropFirst())]?.text ?? negated
                    : negated
                emit(base + "\u{0338}", .rel)
            }
        case "left", "right", "middle", "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr",
             "biggl", "biggr", "Biggl", "Biggr":
            skipSpaces()
            if index < chars.count, chars[index] == "." { index += 1 }
        case "pmod":
            let argument = renderedArgument(readArgument())
            append([MathRun(" (mod ", style)] + argument + [MathRun(")", style)], as: .close)
        case "bmod", "mod":
            emit("mod", .bin)
        case "displaystyle", "textstyle", "scriptstyle", "limits", "nolimits", "nonumber", "notag", "mathstrut",
             "strut", "!":
            break
        case "label", "tag", "phantom", "hphantom", "vphantom", "color", "textcolor":
            _ = readArgument()
            if name == "textcolor" { append(renderedArgument(readArgument()), as: .ord) }
        case "hspace", "quad":
            if name == "hspace" { _ = readArgument() }
            add(MathRun("\u{2003}", style))
        case "qquad":
            add(MathRun("\u{2003}\u{2003}", style))
        case ",", ":", ";", ">", " ", "\\":
            add(MathRun(name == "," ? "\u{2009}" : " ", style))
        default:
            var raw = style
            raw.raw = true
            add(MathRun("\\" + name, raw))
            last = .ord
        }
    }

    static func wrapped(_ runs: [MathRun]) -> [MathRun] {
        let text = runs.map(\.text).joined()
        // One term needs no parentheses: "2", "x", "√π", "2n", "(a + b)".
        let simple = enclosedInParentheses(text)
            || !text.contains { $0.isWhitespace || "+−/=<>,".contains($0) }
        guard !simple, let style = runs.first?.style else { return runs }
        var paren = style
        paren.italic = false
        return [MathRun("(", paren)] + runs + [MathRun(")", paren)]
    }

    /// True when the first "(" closes at the last character: "(a + b)" but not "(a) + (b)".
    static func enclosedInParentheses(_ text: String) -> Bool {
        guard text.hasPrefix("("), text.hasSuffix(")") else { return false }
        var depth = 0
        for (offset, character) in text.enumerated() {
            if character == "(" { depth += 1 }
            if character == ")" { depth -= 1 }
            if depth == 0 { return offset == text.count - 1 }
        }
        return false
    }

    static func accented(_ runs: [MathRun], accent: String) -> [MathRun] {
        let mark: String
        switch accent {
        case "hat", "widehat": mark = "\u{0302}"
        case "bar", "overline": mark = "\u{0305}"
        case "tilde", "widetilde": mark = "\u{0303}"
        case "vec", "overrightarrow": mark = "\u{20D7}"
        case "dot": mark = "\u{0307}"
        case "ddot": mark = "\u{0308}"
        case "underline": mark = "\u{0332}"
        case "check": mark = "\u{030C}"
        case "breve": mark = "\u{0306}"
        case "acute": mark = "\u{0301}"
        default: mark = "\u{0300}"
        }
        let everyCharacter = accent == "overline" || accent == "underline"
        var runs = runs
        if everyCharacter {
            for i in runs.indices {
                runs[i].text = runs[i].text.map { $0.isWhitespace ? String($0) : String($0) + mark }.joined()
            }
        } else if let lastIndex = runs.lastIndex(where: { !$0.text.isEmpty }) {
            runs[lastIndex].text += mark
        }
        return runs
    }

    static func unescapedText(_ text: String) -> String {
        var result = ""
        var escaped = false
        for c in text {
            if escaped { result.append(c == "\\" ? " " : c); escaped = false } else if c == "\\" { escaped = true } else {
                result.append(c == "~" ? " " : c)
            }
        }
        return result
    }
}

private enum ChatMathSymbols {
    struct Symbol {
        let text: String
        let kind: AtomClass
    }

    static let functions: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "coth",
        "log", "ln", "lg", "exp", "max", "min", "sup", "inf", "lim", "liminf", "limsup", "det", "gcd", "lcm",
        "arg", "deg", "dim", "ker", "hom", "Pr", "argmax", "argmin", "sgn", "tr", "rank", "diag", "Var", "Cov", "E",
    ]

    static let symbols: [String: Symbol] = {
        var table: [String: Symbol] = [:]
        func add(_ kind: AtomClass, _ pairs: [(String, String)]) {
            for (name, text) in pairs { table[name] = Symbol(text: text, kind: kind) }
        }
        add(.ord, [
            ("alpha", "α"), ("beta", "β"), ("gamma", "γ"), ("delta", "δ"), ("epsilon", "ϵ"), ("varepsilon", "ε"),
            ("zeta", "ζ"), ("eta", "η"), ("theta", "θ"), ("vartheta", "ϑ"), ("iota", "ι"), ("kappa", "κ"),
            ("lambda", "λ"), ("mu", "μ"), ("nu", "ν"), ("xi", "ξ"), ("omicron", "ο"), ("pi", "π"), ("varpi", "ϖ"),
            ("rho", "ρ"), ("varrho", "ϱ"), ("sigma", "σ"), ("varsigma", "ς"), ("tau", "τ"), ("upsilon", "υ"),
            ("phi", "ϕ"), ("varphi", "φ"), ("chi", "χ"), ("psi", "ψ"), ("omega", "ω"),
            ("Gamma", "Γ"), ("Delta", "Δ"), ("Theta", "Θ"), ("Lambda", "Λ"), ("Xi", "Ξ"), ("Pi", "Π"),
            ("Sigma", "Σ"), ("Upsilon", "Υ"), ("Phi", "Φ"), ("Psi", "Ψ"), ("Omega", "Ω"),
            ("infty", "∞"), ("partial", "∂"), ("nabla", "∇"), ("emptyset", "∅"), ("varnothing", "∅"),
            ("forall", "∀"), ("exists", "∃"), ("nexists", "∄"), ("neg", "¬"), ("lnot", "¬"), ("ell", "ℓ"),
            ("hbar", "ℏ"), ("Re", "ℜ"), ("Im", "ℑ"), ("aleph", "ℵ"), ("wp", "℘"), ("top", "⊤"), ("bot", "⊥"),
            ("angle", "∠"), ("triangle", "△"), ("square", "□"), ("Box", "□"), ("checkmark", "✓"),
            ("prime", "′"), ("degree", "°"), ("dagger", "†"), ("ddagger", "‡"), ("ldots", "…"), ("dots", "…"),
            ("cdots", "⋯"), ("vdots", "⋮"), ("ddots", "⋱"), ("dotsc", "…"), ("dotsb", "⋯"),
            ("sum", "∑"), ("prod", "∏"), ("coprod", "∐"), ("int", "∫"), ("iint", "∬"), ("iiint", "∭"),
            ("oint", "∮"), ("bigcup", "⋃"), ("bigcap", "⋂"), ("bigoplus", "⨁"), ("bigotimes", "⨂"),
            ("bigvee", "⋁"), ("bigwedge", "⋀"),
            ("{", "{"), ("}", "}"), ("%", "%"), ("$", "$"), ("&", "&"), ("#", "#"), ("_", "_"), ("|", "‖"),
            ("backslash", "\\"), ("lbrace", "{"), ("rbrace", "}"), ("vert", "|"), ("Vert", "‖"),
            ("S", "§"), ("P", "¶"), ("copyright", "©"), ("pounds", "£"), ("euro", "€"),
        ])
        for name in ["sum", "prod", "coprod", "int", "iint", "iiint", "oint", "bigcup", "bigcap", "bigoplus",
                     "bigotimes", "bigvee", "bigwedge"] {
            table[name] = Symbol(text: table[name]!.text, kind: .op)
        }
        add(.bin, [
            ("times", "×"), ("cdot", "⋅"), ("div", "÷"), ("pm", "±"), ("mp", "∓"), ("ast", "∗"), ("star", "⋆"),
            ("circ", "∘"), ("bullet", "•"), ("cap", "∩"), ("cup", "∪"), ("setminus", "∖"), ("land", "∧"),
            ("wedge", "∧"), ("lor", "∨"), ("vee", "∨"), ("oplus", "⊕"), ("ominus", "⊖"), ("otimes", "⊗"),
            ("odot", "⊙"), ("sqcup", "⊔"), ("sqcap", "⊓"), ("uplus", "⊎"), ("amalg", "⨿"),
        ])
        add(.rel, [
            ("le", "≤"), ("leq", "≤"), ("leqslant", "⩽"), ("ge", "≥"), ("geq", "≥"), ("geqslant", "⩾"),
            ("ne", "≠"), ("neq", "≠"), ("lt", "<"), ("gt", ">"), ("approx", "≈"), ("equiv", "≡"), ("sim", "∼"),
            ("simeq", "≃"), ("cong", "≅"), ("propto", "∝"), ("ll", "≪"), ("gg", "≫"), ("doteq", "≐"),
            ("in", "∈"), ("notin", "∉"), ("ni", "∋"), ("subset", "⊂"), ("subseteq", "⊆"), ("subsetneq", "⊊"),
            ("supset", "⊃"), ("supseteq", "⊇"), ("supsetneq", "⊋"), ("perp", "⊥"), ("parallel", "∥"),
            ("mid", "∣"), ("nmid", "∤"), ("vdash", "⊢"), ("models", "⊨"), ("prec", "≺"), ("succ", "≻"),
            ("preceq", "⪯"), ("succeq", "⪰"), ("to", "→"), ("rightarrow", "→"), ("gets", "←"),
            ("leftarrow", "←"), ("leftrightarrow", "↔"), ("Rightarrow", "⇒"), ("Leftarrow", "⇐"),
            ("Leftrightarrow", "⇔"), ("implies", "⟹"), ("impliedby", "⟸"), ("iff", "⟺"), ("mapsto", "↦"),
            ("longrightarrow", "⟶"), ("longleftarrow", "⟵"), ("Longrightarrow", "⟹"), ("longmapsto", "⟼"),
            ("uparrow", "↑"), ("downarrow", "↓"), ("hookrightarrow", "↪"), ("rightharpoonup", "⇀"),
            ("colon", ":"), ("coloneqq", "≔"), ("defeq", "≝"), ("triangleq", "≜"),
        ])
        add(.open, [("langle", "⟨"), ("lceil", "⌈"), ("lfloor", "⌊"), ("lvert", "|"), ("lVert", "‖")])
        add(.close, [("rangle", "⟩"), ("rceil", "⌉"), ("rfloor", "⌋"), ("rvert", "|"), ("rVert", "‖")])
        return table
    }()

    static let doubleStruck: [Character: String] = letters(
        upper: 0x1D538, lower: 0x1D552, exceptions: ["C": "ℂ", "H": "ℍ", "N": "ℕ", "P": "ℙ", "Q": "ℚ", "R": "ℝ", "Z": "ℤ"],
        digits: 0x1D7D8)
    static let script: [Character: String] = letters(
        upper: 0x1D49C, lower: 0x1D4B6,
        exceptions: ["B": "ℬ", "E": "ℰ", "F": "ℱ", "H": "ℋ", "I": "ℐ", "L": "ℒ", "M": "ℳ", "R": "ℛ",
                     "e": "ℯ", "g": "ℊ", "o": "ℴ"])
    static let fraktur: [Character: String] = letters(
        upper: 0x1D504, lower: 0x1D51E, exceptions: ["C": "ℭ", "H": "ℌ", "I": "ℑ", "R": "ℜ", "Z": "ℨ"])

    private static func letters(upper: UInt32, lower: UInt32, exceptions: [Character: String],
                                digits: UInt32? = nil) -> [Character: String] {
        var map: [Character: String] = [:]
        for (offset, scalar) in (UInt32(65)...90).enumerated() {
            map[Character(Unicode.Scalar(scalar)!)] = String(Character(Unicode.Scalar(upper + UInt32(offset))!))
        }
        for (offset, scalar) in (UInt32(97)...122).enumerated() {
            map[Character(Unicode.Scalar(scalar)!)] = String(Character(Unicode.Scalar(lower + UInt32(offset))!))
        }
        if let digits {
            for (offset, scalar) in (UInt32(48)...57).enumerated() {
                map[Character(Unicode.Scalar(scalar)!)] = String(Character(Unicode.Scalar(digits + UInt32(offset))!))
            }
        }
        return map.merging(exceptions) { $1 }
    }
}
