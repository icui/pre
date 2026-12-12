import Foundation

/// Block-level layout for the prose parts of an assistant reply (fenced code is split out
/// earlier by `ChatSegment`). Text without block Markdown syntax stays a single plain block,
/// so ordinary replies keep their line breaks.
public enum ChatMarkdownBlock: Equatable, Sendable {
    case paragraph(AttributedString, quoteDepth: Int)
    case heading(AttributedString, level: Int)
    /// `marker` is nil for a later paragraph inside the same list item.
    /// `checked` is non-nil for GitHub-flavored task list items (`- [ ]` / `- [x]`).
    case listItem(AttributedString, marker: String?, checked: Bool? = nil, depth: Int, quoteDepth: Int)
    case table(header: [AttributedString], rows: [[AttributedString]])
    case code(String)
    case rule

    /// Inline math (`$…$`, `\(…\)`) is converted to styled text marked with `MathStyleAttribute`
    /// when `math` is true.
    public static func parse(_ text: String, math: Bool = true) -> [ChatMarkdownBlock] {
        guard math else { return parseMarkdown(text) }
        var placeholders = MathPlaceholders()
        let source = placeholders.extract(from: text)
        return parseMarkdown(source).map { $0.mapText(placeholders.restore) }
    }

    /// Formats a parsed table as GitHub-flavored Markdown, keeping inline formatting and web links.
    public static func markdownTable(header: [AttributedString], rows: [[AttributedString]]) -> String {
        let allRows: [[String]] = (header.isEmpty ? [] : [header.map(markdownCell)]) + rows.map { $0.map(markdownCell) }
        return markdownTable(rows: allRows)
    }

    /// Formats a grid of pre-formatted cell strings (first row as header) as a GFM Markdown table.
    public static func markdownTable(rows: [[String]]) -> String {
        guard let first = rows.first else { return "" }
        let columns = rows.map(\.count).max() ?? 0
        guard columns > 0 else { return "" }
        func escape(_ cell: String) -> String {
            cell.replacingOccurrences(of: "|", with: "\\|")
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
        }
        func line(_ cells: [String]) -> String {
            let padded = cells.map(escape) + Array(repeating: "", count: max(0, columns - cells.count))
            return "| " + padded.joined(separator: " | ") + " |"
        }
        var lines = [line(first), "|" + Array(repeating: " --- |", count: columns).joined()]
        lines += rows.dropFirst().map(line)
        return lines.joined(separator: "\n")
    }

    /// Converts an `AttributedString` table cell back to inline Markdown.
    private static func markdownCell(_ text: AttributedString) -> String {
        var result = ""
        for run in text.runs {
            var piece = String(text[run.range].characters)
            guard !piece.isEmpty else { continue }
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                let fence = piece.contains("`") ? "``" : "`"
                let pad = piece.hasPrefix("`") || piece.hasSuffix("`") ? " " : ""
                piece = "\(fence)\(pad)\(piece)\(pad)\(fence)"
            } else {
                if intent.contains(.stronglyEmphasized) { piece = "**\(piece)**" }
                if intent.contains(.emphasized) { piece = "*\(piece)*" }
                if intent.contains(.strikethrough) { piece = "~~\(piece)~~" }
            }
            if let url = run.link,
               ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                piece = "[\(piece)](\(url.absoluteString))"
            }
            result += piece
        }
        return result
    }

    private func mapText(_ transform: (AttributedString) -> AttributedString) -> ChatMarkdownBlock {
        switch self {
        case let .paragraph(text, quoteDepth): .paragraph(transform(text), quoteDepth: quoteDepth)
        case let .heading(text, level): .heading(transform(text), level: level)
        case let .listItem(text, marker, checked, depth, quoteDepth):
            .listItem(transform(text), marker: marker, checked: checked, depth: depth, quoteDepth: quoteDepth)
        case let .table(header, rows): .table(header: header.map(transform), rows: rows.map { $0.map(transform) })
        case .code, .rule: self
        }
    }

    private static func parseMarkdown(_ text: String) -> [ChatMarkdownBlock] {
        guard hasBlockSyntax(text),
              let document = try? AttributedString(
                  markdown: text,
                  options: .init(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible))
        else { return [.paragraph(inline(text), quoteDepth: 0)] }

        var blocks: [ChatMarkdownBlock] = []
        var markedItems: Set<Int> = []
        var table: (id: Int, header: [AttributedString], rows: [[AttributedString]], rowID: Int?)?
        func flushTable() {
            if let current = table { blocks.append(.table(header: current.header, rows: current.rows)) }
            table = nil
        }

        for (intent, range) in document.runs[\.presentationIntent] {
            guard let components = intent?.components, let first = components.first else { continue }
            let content = AttributedString(document[range])

            if let tableComponent = components.first(where: { if case .table = $0.kind { true } else { false } }) {
                if table?.id != tableComponent.identity {
                    flushTable()
                    table = (tableComponent.identity, [], [], nil)
                }
                guard let row = components.dropFirst().first, var current = table,
                      case .tableCell(let column) = first.kind else { continue }
                // Empty cells produce no run, so place each cell by its column index.
                func place(_ cells: inout [AttributedString]) {
                    while cells.count < column { cells.append(AttributedString()) }
                    cells.append(content)
                }
                if case .tableHeaderRow = row.kind {
                    place(&current.header)
                } else {
                    if current.rowID != row.identity {
                        current.rows.append([])
                        current.rowID = row.identity
                    }
                    place(&current.rows[current.rows.count - 1])
                }
                table = current
                continue
            }
            flushTable()

            let quoteDepth = components.filter { $0.kind == .blockQuote }.count
            let listDepth = components.filter { $0.kind == .orderedList || $0.kind == .unorderedList }.count
            switch first.kind {
            case .header(let level):
                blocks.append(.heading(content, level: level))
            case .thematicBreak:
                blocks.append(.rule)
            case .codeBlock:
                blocks.append(.code(String(content.characters).trimmingCharacters(in: .newlines)))
            default:
                if let itemIndex = components.firstIndex(where: { if case .listItem = $0.kind { true } else { false } }),
                   case .listItem(let ordinal) = components[itemIndex].kind {
                    let item = components[itemIndex]
                    let ordered = components.dropFirst(itemIndex + 1).first?.kind == .orderedList
                    let marker = markedItems.insert(item.identity).inserted ? (ordered ? "\(ordinal)." : "•") : nil
                    if marker != nil, let task = extractTaskListMarker(from: content) {
                        blocks.append(.listItem(task.content, marker: marker, checked: task.checked, depth: listDepth, quoteDepth: quoteDepth))
                    } else {
                        blocks.append(.listItem(content, marker: marker, checked: nil, depth: listDepth, quoteDepth: quoteDepth))
                    }
                } else {
                    blocks.append(.paragraph(content, quoteDepth: quoteDepth))
                }
            }
        }
        flushTable()
        return blocks
    }

    /// Parses a leading GitHub-flavored task list marker (`[ ]`, `[x]`, `[X]`) from a list item's
    /// first paragraph, preserving inline attributes on the remaining text.
    private static func extractTaskListMarker(from content: AttributedString) -> (checked: Bool, content: AttributedString)? {
        let chars = content.characters
        guard chars.count >= 3 else { return nil }
        let i0 = chars.startIndex
        let i1 = chars.index(after: i0)
        let i2 = chars.index(after: i1)
        guard chars[i0] == "[", chars[i2] == "]" else { return nil }
        let checked: Bool
        switch chars[i1] {
        case " ": checked = false
        case "x", "X": checked = true
        default: return nil
        }
        let afterBracket = chars.index(after: i2)
        for run in content[i0..<afterBracket].runs {
            if run.inlinePresentationIntent?.contains(.code) == true || run.link != nil {
                return nil
            }
        }
        if afterBracket == chars.endIndex {
            return (checked, AttributedString())
        }
        let next = chars[afterBracket]
        guard next == " " || next == "\t" || next == "\n" else { return nil }
        var textStart = afterBracket
        while textStart < chars.endIndex {
            let ch = chars[textStart]
            if ch == " " || ch == "\t" {
                textStart = chars.index(after: textStart)
            } else {
                break
            }
        }
        return (checked, AttributedString(content[textStart...]))
    }

    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    private static let blockPatterns: [NSRegularExpression] = [
        #"^ {0,3}#{1,6}\s+\S"#,                 // heading
        #"^\s*(?:[-*+]|\d{1,9}[.)])\s+\S"#,     // list item
        #"^ {0,3}>"#,                           // block quote
        #"^\s*\|.*\|\s*$"#,                     // table row
        #"^\s*\|?\s*:?-+:?\s*(?:\|\s*:?-+:?\s*)+\|?\s*$"#,  // table delimiter row, outer pipes optional
        #"^ {0,3}(?:-{3,}|\*{3,}|_{3,})\s*$"#,  // thematic break
    ].map { try! NSRegularExpression(pattern: $0, options: .anchorsMatchLines) }

    static func hasBlockSyntax(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return blockPatterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }
}
