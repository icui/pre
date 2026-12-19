import Foundation

/// Turns formatted clipboard content (HTML from browsers and web apps, runs read from RTF) into
/// Markdown, keeping what Markdown can say: headings, bold, italic, code, links, remote images,
/// lists, quotes, rules and simple tables. Colors, fonts and layout are dropped.
///
/// Each converter returns `nil` when the content has nothing beyond plain text (for example a
/// copy from a code editor), so the caller pastes the clipboard's plain text instead.
public enum ClipboardMarkdown {

    // MARK: - HTML

    #if os(macOS) // XMLDocument is Mac-only.
    public static func markdown(fromHTML html: String) -> String? {
        let source = html.range(of: "<html", options: .caseInsensitive) == nil
            ? "<html><body>\(html)</body></html>" : html
        // Parse the string, not its bytes: from bytes the parser guesses Latin-1 ("Â" at every no-break space).
        guard let document = try? XMLDocument(xmlString: source, options: [.documentTidyHTML]),
              let root = document.rootElement() else { return nil }
        let body = root.elements(forName: "body").first ?? root
        var walker = HTMLWalker()
        let blocks = walker.blocks(body.children ?? [])
        guard walker.significant, !walker.codeEditorCopy else { return nil }
        let markdown = render(blocks)
        return markdown.isEmpty ? nil : markdown
    }
    #endif

    // MARK: - URLs

    /// Whether the text is nothing but one web or mail address.
    public static func isBareURL(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed) else { return false }
        switch url.scheme?.lowercased() {
        case "http", "https": return url.host()?.isEmpty == false
        case "mailto": return trimmed.count > "mailto:".count
        default: return false
        }
    }

    /// `[selection](url)` when a bare URL is pasted over selected text on one line. `nil` otherwise,
    /// including over another URL, which the paste should replace.
    public static func link(over selection: String, pasting text: String) -> String? {
        guard isBareURL(text), let url = linkTarget(text), !isBareURL(selection),
              !selection.contains(where: \.isNewline),
              !selection.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return "[\(selection)](\(url))"
    }

    // MARK: - Runs (from RTF)

    public struct Run: Equatable, Sendable {
        public var text: String
        public var bold: Bool
        public var italic: Bool
        public var monospaced: Bool
        public var link: String?

        public init(_ text: String, bold: Bool = false, italic: Bool = false, monospaced: Bool = false, link: String? = nil) {
            self.text = text
            self.bold = bold
            self.italic = italic
            self.monospaced = monospaced
            self.link = link
        }
    }

    public struct Paragraph: Equatable, Sendable {
        public var runs: [Run]
        /// 0 outside lists, 1 for a top-level item, 2 for an item nested once, …
        public var listDepth: Int
        public var ordered: Bool

        public init(runs: [Run], listDepth: Int = 0, ordered: Bool = false) {
            self.runs = runs
            self.listDepth = listDepth
            self.ordered = ordered
        }
    }

    /// Markdown for paragraphs read from rich text. A paragraph that is entirely monospaced
    /// becomes a code block; when every paragraph is (a copy from Xcode or Terminal), this
    /// returns `nil` so the plain text is pasted.
    public static func markdown(fromParagraphs paragraphs: [Paragraph]) -> String? {
        let isCode = paragraphs.map { paragraph in
            let visible = paragraph.runs.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            return !visible.isEmpty && visible.allSatisfy(\.monospaced) && paragraph.listDepth == 0
        }
        let nonEmpty = paragraphs.indices.filter { !paragraphs[$0].runs.allSatisfy { $0.text.trimmingCharacters(in: .whitespaces).isEmpty } }
        guard !nonEmpty.isEmpty, !nonEmpty.allSatisfy({ isCode[$0] }) else { return nil }

        var significant = false
        var blocks: [Block] = []
        var listStack: [(ordered: Bool, items: [[Block]])] = []
        var code: [String] = []

        func closeLists(to depth: Int) {
            while listStack.count > depth {
                let list = listStack.removeLast()
                let block = Block.list(ordered: list.ordered, start: 1, items: list.items)
                if listStack.isEmpty {
                    blocks.append(block)
                } else {
                    listStack[listStack.count - 1].items[listStack[listStack.count - 1].items.count - 1].append(block)
                }
            }
        }
        func closeCode() {
            guard !code.isEmpty else { return }
            while code.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { code.removeLast() }
            if !code.isEmpty { blocks.append(.code(code.joined(separator: "\n"), language: "")) }
            code = []
        }

        for (index, paragraph) in paragraphs.enumerated() {
            if isCode[index] || (!code.isEmpty && !nonEmpty.contains(index)) {
                closeLists(to: 0)
                significant = true
                code.append(paragraph.runs.map(\.text).joined())
                continue
            }
            closeCode()
            let inline = renderRuns(paragraph.runs, significant: &significant)
            if paragraph.listDepth > 0 {
                significant = true
                let depth = paragraph.listDepth
                if listStack.count > depth { closeLists(to: depth) }
                // A numbered list right after a bulleted one (or the reverse) is a new list.
                if listStack.count == depth, listStack[depth - 1].ordered != paragraph.ordered { closeLists(to: depth - 1) }
                while listStack.count < depth {
                    if listStack.count > 0, listStack[listStack.count - 1].items.isEmpty {
                        listStack[listStack.count - 1].items.append([])
                    }
                    listStack.append((paragraph.ordered, []))
                }
                listStack[depth - 1].items.append(inline.isEmpty ? [] : [.paragraph(inline)])
            } else {
                closeLists(to: 0)
                if !inline.isEmpty { blocks.append(.paragraph(inline)) }
            }
        }
        closeCode()
        closeLists(to: 0)
        guard significant else { return nil }
        let markdown = render(blocks)
        return markdown.isEmpty ? nil : markdown
    }

    private static func renderRuns(_ runs: [Run], significant: inout Bool) -> String {
        // Merge neighbouring runs that format the same, so one word split across runs gets one marker pair.
        var merged: [Run] = []
        for run in runs where !run.text.isEmpty {
            if var last = merged.last, last.bold == run.bold, last.italic == run.italic,
               last.monospaced == run.monospaced, last.link == run.link {
                last.text += run.text
                merged[merged.count - 1] = last
            } else {
                merged.append(run)
            }
        }
        var out = ""
        for run in merged {
            let text = run.text.replacingOccurrences(of: "\u{2028}", with: "\n")
            var piece: String
            if run.monospaced, !text.trimmingCharacters(in: .whitespaces).isEmpty {
                piece = codeSpan(text)
                significant = true
            } else {
                piece = escapeInline(collapse(text, keepNewlines: true))
                    .replacingOccurrences(of: "\n", with: "\\\n")
            }
            if run.italic { piece = wrap(piece, "*"); significant = true }
            if run.bold { piece = wrap(piece, "**"); significant = true }
            if let link = run.link, let url = linkTarget(link), !piece.trimmingCharacters(in: .whitespaces).isEmpty {
                piece = "[\(piece)](\(url))"
                significant = true
            }
            out += piece
        }
        return tidyParagraph(out)
    }

    // MARK: - Blocks and rendering

    indirect enum Block {
        case paragraph(String)
        case heading(Int, String)
        case code(String, language: String)
        case quote([Block])
        case list(ordered: Bool, start: Int, items: [[Block]])
        case rule
        case table([[String]])
    }

    static func render(_ blocks: [Block]) -> String {
        blocks.map(render).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func render(_ block: Block) -> String {
        switch block {
        case .paragraph(let text):
            return text.components(separatedBy: "\n").map(escapeLineStart).joined(separator: "\n")
        case .heading(let level, let text):
            let flat = text.replacingOccurrences(of: "\\\n", with: " ").replacingOccurrences(of: "\n", with: " ")
            return flat.isEmpty ? "" : String(repeating: "#", count: level) + " " + flat
        case .code(let code, let language):
            let fence = String(repeating: "`", count: max(3, longestRun(of: "`", in: code) + 1))
            return "\(fence)\(language)\n\(code)\n\(fence)"
        case .quote(let blocks):
            let inner = render(blocks)
            guard !inner.isEmpty else { return "" }
            return inner.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> \($0)" }.joined(separator: "\n")
        case .list(let ordered, let start, let items):
            var lines: [String] = []
            for (index, item) in items.enumerated() {
                let marker = ordered ? "\(start + index). " : "- "
                let indent = String(repeating: " ", count: marker.count)
                var body = ""
                for (position, child) in item.enumerated() {
                    let text = render(child)
                    if text.isEmpty { continue }
                    if body.isEmpty {
                        body = text
                    } else if case .list = child {
                        body += "\n" + text
                    } else if position > 0, case .list = item[position - 1] {
                        body += "\n" + text
                    } else {
                        body += "\n\n" + text
                    }
                }
                let itemLines = body.components(separatedBy: "\n")
                lines.append(marker + (itemLines.first ?? ""))
                lines += itemLines.dropFirst().map { $0.isEmpty ? "" : indent + $0 }
            }
            return lines.joined(separator: "\n")
        case .rule:
            return "---"
        case .table(let rows):
            guard let header = rows.first else { return "" }
            let columns = rows.map(\.count).max() ?? 0
            guard columns > 0 else { return "" }
            func line(_ cells: [String]) -> String {
                let padded = cells + Array(repeating: "", count: columns - cells.count)
                return "| " + padded.joined(separator: " | ") + " |"
            }
            var lines = [line(header), "|" + Array(repeating: " --- |", count: columns).joined()]
            lines += rows.dropFirst().map(line)
            return lines.joined(separator: "\n")
        }
    }

    // MARK: - HTML walking

    #if os(macOS)
    private struct HTMLWalker {
        var significant = false
        /// The copy came from a code editor (VS Code, a web IDE): one `white-space: pre` block of
        /// colored spans. Its plain text is the better paste.
        var codeEditorCopy = false
        private var boldDepth = 0
        private var italicDepth = 0
        private var inHeading = false

        private static let skipped: Set<String> = [
            "head", "style", "script", "title", "meta", "link", "noscript", "template", "svg", "button",
            "input", "select", "textarea", "iframe", "object", "canvas", "video", "audio", "math",
        ]
        private static let containers: Set<String> = [
            "html", "body", "div", "p", "section", "article", "header", "footer", "main", "nav", "aside",
            "figure", "figcaption", "dl", "dt", "dd", "address", "center", "details", "summary", "form",
            "fieldset", "legend", "caption", "hgroup",
        ]
        private static let blockNames: Set<String> = containers.union([
            "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li", "blockquote", "pre", "hr", "table",
        ])

        mutating func blocks(_ nodes: [XMLNode]) -> [Block] {
            var out: [Block] = []
            var inline = ""
            func flush() {
                let text = tidyParagraph(inline)
                if !text.isEmpty { out.append(.paragraph(text)) }
                inline = ""
            }
            for node in nodes {
                if let element = node as? XMLElement, let name = element.name?.lowercased(), Self.blockNames.contains(name) {
                    flush()
                    out += block(element, name: name)
                } else {
                    inline += self.inline(node)
                }
            }
            flush()
            return out
        }

        private mutating func block(_ element: XMLElement, name: String) -> [Block] {
            let children = element.children ?? []
            switch name {
            case "h1", "h2", "h3", "h4", "h5", "h6":
                significant = true
                let wasHeading = inHeading
                inHeading = true
                defer { inHeading = wasHeading }
                let text = tidyParagraph(children.map { inline($0) }.joined())
                return text.isEmpty ? [] : [.heading(Int(name.dropFirst())!, text)]
            case "ul", "ol":
                var items: [[Block]] = []
                for child in children {
                    if let li = child as? XMLElement, li.name?.lowercased() == "li" {
                        items.append(blocks(li.children ?? []))
                    } else if let nested = child as? XMLElement, ["ul", "ol"].contains(nested.name?.lowercased() ?? "") {
                        // A list nested directly in a list (Google Docs, some editors) belongs to the previous item.
                        let inner = block(nested, name: nested.name!.lowercased())
                        if items.isEmpty { items.append(inner) } else { items[items.count - 1] += inner }
                    } else {
                        let stray = blocks([child])
                        if !stray.isEmpty { items.append(stray) }
                    }
                }
                guard !items.isEmpty else { return [] }
                significant = true
                let start = name == "ol" ? Int(element.attribute(forName: "start")?.stringValue ?? "") ?? 1 : 1
                return [.list(ordered: name == "ol", start: start, items: items)]
            case "li":
                return blocks(children)
            case "blockquote":
                let inner = blocks(children)
                guard !inner.isEmpty else { return [] }
                significant = true
                return [.quote(inner)]
            case "pre":
                var code = element.stringValue ?? ""
                if code.hasSuffix("\n") { code.removeLast() }
                guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
                significant = true
                return [.code(code, language: codeLanguage(element))]
            case "hr":
                significant = true
                return [.rule]
            case "table":
                return table(element)
            default:
                if name == "div", let style = styles(element)["white-space"], style == "pre" {
                    codeEditorCopy = true
                }
                return blocks(children)
            }
        }

        private mutating func table(_ element: XMLElement) -> [Block] {
            var rows: [XMLElement] = []
            func collect(_ node: XMLElement) {
                for child in node.children ?? [] {
                    guard let child = child as? XMLElement, let name = child.name?.lowercased() else { continue }
                    if name == "tr" { rows.append(child) } else if ["thead", "tbody", "tfoot"].contains(name) { collect(child) }
                }
            }
            collect(element)
            let cells = rows.map { row in
                (row.children ?? []).compactMap { $0 as? XMLElement }.filter { ["td", "th"].contains($0.name?.lowercased() ?? "") }
            }
            // A table used for page layout (cells holding lists, tables or several paragraphs) keeps its content as blocks.
            let layout = cells.joined().contains { cell in
                (try? cell.nodes(forXPath: ".//table|.//ul|.//ol|.//pre|.//blockquote|.//h1|.//h2|.//h3"))?.isEmpty == false
            }
            if layout || cells.isEmpty {
                return blocks(element.children ?? [])
            }
            significant = true
            let text = cells.map { row in
                row.map { cell in
                    tidyParagraph((cell.children ?? []).map { inline($0) }.joined())
                        .replacingOccurrences(of: "\\\n", with: " ")
                        .replacingOccurrences(of: "\n", with: " ")
                        .replacingOccurrences(of: "|", with: "\\|")
                }
            }.filter { !$0.isEmpty }
            return text.isEmpty ? [] : [.table(text)]
        }

        private mutating func inline(_ node: XMLNode) -> String {
            switch node.kind {
            case .text:
                return escapeInline(collapse(node.stringValue ?? "", keepNewlines: false))
            case .element:
                break
            default:
                return ""
            }
            guard let element = node as? XMLElement, let name = element.name?.lowercased() else { return "" }
            if Self.skipped.contains(name) { return "" }
            if Self.blockNames.contains(name) {
                // A block inside inline content (a div in a span): render it on its own lines.
                let inner = ClipboardMarkdown.render(blocks([element]))
                return inner.isEmpty ? "" : "\n" + inner + "\n"
            }
            let style = styles(element)
            switch name {
            case "br":
                return "\\\n"
            case "img":
                guard let src = element.attribute(forName: "src")?.stringValue,
                      src.hasPrefix("https://") || src.hasPrefix("http://"),
                      let url = linkTarget(src) else { return "" }
                significant = true
                let alt = collapse(element.attribute(forName: "alt")?.stringValue ?? "", keepNewlines: false)
                    .trimmingCharacters(in: .whitespaces)
                return "![\(escapeInline(alt))](\(url))"
            case "code", "kbd", "samp", "tt":
                let text = collapse(element.stringValue ?? "", keepNewlines: false)
                guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return text }
                significant = true
                return codeSpan(text)
            case "a":
                let inner = children(element)
                guard let href = element.attribute(forName: "href")?.stringValue?.trimmingCharacters(in: .whitespaces),
                      !href.hasPrefix("#"), !href.lowercased().hasPrefix("javascript:"),
                      let url = linkTarget(href) else { return inner }
                let label = inner.trimmingCharacters(in: .whitespaces)
                guard !label.isEmpty else { return inner }
                significant = true
                let leading = inner.hasPrefix(" ") ? " " : ""
                let trailing = inner.hasSuffix(" ") ? " " : ""
                return "\(leading)[\(label)](\(url))\(trailing)"
            default:
                break
            }
            var bold = ["b", "strong"].contains(name)
            var italic = ["i", "em", "cite", "var", "dfn"].contains(name)
            if let weight = style["font-weight"] {
                // Google Docs wraps a whole copy in <b style="font-weight:normal"> and marks bold with spans.
                if let number = Int(weight) { bold = number >= 600 } else { bold = weight == "bold" || weight == "bolder" }
            }
            if let fontStyle = style["font-style"] { italic = italic || fontStyle == "italic" || fontStyle == "oblique" }
            if name == "s" || name == "del" || name == "strike" {
                let inner = children(element)
                guard !inner.trimmingCharacters(in: .whitespaces).isEmpty else { return inner }
                significant = true
                return wrap(inner, "~~")
            }
            bold = bold && boldDepth == 0 && !inHeading
            italic = italic && italicDepth == 0
            if bold { boldDepth += 1 }
            if italic { italicDepth += 1 }
            var inner = children(element)
            if bold { boldDepth -= 1 }
            if italic { italicDepth -= 1 }
            if italic, !inner.trimmingCharacters(in: .whitespaces).isEmpty { inner = wrap(inner, "*"); significant = true }
            if bold, !inner.trimmingCharacters(in: .whitespaces).isEmpty { inner = wrap(inner, "**"); significant = true }
            return inner
        }

        private mutating func children(_ element: XMLElement) -> String {
            (element.children ?? []).map { inline($0) }.joined()
        }

        private func codeLanguage(_ element: XMLElement) -> String {
            let classes = [element] + ((element.children ?? []).compactMap { $0 as? XMLElement })
            for candidate in classes {
                for name in (candidate.attribute(forName: "class")?.stringValue ?? "").split(separator: " ") {
                    for prefix in ["language-", "lang-"] where name.hasPrefix(prefix) {
                        let language = name.dropFirst(prefix.count)
                        if language.allSatisfy({ $0.isLetter || $0.isNumber || "+#-_".contains($0) }) { return String(language) }
                    }
                }
            }
            return ""
        }

        /// Inline style declarations, later ones winning (`white-space:pre;white-space:pre-wrap`).
        private func styles(_ element: XMLElement) -> [String: String] {
            var result: [String: String] = [:]
            for declaration in (element.attribute(forName: "style")?.stringValue ?? "").split(separator: ";") {
                let parts = declaration.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { continue }
                result[parts[0].trimmingCharacters(in: .whitespaces).lowercased()] =
                    parts[1].replacingOccurrences(of: "!important", with: "").trimmingCharacters(in: .whitespaces).lowercased()
            }
            return result
        }
    }
    #endif

    // MARK: - Text helpers

    /// Collapses HTML whitespace (including no-break spaces) to single spaces.
    private static func collapse(_ text: String, keepNewlines: Bool) -> String {
        var out = ""
        var lastWasSpace = false
        for character in text {
            if keepNewlines, character == "\n" || character == "\r" {
                while out.hasSuffix(" ") { out.removeLast() }
                out.append("\n")
                lastWasSpace = true
            } else if character.isWhitespace {
                if !lastWasSpace { out.append(" ") }
                lastWasSpace = true
            } else {
                out.append(character)
                lastWasSpace = false
            }
        }
        return out
    }

    /// Collapses spaces left between inline pieces and trims each line of a paragraph.
    private static func tidyParagraph(_ text: String) -> String {
        var collapsed = ""
        var lastWasSpace = false
        for character in text {
            if character == " " {
                if !lastWasSpace { collapsed.append(" ") }
                lastWasSpace = true
            } else {
                collapsed.append(character)
                lastWasSpace = character == "\n"
            }
        }
        var lines = collapsed.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        // A hard break at the very start or end of a paragraph means nothing in Markdown.
        while let first = lines.first, first.isEmpty || first == "\\" { lines.removeFirst() }
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        if let last = lines.last, last.hasSuffix("\\") { lines[lines.count - 1] = String(last.dropLast()).trimmingCharacters(in: .whitespaces) }
        // Blank lines inside a paragraph (a block nested in inline content) stay as single blank lines.
        var result: [String] = []
        for line in lines where !(line.isEmpty && result.last?.isEmpty == true) {
            result.append(line == "\\" ? "" : line)
        }
        return result.joined(separator: "\n")
    }

    /// Escapes characters that would otherwise start Markdown formatting.
    private static func escapeInline(_ text: String) -> String {
        var out = ""
        let characters = Array(text)
        let math = displayMath(in: characters)
        for (index, character) in characters.enumerated() {
            if math.contains(index) {
                out.append(character)
                continue
            }
            switch character {
            case "\\", "*", "`", "[", "]":
                out.append("\\")
            case "_":
                // Inside a word (snake_case) an underscore is not emphasis.
                let before = index > 0 ? characters[index - 1] : " "
                let after = index + 1 < characters.count ? characters[index + 1] : " "
                if !(before.isLetter || before.isNumber) || !(after.isLetter || after.isNumber) { out.append("\\") }
            case "<":
                let after = index + 1 < characters.count ? characters[index + 1] : " "
                if after.isLetter || after == "/" || after == "!" { out.append("\\") }
            default:
                break
            }
            out.append(character)
        }
        return out
    }

    /// Positions inside `$$…$$`, where escaping would break the LaTeX.
    private static func displayMath(in characters: [Character]) -> IndexSet {
        let marks = characters.indices.dropLast().filter { characters[$0] == "$" && characters[$0 + 1] == "$" }
        var result = IndexSet()
        var open: Int?
        for mark in marks {
            if let start = open, mark >= start + 2 {
                result.insert(integersIn: start..<(mark + 2))
                open = nil
            } else if open == nil, !result.contains(mark) {
                open = mark
            }
        }
        return result
    }

    /// Escapes a line start that Markdown would read as a heading, quote, list item or rule.
    private static func escapeLineStart(_ line: String) -> String {
        guard let first = line.first else { return line }
        if "#>".contains(first) { return "\\" + line }
        if "-+".contains(first), line.dropFirst().first == " " || line.count == 1 { return "\\" + line }
        if first == "=" || (first == "-" && line.allSatisfy({ $0 == "-" })) { return "\\" + line }
        let digits = line.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 9 {
            let rest = line.dropFirst(digits.count)
            if let marker = rest.first, marker == "." || marker == ")", rest.dropFirst().first == " " || rest.count == 1 {
                return digits + "\\" + rest
            }
        }
        return line
    }

    /// Puts emphasis markers around the text, keeping surrounding spaces outside them.
    private static func wrap(_ text: String, _ marker: String) -> String {
        let leading = text.prefix { $0 == " " }
        let trailing = String(text.reversed().prefix { $0 == " " })
        let core = text.trimmingCharacters(in: .whitespaces)
        return "\(leading)\(marker)\(core)\(marker)\(trailing)"
    }

    private static func codeSpan(_ text: String) -> String {
        let leading = text.prefix { $0 == " " }
        let trailing = String(text.reversed().prefix { $0 == " " })
        let core = text.trimmingCharacters(in: .whitespaces)
        let fence = String(repeating: "`", count: longestRun(of: "`", in: core) + 1)
        let pad = core.hasPrefix("`") || core.hasSuffix("`") ? " " : ""
        return "\(leading)\(fence)\(pad)\(core)\(pad)\(fence)\(trailing)"
    }

    /// A link destination Markdown accepts: spaces and parentheses percent-encoded.
    private static func linkTarget(_ href: String) -> String? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed
            .replacingOccurrences(of: " ", with: "%20")
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
    }

    private static func longestRun(of character: Character, in text: String) -> Int {
        var longest = 0, current = 0
        for c in text {
            current = c == character ? current + 1 : 0
            longest = max(longest, current)
        }
        return longest
    }
}
